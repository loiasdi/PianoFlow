import Foundation
import SwiftUI
import AVFoundation
import Metal

@main struct Smoke {
    static func testMoviePackets() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let file = try FileHandle(forWritingTo: path)
        defer { try? file.close() }
        var writer = Movie.PCMWriter(file: file, total: 34, leftOnly: false)
        var empty: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: true,
                makeDataReadyCallback: nil, refcon: nil, formatDescription: nil, sampleCount: 0,
                sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 0,
                sampleSizeArray: nil, sampleBufferOut: &empty) == noErr, let empty
        else { throw FlowError("cannot create PCM fixtures") }
        func packet(_ at: Int64, _ samples: [Float], channels: Int = 1) throws -> CMSampleBuffer {
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                             channels: AVAudioChannelCount(channels), interleaved: true)
            else { throw FlowError("cannot create PCM format") }
            var block: CMBlockBuffer?
            let length = samples.count * MemoryLayout<Float>.stride
            guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length,
                      blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                      dataLength: length, flags: 0, blockBufferOut: &block) == noErr, let block else {
                throw FlowError("cannot allocate test packet")
            }
            let status = samples.withUnsafeBytes {
                CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                              offsetIntoDestination: 0, dataLength: length)
            }
            var audio: CMSampleBuffer?
            guard status == noErr, CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil,
                      dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
                      formatDescription: format.formatDescription, sampleCount: samples.count / channels,
                      presentationTimeStamp: CMTime(value: at, timescale: 16000),
                      packetDescriptions: nil, sampleBufferOut: &audio) == noErr, let audio
            else { throw FlowError("cannot create test packet") }
            return audio
        }
        try writer.append(empty)
        try writer.append(packet(-1, [99, 1, 2, 3])) // Drop negative preroll, not sample zero.
        try writer.append(packet(4, [4, 5, 6]))     // +1 sample
        try writer.append(empty)
        try writer.append(packet(5, [7, 8, 9]))     // -1 sample
        try writer.append(packet(29, [10, 11]))     // 20-sample edit gap
        try writer.append(packet(12, [Float](repeating: 99, count: 19) + [12, 13, 14, 99]))
        let expected: [Float] = (1...9).map(Float.init) + [Float](repeating: 0, count: 20) + [10, 11, 12, 13, 14]
        guard writer.count == 34, writer.peak == 14,
              try Data(contentsOf: path) == expected.withUnsafeBytes({ Data($0) }) else {
            throw FlowError("PCM timing inserted or dropped samples")
        }
        let inverted = try packet(-1, [1, -1, 0.5, -0.5, -0.25, 0.25], channels: 2)
        let ordinary = try packet(0, [1, 0.5, 0, -0.5], channels: 2)
        for (input, leftOnly, retry, values) in [
            (inverted, false, true, [Float](repeating: 0, count: 2)),
            (inverted, true, false, [Float(0.5), -0.25]),
            (ordinary, false, false, [Float(0.75), -0.25])
        ] {
            try file.truncate(atOffset: 0)
            try file.seek(toOffset: 0)
            var stereo = Movie.PCMWriter(file: file, total: 2, leftOnly: leftOnly)
            try stereo.append(input)
            guard stereo.needsLeftChannel == retry, stereo.count == 2,
                  try Data(contentsOf: path) == values.withUnsafeBytes({ Data($0) })
            else { throw FlowError("stereo downmix or polarity fallback failed") }
        }
        print("PCM: empty packets, preroll, jitter, edits, stereo and polarity fallback OK")
    }

    @MainActor static func testBlockedImport(_ file: URL) async throws {
        let manager = FileManager.default
        let target = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mid")
        try manager.copyItem(at: file, to: target)
        defer { try? manager.removeItem(at: target) }
        let gate = DispatchSemaphore(value: 0)
        let (events, ready) = AsyncStream<Void>.makeStream()
        DispatchQueue.global().async {
            defer { ready.finish() }
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: target, options: [], error: &error) { _ in
                ready.yield(())
                _ = gate.wait(timeout: .now() + 10)
            }
        }
        defer { gate.signal() }
        var signals = events.makeAsyncIterator()
        guard await signals.next() != nil else { throw FlowError("could not hold file coordination") }
        let studio = Studio()
        studio.load(file: target)
        try await Task.sleep(nanoseconds: 150_000_000)
        guard studio.readingFile && studio.busy else { throw FlowError("reader didn't wait for writer") }
        let started = Date()
        let plan = try await PythonWorker.shared.run { _ in
            try Plan.load(Bundle.main.bundleURL, file: file, split: 0, fps: 30, start: 0, track: -1)
        }
        guard plan.notes.count == 83 && studio.readingFile else { throw FlowError("import blocked CPython") }
        studio.stop()
        while studio.busy && Date().timeIntervalSince(started) < 5 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard !studio.busy && !studio.readingFile && studio.message == nil && !studio.source.imported
        else { throw FlowError("cancel did not interrupt coordinator") }
        print("Blocked import: independent plan and cancellation OK")
    }

    static func testAtlas(_ plan: Plan) throws {
        guard MusicSystem.available, plan.systems.count == 4, let device = MTLCreateSystemDefaultDevice()
        else { throw FlowError("missing score resources") }
        let w = 720, h = 1280, plane = w * h
        let atlas = ScoreAtlas(systems: plan.systems, width: w, height: h)
        let first = try atlas.buffer(for: 0, on: device)
        let turn = Int(ceil(plan.systems[1].at[0] * Double(plan.fps)))
        guard plan.systems[1].turnFrame == turn,
              try atlas.buffer(for: turn - 1, on: device) === first else {
            throw FlowError("early score page turn")
        }
        let second = try atlas.buffer(for: turn, on: device)
        let pixels = UnsafeBufferPointer(start: first.contents().assumingMemoryBound(to: UInt8.self), count: plane)
        guard first !== second, pixels[0..<(170 * w)].filter({ $0 > 120 }).count > 2000,
              memcmp(first.contents(), second.contents(), plane) != 0,
              memcmp(first.contents().advanced(by: plane), second.contents(), plane) == 0 else {
            throw FlowError("empty, inverted or stale sheet texture")
        }
        print("Grand staff: projected rows, immutable atlas and page turn OK")
    }

    @MainActor static func testLifecycle() async throws {
        let suite = "PianoFlow.tests." + UUID().uuidString
        guard let preferences = UserDefaults(suiteName: suite) else { throw FlowError("no test defaults") }
        defer { preferences.removePersistentDomain(forName: suite) }
        let studio = Studio(preferences: preferences)
        func settle(expectError: Bool = false) async throws {
            let deadline = Date().addingTimeInterval(120)
            while studio.busy && Date() < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            if studio.busy { studio.stop(); throw FlowError("Studio timed out") }
            guard !studio.cancelling else { throw FlowError("cancelling flag did not reset") }
            if expectError {
                guard studio.message != nil else { throw FlowError("missing import error") }
                studio.message = nil
            } else if let message = studio.message { throw FlowError(message) }
        }
        studio.sceneChanged(.active)
        studio.stop()
        guard studio.busy, studio.cancelling else { throw FlowError("cancel not acknowledged") }
        studio.sceneChanged(.background)
        studio.sceneChanged(.active)
        try await settle()
        studio.sceneChanged(.inactive)
        studio.sceneChanged(.active)
        guard studio.plan == nil, !studio.busy else { throw FlowError("manual cancellation restarted loading") }
        // Keep the main actor until all three transitions have arrived. The
        // first task cannot unwind before the second .active notification.
        studio.settings.fps = 60
        studio.load()
        studio.sceneChanged(.background)
        studio.sceneChanged(.active)
        try await settle()
        guard (studio.plan?.frames ?? 0) > 720, studio.settings.length == studio.plan?.duration, studio.still != nil
        else { throw FlowError("cold-start cancellation lost the initial preview") }
        guard !studio.settings.portrait, studio.still?.width == 1280, studio.still?.height == 720
        else { throw FlowError("default preview must be landscape") }
        if let initial = studio.plan {
            try testAtlas(initial)
            let bar = initial.systems[1].at[1]
            guard let cursor = ScoreCursor(plan: initial, selected: 0, playing: 3),
                  cursor.number == 3, cursor.start == bar,
                  ScoreCursor.bar(at: bar, in: initial.systems) == 3,
                  ScoreCursor.bar(at: bar - 0.01, in: initial.systems) == 2,
                  ScoreCursor(plan: initial, selected: 1, playing: nil)?.number == 1,
                  ScoreCursor(plan: initial, selected: 5000, playing: nil)?.number == 0
            else { throw FlowError("score actions not aligned to visible measure") }
            let cut = studio.settings.startingAtMeasure(cursor.start, duration: initial.duration)
            let earlier = cut.startingAtMeasure(initial.systems[0].at[1], duration: initial.duration)
            guard cut.start == bar, cut.length == initial.duration - bar,
                  earlier.length == initial.duration - earlier.start,
                  cut.selectingFullSong(duration: initial.duration) == studio.settings
            else { throw FlowError("score selection or full-song reset changed settings") }
            print("Measure highlight, cut, tail anchor and whole-song restoration OK")
            for offset in [0.0, initial.systems[1].at[0], initial.duration - 0.5] {
                let stream = try PianoTrack.Stream(initial, playback: .score(from: offset), resources: Bundle.main.bundleURL)
                var read = 0, peak: Float = 0
                while read < stream.sampleCount {
                    let block = try await stream.nextBuffer(at: read)
                    guard block.format.channelCount == 2, let channels = block.floatChannelData,
                          block.frameLength <= 4 * PianoTrack.rate else { throw FlowError("invalid playback block") }
                    for j in 0..<Int(block.frameLength) { peak = max(peak, abs(channels[0][j])) }
                    read += Int(block.frameLength)
                }
                guard abs(Double(read) / Double(PianoTrack.rate) - min(initial.seconds, initial.duration - offset)) < 1.0 / Double(initial.fps),
                      read == stream.sampleCount, peak > 0, peak < 1
                else { throw FlowError("audition length or PCM mismatch") }
                if offset == 0 {
                    let a = try stream.chunk(at: 0, count: 8 * PianoTrack.rate, check: {})
                    let b = try stream.chunk(at: 8 * PianoTrack.rate, count: 1000, check: {})
                    let cross = try stream.chunk(at: 8 * PianoTrack.rate - 1000, count: 2000, check: {})
                    guard Array(a.suffix(2000)) + b == cross, cross.contains(where: { $0 != 0 }) else {
                        throw FlowError("audible splice or missing tail at chunk boundary")
                    }
                }
            }
            let audition = studio.audition
            audition.toggle(initial, playback: .clip)
            studio.pageChanged(editor: false)
            guard !audition.active else { throw FlowError("audition survived a tab change") }
            audition.toggle(initial, playback: .score(from: initial.systems[1].at[0]))
            studio.sceneChanged(.inactive)
            studio.pageChanged(editor: true)
            studio.sceneChanged(.active)
            try await Task.sleep(for: .milliseconds(100))
            guard !audition.active, studio.message == nil else { throw FlowError("cancelled audition restarted") }
            audition.toggle(initial, playback: .score(from: initial.duration))
            for _ in 0..<100 where audition.active { try await Task.sleep(for: .milliseconds(10)) }
            guard !audition.active, studio.message != nil else { throw FlowError("audition error not delivered") }
            studio.message = nil
            print("Audition: streaming stereo, measure, tail, tab/scene cancellation and error delivery OK")
        }
        print("Cold start: manual stop vs rapid background/foreground recovery OK")
        var openedMovie = false
        let priorPlan = studio.plan
        studio.load(movie: {
            openedMovie = true
            throw FlowError("cancelled movie provider was called")
        })
        studio.stop()
        studio.stop()
        try await settle()
        guard !openedMovie, studio.movieProgress == nil, studio.plan === priorPlan else {
            throw FlowError("early movie cancellation started work or replaced plan")
        }
        print("Early video cancellation: provider untouched and current plan retained")
        defer { studio.clearClip() }
        studio.export()
        studio.sceneChanged(.inactive)
        try await settle()
        guard studio.result != nil, studio.player?.rate == 0
        else { throw FlowError("inactive transition cancelled export or played in background") }
        print("Inactive scene: full-song export completed without autoplay")
        studio.sceneChanged(.active)
        var draft = studio.settings
        draft.start = 1.7; draft.length = 5; draft.fps = 30
        let original = studio.result
        studio.apply(draft)
        studio.stop()
        try await settle()
        guard !studio.needsUpdate, studio.result == original, studio.settings.start == 0 else {
            throw FlowError("cancelled edit changed the preview")
        }
        draft.portrait = true
        draft.showScore = false
        studio.apply(draft)
        try await settle()
        guard studio.result == nil, let original, original == studio.lastExport,
              FileManager.default.fileExists(atPath: original.path) else {
            throw FlowError("editing removed previous video")
        }
        guard studio.still?.width == 720, studio.still?.height == 1280,
              studio.plan?.systems.count == 4, !studio.settings.showScore, studio.plan?.frames == 150, studio.plan?.start == 1.7, !studio.needsUpdate else {
            throw FlowError("trim was not applied")
        }
        guard let trimmed = studio.plan else { throw FlowError("no trimmed plan") }
        let measure = trimmed.systems[1].at[0]
        let clip = try PianoTrack.Stream(trimmed, playback: .clip, resources: Bundle.main.bundleURL)
        let score = try PianoTrack.Stream(trimmed, playback: .score(from: measure), resources: Bundle.main.bundleURL)
        guard clip.start == 1.7, clip.sampleCount == 5 * PianoTrack.rate,
              score.start == measure, score.sampleCount > clip.sampleCount,
              abs(score.playbackTime(at: .max) - trimmed.duration) <= 1 / Double(PianoTrack.rate),
              score.playbackTime(at: -512) == measure, clip.playbackTime(at: .min) == clip.start,
              clip.playbackTime(at: .max) == 6.7,
              try await score.nextBuffer(at: clip.sampleCount).frameLength > 0 else {
            throw FlowError("score capped by trimmed clip or invalid audition clock")
        }
        print("Score plays beyond the 5 s edit; preroll and end clocks bounded")
        // Check the same scoreless frame with labels off, on, then off again.
        func previewPixels() throws -> Data {
            guard let data = studio.still?.dataProvider?.data else { throw FlowError("missing poster") }
            return data as Data
        }
        let plain = try previewPixels()
        guard !studio.settings.showKeyNames else { throw FlowError("key names must be opt-in") }
        let identity = studio.scoreIdentity
        draft.showKeyNames = true
        studio.apply(draft)
        try await settle()
        let marked = try previewPixels()
        guard studio.scoreIdentity == identity, let image = studio.still, image.bitsPerPixel == 32, marked.count == plain.count,
              !studio.settings.showScore, Studio(preferences: preferences).settings.showKeyNames else {
            throw FlowError("key names not rendered or persisted")
        }
        // This fixture spans C4. Check the outer quarters separately to catch
        // signed coordinate errors that drop only the bass half of the labels.
        let quarter = image.width / 4
        for x in [0, image.width - quarter] {
            let changedRows = (0..<image.height).filter { row in
                let start = row * image.bytesPerRow + x * 4
                let band = start..<(start + quarter * 4)
                return marked[band] != plain[band]
            }
            guard changedRows.count > 20, changedRows.count < 150 else {
                throw FlowError("key names missing or outside keyboard at column \(x)")
            }
        }
        draft.showKeyNames = false
        studio.apply(draft)
        try await settle()
        guard try previewPixels() == plain, !Studio(preferences: preferences).settings.showKeyNames else {
            throw FlowError("key names not removed")
        }
        print("Key names: opt-in, scoreless poster, persistence and pixel restoration OK")
        studio.export()
        studio.pageChanged(editor: false)
        try await settle()
        guard studio.player?.rate == 0 else { throw FlowError("export played behind another tab") }
        studio.pageChanged(editor: true)
        guard let url = studio.result, studio.lastExport == nil, !FileManager.default.fileExists(atPath: original.path) else { throw FlowError("trimmed output missing") }
        let asset = AVURLAsset(url: url)
        for kind in [AVMediaType.audio, .video] {
            guard let stream = try await asset.loadTracks(withMediaType: kind).first,
                  abs(try await stream.load(.timeRange).duration.seconds - 5) < 0.001 else {
                throw FlowError("trimmed stream duration mismatch")
            }
        }
        studio.load(demo: "余晖")
        try await settle()
        guard studio.scoreIdentity != identity, let plan = studio.plan, studio.settings.start == 0, studio.settings.length == plan.duration,
              studio.result == nil else { throw FlowError("new song kept previous selection") }
        print("Trim: cancellation, 1.7–6.7 s audio/video and short-song reset OK")
        let fm = FileManager.default
        let testFile = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mid")
        defer {
            try? fm.removeItem(at: testFile)
            if studio.source.imported { try? fm.removeItem(at: studio.source.url) }
        }
        try fm.copyItem(at: Source.demo("星汐").url, to: testFile)
        studio.load(file: testFile)
        try await settle()
        var trim = studio.settings
        trim.start = 1.7; trim.length = 2
        studio.apply(trim)
        try await settle()
        let working = studio.source.url, activePlan = studio.plan
        studio.load(file: testFile)
        try await settle()
        guard studio.plan === activePlan, studio.settings == trim, studio.source.url == working else {
            throw FlowError("reimporting identical MIDI reset the edit")
        }
        try Data([0x00]).write(to: testFile, options: .atomic)
        studio.load(file: testFile)
        try await settle(expectError: true)
        guard studio.plan === activePlan, studio.settings == trim, studio.source.url == working,
              fm.fileExists(atPath: working.path), studio.lastExport == url else {
            throw FlowError("invalid replacement damaged current song or previous export")
        }
        try Data(contentsOf: Source.demo("余晖").url).write(to: testFile, options: .atomic)
        studio.load(file: testFile)
        try await settle()
        guard studio.plan !== activePlan, studio.source.url != working, studio.settings.start == 0,
              studio.plan?.notes.count == 65, !fm.fileExists(atPath: working.path) else {
            throw FlowError("same-name MIDI revision did not replace old working copy")
        }
        print("MIDI reimport: identical edit preserved, invalid rolled back, same-name revision loaded")
        let extras = Source.demoNames.filter { !["星汐", "余晖", "琉璃花园"].contains($0) }
        guard (ProcessInfo.processInfo.environment["PF_LOCAL_DEMOS"] == "YES") == !extras.isEmpty
        else { throw FlowError("unexpected demo set") }
        for title in extras {
            studio.load(demo: title)
            try await settle()
            guard let take = studio.plan, studio.source.title == title, !studio.source.imported,
                  studio.still != nil, !take.systems.isEmpty, !take.notes.isEmpty,
                  take.start == 0, studio.settings.length == take.duration
            else { throw FlowError("MIDI demo could not open in the editor") }
            let audio = try PianoTrack.Stream(take, playback: .score(from: 0), resources: Bundle.main.bundleURL)
            guard try await audio.nextBuffer(at: 0).frameLength > 0 else { throw FlowError("missing demo audio") }
            print("MIDI example \(title): \(take.notes.count) notes, \(take.systems.count) score systems, poster + audio OK")
        }
    }

    static func testFinishing(_ directory: URL) throws {
        for cancel in [true, false] {
            let staging = directory.appendingPathComponent("partial.mp4")
            let output = directory.appendingPathComponent("result.mp4")
            try Data([1]).write(to: staging)
            var complete: (@Sendable () -> Void)?
            do {
                try ClipWriter.finalize(staging: staging, output: output, check: {
                    if cancel { throw CancellationError() }
                }, timeout: .milliseconds(2), begin: { complete = $0 }, validate: {})
                throw FlowError("unfinished file was published")
            } catch is CancellationError where cancel {
            } catch let error as FlowError where !cancel && error.message.contains("超时") {}
            guard let complete, FileManager.default.fileExists(atPath: staging.path),
                  !FileManager.default.fileExists(atPath: output.path)
            else { throw FlowError("cleanup raced the writer") }
            try Data([2]).write(to: output)
            complete()
            for _ in 0..<200 where FileManager.default.fileExists(atPath: staging.path) {
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard !FileManager.default.fileExists(atPath: staging.path),
                  try Data(contentsOf: output) == Data([2])
            else { throw FlowError("late cleanup leaked or removed the new export") }
            try FileManager.default.removeItem(at: output)
        }
        print("Delayed writer completion: cancellation and timeout cleanup OK")
    }

    static func main() async {
        do {
            var edit = Settings()
            edit.start = 5; edit.length = 5
            let range = ClipRange(edit, duration: 20)
            guard range.moved(from: 75, to: 95, width: 200) == 7,
                  range.moved(from: 75, to: -20, width: 200) == 0,
                  range.moved(from: 75, to: 250, width: 200) == 15,
                  range.moved(from: 160, to: 160, width: 200) == 13.5,
                  ClipRange.clock(59.99) == "01:00.0",
                  ClipRange(edit, duration: 0.2).length == 0.2 else {
                throw FlowError("timeline mapping failed")
            }
            let left = edit.drag(from: 49, to: 69, width: 200, duration: 20)
            let right = edit.drag(from: 104, to: 74, width: 200, duration: 20)
            guard left.start == 7, left.length == 3, right.start == 5, right.length == 2,
                  edit.drag(from: 75, to: 130, width: 200, duration: 20).start == 10.5,
                  edit.drag(from: 100, to: 300, width: 200, duration: 20).length == 15,
                  edit.drag(from: 50, to: 400, width: 200, duration: 20).length == 0.5 else {
                throw FlowError("trim handles moved the wrong edge")
            }
            edit.start = 1799.5; edit.length = 0.5
            let tailBox = ClipRange(edit, duration: 1800).bounds(width: 300)
            let middle = (tailBox.lowerBound + tailBox.upperBound) / 2
            let slide = edit.drag(from: middle, to: middle - 8, width: 300, duration: 1800)
            let extend = edit.drag(from: tailBox.lowerBound, to: tailBox.lowerBound - 4,
                                   width: 300, duration: 1800)
            guard tailBox.upperBound == 300, slide.start < edit.start, slide.length == 0.5,
                  abs(extend.start - 1799.1) < 1e-8, abs(extend.length - 0.9) < 1e-8,
                  edit.drag(from: tailBox.lowerBound, to: 0, width: 300, duration: 1800).length > 12 else {
                throw FlowError("sub-pixel trim hit area does not match the handles")
            }
            edit.start = 1.347; edit.length = 5
            let nudge = edit.drag(from: 40, to: 44, width: 200, duration: 20)
            guard abs(nudge.start - 1.747) < 1e-8 else { throw FlowError("lost sub-tenth measure alignment") }
            var minimum = edit
            minimum.start = 0.1; minimum.length = 0.5
            let minBox = ClipRange(minimum, duration: 20).bounds(width: 200)
            guard minimum.drag(from: minBox.lowerBound, to: 30, width: 200, duration: 20) == minimum
            else { throw FlowError("dragging past the minimum reloaded an unchanged trim") }
            print("Clip gestures: both edges, center, limits, narrow clips and measure alignment OK")
            guard edit.startingAtMeasure(8, duration: 20).length == 5,
                  edit.startingAtMeasure(19.95, duration: 20).start == 19.5,
                  edit.startingAtMeasure(0, duration: 0.25).length == 0.25
            else { throw FlowError("invalid fixed-length clip at score boundary") }
            try testMoviePackets()
            let args = CommandLine.arguments
            let resources = URL(fileURLWithPath: args[1])
            let output = URL(fileURLWithPath: args[2])
            let landscape = output.deletingPathExtension().appendingPathExtension("wide.mp4")
            let file = resources.appendingPathComponent("Demos/星汐.mid")
            let worker = PythonWorker.shared
            if let path = ProcessInfo.processInfo.environment["PF_MOVIE_FIXTURE"] {
                let input = URL(fileURLWithPath: path)
                let movie = try await Movie.fromFile(input)
                let take = try await movie.transcribe(resources: resources, progress: { _ in })
                defer { try? FileManager.default.removeItem(at: take.url) }
                let duration = try await AVURLAsset(url: input).load(.duration).seconds
                let takePlan = try await worker.run { check in
                    let plan = try Plan.load(resources, file: take.url, split: 0, fps: 30, start: 0, track: -1)
                    guard abs(plan.duration - duration) < 0.04 else { throw FlowError("movie added lead or tail: \(plan.duration) vs \(duration)") }
                    if ProcessInfo.processInfo.environment["PF_EXPORT_MOVIE"] == "1" {
                        let movieOutput = output.deletingPathExtension().appendingPathExtension("movie.mp4")
                        try ClipWriter.write(plan, resources: resources, output: movieOutput,
                                             portrait: true, style: 0, check: check, progress: { _ in })
                    }
                    return plan
                }
                guard takePlan.notes.count > 0, take.title == input.deletingPathExtension().lastPathComponent,
                      take.url != input, FileManager.default.fileExists(atPath: input.path) else {
                    throw FlowError("movie import lost original or recognized no notes")
                }
                if duration <= 20 {
                    let second = try await movie.transcribe(resources: resources, progress: { _ in })
                    defer { try? FileManager.default.removeItem(at: second.url) }
                    guard second.url != take.url, try Data(contentsOf: second.url) == Data(contentsOf: take.url)
                    else { throw FlowError("repeated recognition changed MIDI") }
                    print("Two consecutive native recognitions produced identical MIDI")
                }
                print("Video → PCM → native ONNX → MIDI → plan: \(takePlan.notes.count) notes, \(takePlan.duration)s")
            }
            try await testLifecycle()
            try await testBlockedImport(file)
            do {
                let manager = FileManager.default
                let scratch = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
                defer { try? manager.removeItem(at: scratch) }
                try testFinishing(scratch)
                let copy = try await Source.copyFile(file)
                defer { try? manager.removeItem(at: copy.url) }
                guard copy.imported, copy.url != file, try Data(contentsOf: copy.url) == Data(contentsOf: file),
                      (try? await Source.copyFile(scratch)) == nil
                else { throw FlowError("coordinated file validation failed") }
                let library = SongLibrary(directory: scratch.appendingPathComponent("MIDI"))
                try await library.save(copy)
                try await library.save(copy)
                let tracks = try await library.tracks()
                guard tracks.count == 1, try Data(contentsOf: tracks[0]) == Data(contentsOf: file)
                else { throw FlowError("library save failed") }
                let different = Source(url: resources.appendingPathComponent("Demos/余晖.mid"),
                                       title: copy.title, imported: true)
                guard try await library.listing(for: different).current == nil else {
                    throw FlowError("different MIDI shown as current by title alone")
                }
                try await library.save(different)
                let second = try await library.listing(for: different)
                guard let match = second.current, match != tracks[0], second.tracks.count == 2 else {
                    throw FlowError("numbered MIDI copy not identified")
                }
                let demo = Source.demo("星汐")
                guard SongChoice.demo(demo.title).isCurrent(demo, savedURL: nil, hasPlan: true),
                      !SongChoice.demo(demo.title).isCurrent(demo, savedURL: nil, hasPlan: false),
                      !SongChoice.demo(copy.title).isCurrent(copy, savedURL: tracks[0], hasPlan: true),
                      !SongChoice.saved(tracks[0]).isCurrent(different, savedURL: match, hasPlan: true),
                      SongChoice.saved(match).isCurrent(different, savedURL: match, hasPlan: true) else {
                    throw FlowError("song picker confused current and same-name sources")
                }
                print("Song picker: demo, retry, saved and same-name tracks OK")
                try await library.remove(tracks[0])
                try await library.save(different)
                guard try await library.tracks() == [match] else { throw FlowError("gap duplicated a saved MIDI") }
                try await library.remove(match)
                guard try await library.tracks().isEmpty, manager.fileExists(atPath: copy.url.path)
                else { throw FlowError("library removal affected working copy") }
                print("MIDI copy, library save, deduplication and non-destructive removal OK")
                for title in [String(repeating: "x", count: 251), String(repeating: "琴🎹", count: 36)] {
                    let a = Source(url: copy.url, title: title, imported: true)
                    let b = Source(url: different.url, title: title, imported: true)
                    try await library.save(a)
                    try await library.save(b)
                    try await library.save(b)
                    let first = try await library.listing(for: a)
                    let second = try await library.listing(for: b)
                    guard let one = first.current, let two = second.current,
                          one != two, second.tracks.count == 2, two.lastPathComponent.hasSuffix(" (2).mid"),
                          second.tracks.allSatisfy({ $0.lastPathComponent.utf8.count <= 255 })
                    else { throw FlowError("long-title collision lost or duplicated MIDI") }
                    try await library.remove(one)
                    try await library.remove(two)
                }
                let missing = Source(url: scratch.appendingPathComponent("missing.mid"), title: "Missing", imported: true)
                guard (try? await library.save(missing)) == nil,
                      try manager.contentsOfDirectory(atPath: scratch.appendingPathComponent("MIDI").path).isEmpty
                else { throw FlowError("failed save left a partial library entry") }
                print("Library: long Unicode/ASCII collisions, save failure and staging cleanup OK")
            }
            let (events, ready) = AsyncStream<Void>.makeStream()
            let resume = DispatchSemaphore(value: 0)
            let export = Task.detached {
                defer { ready.finish() }
                try await worker.run { check in
                    let plan = try Plan.load(resources, file: file, split: 0, fps: 30, start: 0, track: -1)
                    print("Python \(plan.python), NumPy \(plan.numpy), \(plan.notes.count) notes")
                    guard plan.notes.count == 83 && plan.frames > 360 else { throw FlowError("unexpected plan") }
                    var first = true
                    try ClipWriter.write(plan, resources: resources, output: output,
                                         portrait: true, style: 0, check: check) { _ in
                        if first {
                            first = false
                            ready.yield(())
                            _ = resume.wait(timeout: .now() + 5)
                        }
                    }
                }
            }
            var signals = events.makeAsyncIterator()
            let started = await signals.next() != nil
            // This export owns the only interpreter. A queued job from a
            // second window must cancel without waiting for the export.
            do {
                defer { resume.signal() }
                let queued = Task.detached {
                    try await worker.run { _ in throw FlowError("cancelled queued job ran") }
                }
                try await Task.sleep(for: .milliseconds(100))
                let cancellation = ContinuousClock.now
                queued.cancel()
                do {
                    try await queued.value
                    throw FlowError("queued job did not cancel")
                } catch is CancellationError {}
                guard cancellation.duration(to: .now) < .seconds(2) else {
                    throw FlowError("cancelling queued work waited for the running export")
                }
                print("Queued cancellation released the waiting window before the running export")
                export.cancel()
            }
            do {
                try await export.value
                throw FlowError("cancellation ignored")
            } catch is CancellationError {}
            guard started && !FileManager.default.fileExists(atPath: output.path)
            else { throw FlowError("cancelled export left a file or did not start") }
            print("Cancelled after first 4 frames; no partial file")

            try await worker.run { check in
                guard (try? PianoTrack.packet([0, 0], at: 1, count: 1)) == nil
                else { throw FlowError("out-of-range PCM packet accepted") }
                let other = resources.appendingPathComponent("Demos/余晖.mid")
                let full = try Plan.load(resources, file: other, split: 0, fps: 60, start: 0, track: -1)
                // The first attack is at 0.340 s, inside the padded video
                // frame but outside the selected audio range.
                let silent = try Plan.load(resources, file: other, split: 0, fps: 30, start: 0, track: -1, length: 0.335)
                let silentStream = try PianoTrack.Stream(silent, playback: .clip, resources: resources)
                let silentMix = try silentStream.chunk(at: 0, count: silentStream.sampleCount, check: check)
                guard silent.clipEnd < silent.notes[0].at, silent.seconds > silent.notes[0].at,
                      silentMix.allSatisfy({ $0 == 0 }), silentStream.playbackTime(at: .max) == silent.clipEnd
                else { throw FlowError("attack leaked past trim boundary") }
                let partial = try Plan.load(resources, file: other, split: 0, fps: 30, start: 0.2, track: -1, length: 0.505)
                let partialStream = try PianoTrack.Stream(partial, playback: .clip, resources: resources)
                let partialMix = try partialStream.chunk(at: 0, count: partialStream.sampleCount, check: check)
                let cutoff = 2 * Int((0.505 * Double(PianoTrack.rate)).rounded(.up))
                guard partialMix.count > cutoff, partialMix[..<cutoff].contains(where: { $0 != 0 }),
                      partialMix[cutoff...].allSatisfy({ $0 == 0 }) else {
                    throw FlowError("partial frame was not padded with silence")
                }
                print("Fractional trim: next attack excluded, tail faded and zero padded")
                let tail = try Plan.load(resources, file: other, split: 0, fps: 60, start: full.duration - 0.5, track: -1)
                let tailStream = try PianoTrack.Stream(tail, playback: .clip, resources: resources)
                let tailMix = try tailStream.chunk(at: 0, count: tailStream.sampleCount, check: check)
                let peak = tailMix.reduce(Float(0)) { max($0, abs($1)) }
                guard tailMix.count == PianoTrack.rate, peak > 0, peak < 0.05
                else { throw FlowError("missing or amplified release tail") }
                let clip = try Plan.load(resources, file: other, split: 0, fps: 60, start: full.duration - 2.5, track: -1)
                guard clip.frames == 150 && clip.notes.count == 65 else { throw FlowError("unexpected cut") }
                try ClipWriter.write(clip, resources: resources, output: landscape,
                                     portrait: false, style: 4, showKeyNames: true, check: check, progress: { _ in })
                let previous = try Data(contentsOf: landscape)
                guard (try? ClipWriter.write(clip, resources: resources, output: landscape,
                                             portrait: false, style: 4, check: check, progress: { _ in })) == nil
                else { throw FlowError("overwrite accepted") }
                guard try Data(contentsOf: landscape) == previous else { throw FlowError("existing clip changed") }
                print("150 frames, landscape, 60 fps; existing clip preserved")
                let start = Date()
                let plan = try Plan.load(resources, file: file, split: 0, fps: 30, start: 0, track: -1)
                try ClipWriter.write(plan, resources: resources, output: output,
                                     portrait: true, style: 0, showKeyNames: true, check: check, progress: { _ in })
                print("\(plan.frames) frames in \(Date().timeIntervalSince(start)) s")
                print(output.path)
            }
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
