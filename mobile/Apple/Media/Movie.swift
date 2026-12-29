import AVFoundation
import CoreTransferable
import UniformTypeIdentifiers

// Never hold a provider URL after its access scope. A movie is disposable;
// the recognized working MIDI is the only input retained by Studio.
final class Movie: Transferable, Sendable {
    let url: URL
    let title: String

    private init(local: URL, original: URL) {
        url = local
        title = original.deletingPathExtension().lastPathComponent
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    static func copy(_ url: URL, to local: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 4_000_000_000
        else { throw FlowError("请选择 4 GB 以内的本地视频。") }
        try FileManager.default.copyItem(at: url, to: local)
    }

    static func fromFile(_ url: URL) async throws -> Movie {
        let local = try await Source.coordinatedCopy(url, movie: true)
        return Movie(local: local, original: url)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension.lowercased() == "mov" ? "mov" : "mp4")
            do {
                try Task.checkCancellation()
                try copy(received.file, to: local)
                try Task.checkCancellation()
                return Movie(local: local, original: received.file)
            } catch {
                try? FileManager.default.removeItem(at: local)
                throw error
            }
        }
    }

    func transcribe(resources: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> Source {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pcm = base.appendingPathExtension("f32")
        let mid = base.appendingPathExtension("mid")
        defer { try? FileManager.default.removeItem(at: pcm) }
        do {
            try Task.checkCancellation()
            let peak = try await extract(to: pcm)
            try Task.checkCancellation()
            progress(0)
            let signal = Progress(totalUnitCount: 1)
            try await withTaskCancellationHandler {
                try await PythonWorker.shared.run { check in
                    try check()
                    var error: NSError?
                    guard PFStart(resources.path, &error),
                          PFTranscribe(resources.appendingPathComponent("piano.onnx").path,
                                       pcm.path, mid.path, Double(peak), { value in
                        if signal.isCancelled { return false }
                        progress(value)
                        return true
                    }, &error) else {
                        try check()
                        throw error ?? FlowError("视频识别失败。")
                    }
                }
            } onCancel: { signal.cancel() }
            try Task.checkCancellation()
            return Source(url: mid, title: title, imported: true)
        } catch {
            try? FileManager.default.removeItem(at: mid)
            throw error
        }
    }

    // Audio only. Decode in bounded packets; never load the movie into Data.
    private func extract(to pcm: URL) async throws -> Float {
        let asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0, seconds <= 1800 else {
            throw FlowError("请选择时长不超过 30 分钟的视频。")
        }
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty,
              let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw FlowError("视频缺少画面或音轨，请选择有声的钢琴视频。")
        }
        guard FileManager.default.createFile(atPath: pcm.path, contents: nil) else {
            throw FlowError("无法创建临时音轨，请检查剩余空间。")
        }
        let file = try FileHandle(forWritingTo: pcm)
        defer { try? file.close() }
        let total = Int((seconds * 16000).rounded())
        var writer = try decode(asset, track: track, file: file, total: total, leftOnly: false)
        // Opposite-polarity stereo can cancel almost entirely in mono. As
        // on desktop, retry the whole recording with one channel rather than
        // switching channels mid-note or keeping two full PCM files.
        if writer.needsLeftChannel {
            try Task.checkCancellation()
            try file.truncate(atOffset: 0)
            try file.seek(toOffset: 0)
            writer = try decode(asset, track: track, file: file, total: total, leftOnly: true)
        }
        guard writer.peak >= 1e-5 else { throw FlowError("视频音轨接近静音。") }
        try writer.pad(to: total)
        return writer.peak
    }

    private func decode(_ asset: AVAsset, track: AVAssetTrack, file: FileHandle,
                        total: Int, leftOnly: Bool) throws -> PCMWriter {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw FlowError("无法读取此视频的音轨。") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? FlowError("音轨解码失败。") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var writer = PCMWriter(file: file, total: total, leftOnly: leftOnly)
        while writer.count < total {
            try Task.checkCancellation()
            let more = try autoreleasepool { () throws -> Bool in
                guard let audio = output.copyNextSampleBuffer() else { return false }
                try writer.append(audio)
                return true
            }
            if !more { break }
        }
        guard reader.status == .completed || (reader.status == .reading && writer.count == total) else {
            throw reader.error ?? FlowError("视频解码中断。")
        }
        return writer
    }

    // Preserve edit-list gaps without retaining decoded packets in memory.
    struct PCMWriter {
        let file: FileHandle
        let total: Int
        let leftOnly: Bool
        private(set) var peak: Float = 0
        private(set) var channelPeak: Float = 0
        var needsLeftChannel: Bool { !leftOnly && channelPeak >= 1e-5 && peak < 0.02 * channelPeak }
        private(set) var count = 0
        private static let silence = Data(count: 16000 * 4)

        mutating func pad(to position: Int) throws {
            while position > count {
                try Task.checkCancellation()
                let n = min(16000, position - count)
                try file.write(contentsOf: Self.silence.prefix(n * 4))
                count += n
            }
        }

        mutating func append(_ audio: CMSampleBuffer) throws {
            let n = CMSampleBufferGetNumSamples(audio)
            // Priming/metadata packets may have neither a format nor PCM.
            if n == 0 { return }
            guard n > 0, n <= 160000, let block = CMSampleBufferGetDataBuffer(audio),
                  let desc = CMSampleBufferGetFormatDescription(audio),
                  let fmt = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
                  fmt.pointee.mSampleRate == 16000, fmt.pointee.mBitsPerChannel == 32,
                  fmt.pointee.mFormatID == kAudioFormatLinearPCM,
                  fmt.pointee.mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved |
                                              kAudioFormatFlagIsBigEndian) == kAudioFormatFlagIsFloat else {
                throw FlowError("无法转换音轨采样格式。")
            }
            let channels = Int(fmt.pointee.mChannelsPerFrame)
            let stride = channels * MemoryLayout<Float>.stride
            guard (1...2).contains(channels), Int(fmt.pointee.mBytesPerFrame) == stride,
                  CMBlockBufferGetDataLength(block) == n * stride else {
                throw FlowError("音轨声道数据不完整。")
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(audio)
            guard pts.isNumeric, abs(pts.seconds) <= 1801 else { throw FlowError("视频时间戳无效。") }
            let pos = Int(CMTimeConvertScale(pts, timescale: 16000, method: .roundHalfAwayFromZero).value)
            // Keep the first timestamp (including negative preroll). For
            // subsequent packets tolerate up to 1 ms of resampling jitter
            // relative to the written clock, not the previous packet PTS.
            let aligned = count > 0 && abs(pos - count) <= 16 ? count : pos
            try pad(to: min(total, aligned))
            let skip = max(0, count - aligned)
            let length = min(n - skip, total - count)
            if length <= 0 { return }
            var samples = [Float](repeating: 0, count: length * channels)
            let status = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: skip * stride, dataLength: length * stride,
                                           destination: $0.baseAddress!)
            }
            guard status == noErr else { throw FlowError("无法读取音频数据。") }
            for i in 0..<length {
                let left = samples[i * channels], right = samples[(i + 1) * channels - 1]
                guard left.isFinite, right.isFinite else { throw FlowError("音轨含有无效数据。") }
                channelPeak = max(channelPeak, abs(left), abs(right))
                // Compact in place after reading both interleaved channels.
                samples[i] = leftOnly || channels == 1 ? left : 0.5 * left + 0.5 * right
                peak = max(peak, abs(samples[i]))
            }
            try samples.withUnsafeBytes { try file.write(contentsOf: $0.prefix(length * MemoryLayout<Float>.stride)) }
            count += length
        }
    }
}
