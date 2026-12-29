import SwiftUI

// Explicitly saved MIDI copies survive relaunches. The studio always edits a
// temporary working copy, so removing a library item can't disrupt an export.
actor SongLibrary {
    static let shared = SongLibrary()
    static let changed = Notification.Name("PianoFlow.SongLibrary.changed")
    private let directory: URL
    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("PianoFlow/MIDI")) {
        self.directory = directory
    }

    func tracks() throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.pathExtension == "mid" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func baseName(_ source: Source) -> String {
        let stem = source.title.trimmingCharacters(in: CharacterSet(charactersIn: ". /").union(.whitespacesAndNewlines))
        return stem.isEmpty ? "钢琴曲" : stem.replacingOccurrences(of: "/", with: "-")
    }

    // Leave room for the extension and the actual collision suffix. Never
    // split a composed character or discard a suffix when the stem is long.
    private func title(_ base: String, number: Int) -> String {
        let suffix = number == 1 ? "" : " (\(number))"
        let budget = 255 - suffix.utf8.count - ".mid".utf8.count
        if base.utf8.count <= budget { return base + suffix }
        var stem = ""
        for character in base {
            guard stem.utf8.count + character.utf8.count <= budget else { break }
            stem.append(character)
        }
        let trimmed = stem.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".")))
        return (trimmed.isEmpty ? "钢琴曲" : trimmed) + suffix
    }

    // A title alone is not identity. Search existing numbered copies before
    // allocating a name, including when a lower-numbered copy was removed.
    func listing(for source: Source) throws -> (tracks: [URL], current: URL?) {
        let existing = try tracks()
        guard source.imported else { return (existing, nil) }
        let name = baseName(source)
        let first = title(name, number: 1)
        let current = existing.first { url in
            let stem = url.deletingPathExtension().lastPathComponent
            // Accept full-length filenames saved by previous versions too.
            if stem.caseInsensitiveCompare(first) != .orderedSame && stem.caseInsensitiveCompare(name) != .orderedSame {
                guard stem.hasSuffix(")"), let open = stem.lastIndex(of: "("),
                      let n = Int(stem[open...].dropFirst().dropLast()), n >= 2,
                      stem.caseInsensitiveCompare(title(name, number: n)) == .orderedSame ||
                      stem.caseInsensitiveCompare("\(name) (\(n))") == .orderedSame
                else { return false }
            }
            return FileManager.default.contentsEqual(atPath: source.url.path, andPath: url.path)
        }
        return (existing, current)
    }

    func save(_ source: Source) throws {
        guard source.imported else { return }
        let (existing, current) = try listing(for: source)
        guard current == nil else { return }
        let name = baseName(source)
        let fm = FileManager.default
        for number in 1...(existing.count + 1) {
            let target = directory.appendingPathComponent(title(name, number: number) + ".mid")
            guard !fm.fileExists(atPath: target.path) else { continue }
            // Publish only complete MIDI data, without the provider's hidden
            // flag or other file metadata. A move cannot replace an existing song.
            let staging = directory.appendingPathComponent(".\(UUID().uuidString).partial")
            defer { try? fm.removeItem(at: staging) }
            try Data(contentsOf: source.url, options: .mappedIfSafe).write(to: staging, options: .withoutOverwriting)
            try fm.moveItem(at: staging, to: target)
            NotificationCenter.default.post(name: Self.changed, object: self)
            return
        }
        throw FlowError("无法保存到曲库。")
    }

    func remove(_ track: URL) throws {
        guard try tracks().contains(track) else { return }
        try FileManager.default.removeItem(at: track)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

enum SongChoice {
    case demo(String)
    case saved(URL)

    func isCurrent(_ source: Source, savedURL: URL?, hasPlan: Bool) -> Bool {
        guard hasPlan else { return false }
        switch self {
        case .demo(let name): return !source.imported && source.title == name
        case .saved(let url): return source.imported && savedURL == url
        }
    }
}

#if os(iOS)
// Register before reading so a save in another tab/window cannot be lost
// between the initial listing and observation. SwiftUI cancels on dismissal.
private extension View {
    func watchLibrary(for url: URL?, refresh: @escaping @MainActor () async -> Void) -> some View {
        task(id: url) {
            guard url != nil else { return }
            let changes = NotificationCenter.default.notifications(named: SongLibrary.changed).map { _ in () }
            await refresh()
            for await _ in changes {
                guard !Task.isCancelled else { break }
                await refresh()
            }
        }
    }
}

private struct SongRow: View {
    let title: String
    let current: Bool
    var picking = false

    private var variant: Int {
        switch title {
        case "星汐": return 0
        case "余晖": return 5
        case "琉璃花园": return 3
        default: return title.utf8.reduce(0) { ($0 + Int($1)) % 54 }
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            RollMark(theme: variant % FlowDesign.themes.count, variation: variant)
                .frame(width: 44, height: 44)
            Text(title).font(.body.weight(.medium)).lineLimit(picking ? 2 : 1).truncationMode(.middle)
                .foregroundStyle(current ? FlowDesign.accent : .white)
            Spacer()
            if current {
                Image(systemName: "checkmark").foregroundStyle(FlowDesign.accent).accessibilityLabel("当前曲目")
            } else if !picking {
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
        }.frame(minHeight: 50).contentShape(Rectangle())
    }
}

struct SongPicker: View {
    let source: Source
    let hasPlan: Bool
    let select: (SongChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var listing: (tracks: [URL], current: URL?)?
    @State private var error: String?
    @State private var search = ""

    private func matches(_ name: String) -> Bool {
        search.isEmpty || name.localizedStandardContains(search)
    }

    private func choice(_ item: SongChoice, title: String) -> some View {
        let current = item.isCurrent(source, savedURL: listing?.current, hasPlan: hasPlan)
        return Button {
            if current {
                dismiss()
            } else {
                select(item)
            }
        } label: {
            SongRow(title: title, current: current, picking: true)
        }
        .disabled(source.imported && listing == nil && error == nil)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    var body: some View {
        let saved = (listing?.tracks ?? []).filter { matches($0.deletingPathExtension().lastPathComponent) }
        let demos = Source.demoNames.filter(matches)
        NavigationStack {
            List {
                if let error {
                    Text(error).foregroundStyle(.secondary)
                } else if listing == nil {
                    ProgressView("正在读取曲库…")
                } else if hasPlan && source.imported && listing?.current == nil && search.isEmpty {
                    Section {
                        Button { dismiss() } label: {
                            SongRow(title: source.title, current: true, picking: true)
                        }
                    } header: {
                        Text("当前曲目 · 未收藏")
                    } footer: {
                        Text("换曲时可直接收藏当前曲目。")
                    }
                }
                if !saved.isEmpty {
                    Section("我的 MIDI") {
                        ForEach(saved, id: \.self) { url in
                            choice(.saved(url), title: url.deletingPathExtension().lastPathComponent)
                        }
                    }
                }
                if !demos.isEmpty {
                    Section("内置示例") {
                        ForEach(demos, id: \.self) { title in
                            choice(.demo(title), title: title)
                        }
                    }
                }
            }
            .overlay {
                if listing != nil && demos.isEmpty && saved.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .navigationTitle("换曲").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索曲名")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .watchLibrary(for: source.url) {
                do {
                    let next = try await SongLibrary.shared.listing(for: source)
                    guard !Task.isCancelled else { return }
                    listing = next
                    error = nil
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct LibraryView: View {
    @ObservedObject var studio: Studio
    let importFile: () -> Void
    let open: (SongChoice?) -> Void
    let read: () -> Void
    let about: () -> Void
    @State private var saved: [URL] = []
    @State private var removing: URL?
    @State private var current: URL?
    @State private var saving = false
    @Environment(\.scenePhase) private var phase
    private let library = SongLibrary.shared

    @State private var search = ""

    private func matches(_ name: String) -> Bool {
        search.isEmpty || name.localizedStandardContains(search)
    }

    var body: some View {
        let tracks = saved.filter { matches($0.deletingPathExtension().lastPathComponent) }
        let demos = Source.demoNames.filter(matches)
        NavigationStack {
            List {
                if search.isEmpty {
                    currentTrack
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    if let url = studio.lastExport {
                        ShareLink(item: url) {
                            Label("分享上次生成的视频", systemImage: "square.and.arrow.up")
                                .frame(minHeight: 44)
                        }
                        .listRowBackground(FlowDesign.surface)
                    }
                }
                if search.isEmpty || !tracks.isEmpty {
                    Section("我的 MIDI") {
                        if tracks.isEmpty {
                            Button(action: importFile) {
                                Label("导入 MIDI 或视频", systemImage: "folder.badge.plus").frame(minHeight: 44)
                            }
                        }
                        ForEach(tracks, id: \.self) { url in
                            let name = url.deletingPathExtension().lastPathComponent
                            Button { open(.saved(url)) } label: {
                                SongRow(title: name, current: current == url)
                            }
                            .swipeActions { Button("移除", role: .destructive) { removing = url } }
                        }
                    }.listRowBackground(FlowDesign.surface)
                }
                if !demos.isEmpty {
                    Section("内置示例") {
                        ForEach(demos, id: \.self) { title in
                            Button { open(.demo(title)) } label: {
                                SongRow(title: title, current: !studio.source.imported && studio.source.title == title)
                            }
                        }
                    }.listRowBackground(FlowDesign.surface)
                }
            }
            .overlay {
                if !search.isEmpty && tracks.isEmpty && demos.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .scrollContentBackground(.hidden).background(FlowDesign.ink)
            .scrollDismissesKeyboard(.interactively)
            .disabled(studio.busy || saving)
            .searchable(text: $search, prompt: "搜索曲名")
            .navigationTitle("曲库")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关于 PianoFlow", systemImage: "info.circle", action: about)
                        .labelStyle(.iconOnly)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("导入", action: importFile).disabled(studio.busy || saving)
                }
            }
            .watchLibrary(for: phase == .active ? studio.source.url : nil, refresh: reload)
            .onChange(of: studio.source.url) { _, _ in current = nil }
            .confirmationDialog("从曲库移除？原文件不受影响。", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible, presenting: removing) { url in
                Button("移除", role: .destructive) {
                    saving = true
                    Task {
                        defer { saving = false }
                        do { try await library.remove(url) }
                        catch { studio.message = error.localizedDescription }
                    }
                }
            }
        }
    }

    private var currentTrack: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("当前曲目").font(.caption.weight(.semibold)).foregroundStyle(FlowDesign.accent)
                Spacer()
                if studio.source.imported {
                    let added = current != nil
                    Button { save() } label: {
                        Label(added ? "已收藏" : "加入曲库", systemImage: added ? "bookmark.fill" : "bookmark")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }.buttonStyle(.plain).disabled(added)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(studio.source.title).font(.title.bold()).lineLimit(1).truncationMode(.middle)
                if let plan = studio.plan {
                    Text("\(ClipRange.clock(plan.duration))   ·   \(plan.meter)   ·   \(plan.bpm) BPM")
                        .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                }
            }
            HStack(spacing: 10) {
                Button { read() } label: {
                    Label("看谱", systemImage: "music.quarternote.3")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
                Button { open(nil) } label: {
                    Text("继续制作").frame(maxWidth: .infinity)
                }.buttonStyle(FlowAction())
            }
        }
        .padding(18)
        .background {
            GeometryReader { size in
                if let still = studio.still {
                    Image(decorative: still, scale: 1).resizable().scaledToFill()
                        .frame(width: size.size.width, height: size.size.height, alignment: .center)
                        .offset(y: studio.settings.portrait ? -size.size.width * 0.25 : 0)
                }
                LinearGradient(colors: [Color(red: 0.14, green: 0.12, blue: 0.24),
                                         FlowDesign.ink.opacity(0.89), FlowDesign.ink.opacity(0.44)],
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, FlowDesign.ink.opacity(0.86)],
                               startPoint: .center, endPoint: .bottom)
            }
        }
        .background(FlowDesign.surface)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.09)) }
    }

    private func reload() async {
        let source = studio.source
        do {
            let listing = try await library.listing(for: source)
            guard !Task.isCancelled, studio.source.url == source.url else { return }
            saved = listing.tracks
            current = listing.current
        } catch {
            if !Task.isCancelled && studio.source.url == source.url { studio.message = error.localizedDescription }
        }
    }

    private func save() {
        let source = studio.source
        saving = true
        Task {
            defer { saving = false }
            do { try await library.save(source) }
            catch { studio.message = error.localizedDescription }
        }
    }
}
#endif
