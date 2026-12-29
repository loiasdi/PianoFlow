import AVFoundation

enum ClipWriter {
    // Runs only on the dedicated worker, never on a UI, GPU or audio callback.
    static func write(_ plan: Plan, resources: URL, output: URL, portrait: Bool, style: Int,
                      showScore: Bool = true, showKeyNames: Bool = false,
                      check: () throws -> Void, progress: (Double) -> Void) throws {
        try check()
        guard !FileManager.default.fileExists(atPath: output.path)
        else { throw FlowError("目标文件已存在，请另选文件。") }
        let stream = try PianoTrack.Stream(plan, playback: .clip, resources: resources)
        var mix: [Float] = []
        var base = 0
        let estimate = Int64(plan.seconds * (plan.fps == 30 ? 700_000 : 1_100_000)) + 16_000_000
        if let free = try? output.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           Int64(free) < estimate { throw FlowError("可用空间不足，请清理空间或缩短选段。") }
        try check()
        let renderer = try FrameRenderer(resources: resources, portrait: portrait,
                                         systems: showScore ? plan.systems : [],
                                         showKeyNames: showKeyNames)
        let w = renderer.width, h = renderer.height
        try check()
        // Publish only a completed clip. A late completion after cancellation
        // must never remove a subsequent export using the same output URL.
        let staging = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        let writer = try AVAssetWriter(outputURL: staging, fileType: .mp4)
        var pending: [FrameRenderer.Pending] = []
        var finishing = false
        defer {
            for item in pending { try? item.finish() }
            renderer.flushUnusedTextures()
            if !finishing {
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: staging)
            }
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: plan.fps == 30 ? 5_000_000 : 8_000_000,
                AVVideoExpectedSourceFrameRateKey: plan.fps,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
            AVSampleRateKey: PianoTrack.rate, AVEncoderBitRateKey: 192000
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ])
        guard writer.canAdd(video) else { throw FlowError("不支持当前画幅。") }
        writer.add(video)
        guard writer.canAdd(audio) else { throw FlowError("不支持 AAC 编码。") }
        writer.add(audio)
        guard writer.startWriting() else { throw writer.error ?? FlowError("无法创建视频。") }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw FlowError("缺少视频帧池。") }
        var next = 0, audioPos = 0, written = 0
        let audioCount = stream.sampleCount
        var lastAdvance = ProcessInfo.processInfo.systemUptime
        while written < plan.frames || audioPos < audioCount {
            try check()
            guard writer.status == .writing else { throw writer.error ?? FlowError("视频写入中断。") }
            let advanced: Bool = try autoreleasepool {
                // Interleave and respect independent encoder backpressure.
                if audioPos < audioCount && audio.isReadyForMoreMediaData &&
                    (written == plan.frames || audioPos <= written * PianoTrack.rate / plan.fps + 4096 ||
                     !video.isReadyForMoreMediaData) {
                    if audioPos == base + mix.count / 2 {
                        base = audioPos
                        mix = try stream.chunk(at: base, count: min(8 * PianoTrack.rate, audioCount - base), check: check)
                    }
                    let n = min(1024, base + mix.count / 2 - audioPos)
                    let buf = try PianoTrack.packet(mix, at: audioPos - base, count: n, base: base)
                    guard audio.append(buf) else { throw writer.error ?? FlowError("无法写入音轨。") }
                    audioPos += n
                    if audioPos == audioCount { audio.markAsFinished() }
                    return true
                }
                if next < plan.frames && pending.count < 2 {
                    var pixel: CVPixelBuffer?
                    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess,
                          let pixel else { throw FlowError("分配画面内存失败。") }
                    pending.append(try renderer.submit(frame: next, style: style, pixel: pixel, check: check))
                    next += 1
                    return true
                }
                if let first = pending.first, video.isReadyForMoreMediaData {
                    try first.finish()
                    try check()
                    let t = CMTime(value: Int64(first.frame), timescale: Int32(plan.fps))
                    guard adaptor.append(first.image, withPresentationTime: t) else {
                        throw writer.error ?? FlowError("无法写入画面。")
                    }
                    pending.removeFirst()
                    written += 1
                    if written % 30 == 0 { renderer.flushUnusedTextures() }
                    if written == plan.frames { video.markAsFinished() }
                    if written % 4 == 0 && written < plan.frames {
                        progress(Double(written) / Double(plan.frames))
                    }
                    return true
                }
                return false
            }
            if advanced { lastAdvance = ProcessInfo.processInfo.systemUptime }
            else if ProcessInfo.processInfo.systemUptime - lastAdvance > 30 {
                throw FlowError("视频编码超时，请重试。")
            } else { Thread.sleep(forTimeInterval: 0.003) }
        }
        try check()
        writer.endSession(atSourceTime: CMTime(value: Int64(plan.frames), timescale: Int32(plan.fps)))
        finishing = true
        try finalize(staging: staging, output: output, check: check, begin: { completion in
            writer.finishWriting {
                withExtendedLifetime(writer) { completion() }
            }
        }, validate: {
            guard writer.status == .completed
            else { throw writer.error ?? FlowError("视频封装失败。") }
        })
        progress(1)
    }

    // Once finishing starts, its callback owns the lifetime of the staged file.
    // Cancellation can release the worker without racing the final write.
    static func finalize(staging: URL, output: URL, check: () throws -> Void,
                         timeout: DispatchTimeInterval = .seconds(30),
                         begin: (@escaping @Sendable () -> Void) -> Void,
                         validate: () throws -> Void) throws {
        let done = DispatchGroup()
        done.enter()
        begin { done.leave() }
        let deadline = DispatchTime.now() + timeout
        do {
            try check()
            while done.wait(timeout: min(deadline, .now() + .milliseconds(100))) == .timedOut {
                try check()
                if DispatchTime.now() >= deadline { throw FlowError("视频封装超时，请重试。") }
            }
            try validate()
            try check()
            try FileManager.default.moveItem(at: staging, to: output)
        } catch {
            done.notify(queue: .global(qos: .utility)) {
                try? FileManager.default.removeItem(at: staging)
            }
            throw error
        }
    }
}
