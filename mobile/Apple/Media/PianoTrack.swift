import AVFoundation
import Accelerate

// Bounded-memory dry mix. MIDI sustain is independent of mechanical key release.
struct PianoTrack {
    static let rate = 44100

    private struct Sample {
        let left, right: [Float]
        let start: Int
        let level: Float

        init(_ url: URL) throws {
            let file = try AVAudioFile(forReading: url)
            guard file.processingFormat.channelCount == 2, file.processingFormat.sampleRate == 44100,
                  file.length > 0, file.length < 44100 * 30,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                frameCapacity: AVAudioFrameCount(file.length))
            else { throw FlowError("钢琴采样格式不匹配。") }
            try file.read(into: buffer)
            guard let channels = buffer.floatChannelData, buffer.frameLength > 2
            else { throw FlowError("无法解码钢琴采样。") }
            let a = Array(UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength)))
            let b = Array(UnsafeBufferPointer(start: channels[1], count: Int(buffer.frameLength)))
            left = a; right = b
            var leftPeak: Float = 0, rightPeak: Float = 0
            vDSP_maxmgv(a, 1, &leftPeak, vDSP_Length(a.count))
            vDSP_maxmgv(b, 1, &rightPeak, vDSP_Length(b.count))
            let peak = max(leftPeak, rightPeak)
            let edge = a.indices.first { max(abs(a[$0]), abs(b[$0])) > peak * 0.012 } ?? 0
            start = max(0, edge - 140)
            level = 1 / max(peak, 0.001)
        }
    }

    // A clip is frame-aligned for the movie writer. The score uses the
    // complete song clock, independent of the editor's current selection.
    enum Playback: Sendable {
        case clip
        case score(from: Double)
    }

    struct Stream: Sendable {
        let plan: Plan
        let start: Double
        let resources: URL
        let sampleCount: Int
        let end: Double
        fileprivate let contentCount: Int

        init(_ plan: Plan, playback: Playback, resources: URL) throws {
            self.plan = plan
            self.resources = resources
            switch playback {
            case .clip: start = plan.start; end = plan.clipEnd
            case .score(let measure): start = measure; end = plan.duration
            }
            guard start.isFinite, start >= 0, start < plan.duration else { throw FlowError("试听时间超出曲长。") }
            // Keep the AAC track frame-aligned, but never mix the next
            // attack into the fractional frame after the selected end.
            let samples = max(1, Int(((end - start) * Double(rate)).rounded()))
            switch playback {
            case .clip: sampleCount = plan.frames * rate / plan.fps
            case .score: sampleCount = samples
            }
            contentCount = min(samples, sampleCount)
        }

        func playbackTime(at sample: AVAudioFramePosition) -> Double {
            // The player node runs at the stream's PCM rate, even if the
            // hardware mixer resamples. Preroll may precede sample zero.
            let position = max(0, min(sample, Int64(sampleCount)))
            return min(end, start + Double(position) / Double(rate))
        }

        func chunk(at pos: Int, count: Int, check: () throws -> Void) throws -> [Float] {
            guard pos >= 0, count > 0, count <= 8 * rate, pos <= sampleCount - count
            else { throw FlowError("音频分块范围无效。") }
            return try mix(self, pos: pos, count: count, check: check)
        }

        // Nonisolated async work: sample decoding and mixing never run on
        // the main actor or inside an audio rendering callback.
        func nextBuffer(at pos: Int) async throws -> AVAudioPCMBuffer {
            let n = min(4 * rate, sampleCount - pos)
            let pcm = try chunk(at: pos, count: n, check: Task.checkCancellation)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
                  let channels = buffer.floatChannelData else { throw FlowError("无法分配试听缓冲。") }
            buffer.frameLength = AVAudioFrameCount(n)
            for i in 0..<n {
                channels[0][i] = pcm[i * 2]
                channels[1][i] = pcm[i * 2 + 1]
            }
            return buffer
        }
    }

    private static func mix(_ stream: Stream, pos: Int, count: Int,
                            check: () throws -> Void) throws -> [Float] {
        try check()
        let start = stream.start + Double(pos) / Double(rate)
        let end = min(stream.end, stream.start + Double(pos + count) / Double(rate))
        var stereo = [Float](repeating: 0, count: count * 2)
        if pos >= stream.contentCount { return stereo }
        // Decode one root at a time. High pitches consume the source faster,
        // so truncating every file to a fixed number of seconds loses tails.
        var groups: [Int: [Plan.Note]] = [:]
        for note in stream.plan.notes {
            if note.at >= end { break }
            if note.sound + 1.25 <= start || note.at + 9 <= start { continue }
            let root = min(81, max(36, ((note.pitch + 1) / 3) * 3))
            groups[root, default: []].append(note)
        }
        for root in groups.keys.sorted() {
            try check()
            try autoreleasepool {
                let label = ["C","Ds","Fs","A"][(root % 12) / 3] + String(root / 12 - 1)
                let sample = try Sample(stream.resources.appendingPathComponent("Samples/\(label).mp3"))
                for note in groups[root, default: []] {
                    try check()
                    mixNote(note, root: root, sample: sample, start: stream.start, pos: pos, stereo: &stereo)
                }
            }
        }
        // A memoryless soft knee instead of normalizing each block. All
        // envelopes and note offsets use the clip clock, never block time.
        let valid = 2 * min(count, stream.contentCount - pos)
        if valid < stereo.count {
            for i in valid..<stereo.count { stereo[i] = 0 }
        }
        for i in 0..<valid {
            if i % 16384 == 0 { try check() }
            let j = pos + i / 2
            let v = stereo[i]
            let excess = max(0, abs(v) - 0.8)
            let limited = excess == 0 ? v : copysignf(0.8 + 0.15 * excess / (0.15 + excess), v)
            stereo[i] = limited * min(1, Float(j) / 180, Float(stream.contentCount - 1 - j) / 5500)
        }
        return stereo
    }

    private static func mixNote(_ note: Plan.Note, root: Int, sample: Sample,
                                start: Double, pos: Int, stereo: inout [Float]) {
        let count = stereo.count / 2
        let step = pow(2.0, Double(note.pitch - root) / 12)
        let offset = Int(((note.at - start) * Double(rate)).rounded()) - pos
        let hold = Int((note.sound - note.at) * Double(rate))
        let length = min(hold + rate * 5 / 4, rate * 9, Int(Double(sample.left.count - sample.start - 1) / step))
        let low = max(0, -offset), high = min(length, count - offset)
        if high <= low { return }
        let gain = sample.level * pow(Float(note.velocity) / 90, 1.55) * (note.hand == 0 ? 0.81 : 1)
        let pan = Float(note.pitch - 59) * 0.008
        for i in low..<high {
            let x = Double(i) * step
            let j = sample.start + Int(x)
            let f = Float(x - floor(x))
            let env = gain * min(1, Float(i) / 44, Float(length - i) / 800)
                * exp(-6.8 * Float(max(0, i - hold)) / Float(rate))
            let idx = 2 * (offset + i)
            stereo[idx] += (sample.left[j] * (1 - f) + sample.left[j+1] * f) * env * (1 - pan)
            stereo[idx+1] += (sample.right[j] * (1 - f) + sample.right[j+1] * f) * env * (1 + pan)
        }
    }

    static func packet(_ samples: [Float], at pos: Int, count: Int, base: Int = 0) throws -> CMSampleBuffer {
        guard pos >= 0, count > 0, count <= samples.count / 2 - pos else {
            throw FlowError("音频采样范围无效。")
        }
        let length = count * 2 * MemoryLayout<Float>.stride
        var block: CMBlockBuffer?
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 2,
                                   interleaved: true)
        guard let format, CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
              blockLength: length, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
              offsetToData: 0, dataLength: length, flags: 0, blockBufferOut: &block) == noErr,
              let block else { throw FlowError("无法创建音频缓冲。") }
        let status = try samples.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { throw FlowError("音频采样为空。") }
            return CMBlockBufferReplaceDataBytes(with: base.advanced(by: pos * 2 * MemoryLayout<Float>.stride),
                                          blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        var out: CMSampleBuffer?
        let pts = CMTime(value: Int64(base + pos), timescale: Int32(rate))
        guard status == noErr, CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil,
              dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
              formatDescription: format.formatDescription, sampleCount: count, presentationTimeStamp: pts,
              packetDescriptions: nil, sampleBufferOut: &out) == noErr, let out
        else { throw FlowError("音频封装失败。") }
        return out
    }
}
