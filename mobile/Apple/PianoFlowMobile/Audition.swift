import AVFoundation
import SwiftUI

// Keep playback state separate from Studio: the 20 Hz clock mustn't invalidate
// the Metal poster, the whole library or the export UI.
@MainActor final class Audition: ObservableObject {
    @Published private(set) var time: Double?
    @Published private(set) var preparing = false
    private let onError: (String) -> Void
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var consumed = 0
    private var clock: Task<Void, Never>?
    private var task: Task<Void, Never>?
    var active: Bool { preparing || time != nil }

    init(onError: @escaping (String) -> Void) {
        self.onError = onError
    }

    func stop() {
        task?.cancel()
        task = nil
        clock?.cancel()
        clock = nil
        player?.stop()
        player = nil
        engine?.stop()
        engine = nil
        consumed = 0
        preparing = false
        time = nil
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, on node: AVAudioPlayerNode) {
        let count = Int(buffer.frameLength)
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, weak node] _ in
            Task { @MainActor [weak self, weak node] in
                guard let node, self?.player === node else { return }
                self?.consumed += count
            }
        }
    }

    func toggle(_ plan: Plan, playback: PianoTrack.Playback) {
        if active { stop(); return }
        preparing = true
        task = Task { [weak self] in
            do {
                let stream = try PianoTrack.Stream(plan, playback: playback, resources: Bundle.main.bundleURL)
                let first = try await stream.nextBuffer(at: 0)
                try Task.checkCancellation()
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default)
                try session.setActive(true)
                #endif
                let engine = AVAudioEngine()
                let node = AVAudioPlayerNode()
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: first.format)
                try engine.start()
                self?.engine = engine
                self?.player = node
                self?.schedule(first, on: node)
                node.play()
                self?.time = stream.start
                self?.preparing = false
                self?.clock = Task { [weak self] in
                    while !Task.isCancelled, self?.player === node {
                        if !engine.isRunning || !node.isPlaying { self?.stop(); return }
                        if let render = node.lastRenderTime, let t = node.playerTime(forNodeTime: render), t.isSampleTimeValid {
                            self?.time = stream.playbackTime(at: t.sampleTime)
                        }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
                var written = Int(first.frameLength)
                // Keep at most two blocks in flight. Completion is reported
                // after playback, not merely when the engine took the data.
                while self?.player === node {
                    try Task.checkCancellation()
                    let played = self?.consumed ?? 0
                    if played >= stream.sampleCount { self?.stop(); return }
                    if written < stream.sampleCount && written - played <= 4 * PianoTrack.rate {
                        let buffer = try await stream.nextBuffer(at: written)
                        try Task.checkCancellation()
                        self?.schedule(buffer, on: node)
                        written += Int(buffer.frameLength)
                    } else {
                        try await Task.sleep(for: .milliseconds(40))
                    }
                }
            } catch {
                if !Task.isCancelled {
                    self?.stop()
                    self?.onError(error.localizedDescription)
                }
            }
        }
    }
}

#if os(iOS)
struct ListenButton: View {
    @ObservedObject var audition: Audition
    let plan: Plan
    let playback: PianoTrack.Playback

    var showTitle = false

    private var listenLabel: String {
        switch playback {
        case .clip: return "试听所选片段"
        case .score: return "从所选小节试听至曲尾"
        }
    }

    var body: some View {
        Button { audition.toggle(plan, playback: playback) } label: {
            HStack(spacing: 6) {
                symbol
                if showTitle {
                    Text(audition.active ? "停止" : "试听").font(.subheadline.weight(.medium))
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(audition.active ? "停止试听" : listenLabel)
    }

    private var symbol: some View {
        ZStack {
            Circle().fill(audition.active ? FlowDesign.accent : Color.white.opacity(0.11))
            if audition.preparing {
                ProgressView().tint(.black)
            } else {
                Image(systemName: audition.active ? "stop.fill" : "play.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(audition.active ? Color.black : .white)
                    .offset(x: audition.active ? 0 : 1)
                    .contentTransition(.symbolEffect(.replace))
            }
        }.frame(width: 40, height: 40).frame(width: 44, height: 44).contentShape(Rectangle())
    }
}
#endif
