import Foundation

struct Source {
    let url: URL
    let title: String
    let imported: Bool

    // Resolve additional MIDI examples through the same loader as the
    // stock songs. Opening one must never trigger video transcription.
    static let demoNames: [String] = {
        let stock = ["星汐", "余晖", "琉璃花园"]
        let directory = Bundle.main.bundleURL.appendingPathComponent("Demos", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        let extras = files.filter { $0.pathExtension == "mid" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { !stock.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return extras + stock
    }()

    static func demo(_ name: String) -> Self {
        Self(url: Bundle.main.bundleURL.appendingPathComponent("Demos/\(name).mid"),
             title: name, imported: false)
    }

    // Compare the two local working copies off the main actor, never the
    // original security-scoped URL. Same-name revisions must still reload.
    func matchesImport(_ other: Source) async -> Bool {
        imported && other.imported && title == other.title &&
            FileManager.default.contentsEqual(atPath: url.path, andPath: other.url.path)
    }

    static func copyFile(_ url: URL) async throws -> Self {
        let local = try await coordinatedCopy(url, movie: false)
        return Self(url: local, title: url.deletingPathExtension().lastPathComponent, imported: true)
    }

    static func coordinatedCopy(_ url: URL, movie: Bool) async throws -> URL {
        let read = FileRead()
        let suffix = movie ? (url.pathExtension.lowercased() == "mov" ? ".mov" : ".mp4") : ".mid"
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + suffix)
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                // File-provider downloads may block. Never occupy CPython or
                // the Swift cooperative executor while waiting for a reader.
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        continuation.resume(with: Result {
                            try read.copy(url, to: local, movie: movie)
                        })
                    }
                }
            } onCancel: {
                read.cancel()
            }
            // Cancellation may have raced a copy already inside the accessor.
            try Task.checkCancellation()
            return local
        } catch {
            try? FileManager.default.removeItem(at: local)
            try Task.checkCancellation()
            throw error
        }
    }
}

// One instance per import. Only the I/O queue calls copy; Foundation
// explicitly allows cancel() from another thread, including before the read.
private final class FileRead: @unchecked Sendable {
    private let coordinator = NSFileCoordinator()

    func cancel() { coordinator.cancel() }

    func copy(_ url: URL, to local: URL, movie: Bool) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // File providers can materialize the item at a different URL. Both
        // metadata and contents must be read inside the coordinated access.
        var coordinationError: NSError?
        var copied: Result<Void, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { item in
            copied = Result {
                if movie { return try Movie.copy(item, to: local) }
                let values = try item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= 12_000_000 else {
                    throw FlowError("请导入 12 MB 以内的 MIDI 文件。")
                }
                try FileManager.default.copyItem(at: item, to: local)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let copied else { throw FlowError("文件尚不可用，请在「文件」中下载后重试。") }
        try copied.get()
    }
}
