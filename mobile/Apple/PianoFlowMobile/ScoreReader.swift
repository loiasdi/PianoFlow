import SwiftUI

// Only one measure is actionable. Highlight, clock and cut must always agree.
struct ScoreCursor {
    let number: Int
    let start: Double
    let meter: String
    let bpm: Int

    static func bar(at time: Double, in systems: [MusicSystem]) -> Int {
        let i = systems.lastIndex { ($0.at.first ?? .infinity) <= time } ?? 0
        guard systems.indices.contains(i) else { return 0 }
        return 2 * i + (systems[i].at.lastIndex { $0 <= time } ?? 0)
    }

    init?(plan: Plan, selected: Int?, playing: Int?) {
        let fallback = Self.bar(at: plan.start, in: plan.systems)
        for n in [playing, selected, fallback].compactMap({ $0 }) {
            guard n >= 0, plan.systems.indices.contains(n / 2) else { continue }
            let row = plan.systems[n / 2], col = n % 2
            guard row.at.indices.contains(col), row.meter.indices.contains(col),
                  row.bpm.indices.contains(col) else { continue }
            number = n
            start = row.at[col]
            meter = row.meter[col]
            bpm = row.bpm[col]
            return
        }
        return nil
    }
}

#if os(iOS)

struct ScoreReader: View {
    let plan: Plan
    let title: String
    let audition: Audition
    let isActive: Bool
    let makeClip: (Double) -> Void
    let inspect: () -> Void
    @AppStorage("scorePaper") private var light = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoom = 1.0
    @GestureState private var magnification = 1.0
    @State private var selected: Int?

    @State private var playing: Int?
    private var cursor: ScoreCursor? {
        ScoreCursor(plan: plan, selected: selected, playing: playing)
    }
    private var ink: Color { light ? FlowDesign.ink : FlowDesign.paper }
    private var accent: Color { light ? Color(red: 0.32, green: 0.22, blue: 0.68) : FlowDesign.accent }

    private var readable: Bool { cursor != nil && MusicSystem.available }

    var body: some View {
        // Avoid replacing a UIKit navigation bar during a tab transition.
        VStack(spacing: 0) {
            header
            if readable, let cursor {
                reader(cursor)
            } else {
                ContentUnavailableView("暂时无法排谱", systemImage: "music.note",
                                       description: Text("仍可查看指法或制作无谱视频。"))
            }
        }
        .background(FlowDesign.ink)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            if readable {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy) { zoom = zoom > 1 ? 1 : 1.75 }
                } label: {
                    Image(systemName: zoom > 1 ? "minus.magnifyingglass" : "plus.magnifyingglass")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(zoom > 1 ? "还原" : "放大")
                Button { light.toggle() } label: {
                    Image(systemName: light ? "moon" : "sun.max").frame(width: 44, height: 44)
                }
                .accessibilityLabel(light ? "夜间读谱" : "纸张模式")
            }
            Button(action: inspect) {
                Text("指法").frame(minWidth: 44, minHeight: 44)
            }
        }
        .padding(.leading, 18).padding(.trailing, 12)
    }

    private func reader(_ cursor: ScoreCursor) -> some View {
        GeometryReader { proxy in
            ScrollViewReader { scroll in
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 19) {
                        HStack {
                            Text("上行右手 · 下行左手")
                            Spacer()
                            Text("\(cursor.meter)  ·  ♩ = \(cursor.bpm)").monospacedDigit()
                        }.font(.subheadline).foregroundStyle(ink.opacity(0.72))
                        ForEach(plan.systems.indices, id: \.self) { i in
                            row(plan.systems[i], index: i, current: cursor.number).id(i)
                        }
                        Text("MIDI 自动排谱 · 节奏近似显示，播放保留原始时间。")
                            .font(.caption).foregroundStyle(ink.opacity(0.72))
                    }
                    .padding(18)
                    .frame(width: max(1, proxy.size.width * min(2.5, max(1, zoom * magnification))))
                }
                .background(light ? FlowDesign.paper : FlowDesign.surface)
                .simultaneousGesture(MagnifyGesture()
                    .updating($magnification) { value, scale, _ in scale = value.magnification }
                    .onEnded { value in zoom = min(2.5, max(1, zoom * value.magnification)) })
                .onAppear {
                    if cursor.number >= 2 || zoom > 1 { reveal(cursor.number, in: scroll) }
                }
                .onChange(of: plan.start) { _, start in
                    selected = nil
                    reveal(ScoreCursor.bar(at: start, in: plan.systems), in: scroll)
                }
                .onChange(of: zoom) { _, _ in reveal(cursor.number, in: scroll) }
                .onChange(of: isActive) { _, active in
                    if !active { playing = nil }
                }
                // Redraw the score only on a measure change, not on each
                // 50 ms tick. ListenButton observes its own playback state.
                .onReceive(audition.$time) { time in
                    guard isActive else { return }
                    let next = time.map { ScoreCursor.bar(at: $0, in: plan.systems) }
                    if next != playing { playing = next }
                }
                .onChange(of: playing) { old, next in
                    // On stop the action snaps back to the selected measure.
                    // Bring that measure back on screen as well.
                    let target = next ?? cursor.number
                    guard isActive, old.map({ $0 / 2 }) != target / 2 || zoom > 1 else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                        reveal(target, in: scroll)
                    }
                }
                .sensoryFeedback(.selection, trigger: selected)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 12) {
                ListenButton(audition: audition, plan: plan, playback: .score(from: cursor.start))
                VStack(alignment: .leading, spacing: 3) {
                    Text("第 \(cursor.number + 1) 小节").font(.subheadline.weight(.medium))
                    Text(ClipRange.clock(cursor.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { audition.stop(); makeClip(cursor.start) } label: {
                    Label("从这里制作", systemImage: "scissors")
                }.buttonStyle(FlowAction())
                    .accessibilityHint("从第 \(cursor.number + 1) 小节开始制作视频")
            }
            .padding(.horizontal, 16).padding(.vertical, 10).background(FlowDesign.ink)
        }
    }

    private func reveal(_ bar: Int, in scroll: ScrollViewProxy) {
        scroll.scrollTo(bar / 2, anchor: zoom > 1 && bar % 2 == 1 ? .trailing : .leading)
    }

    private func row(_ system: MusicSystem, index: Int, current: Int) -> some View {
        let number = index * 2
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                ForEach(system.at.indices, id: \.self) { column in
                    let n = number + column
                    HStack(spacing: 5) {
                        Text("\(n + 1)").font(.caption.monospacedDigit().bold())
                        if n == playing { Image(systemName: "waveform").font(.caption) }
                        else if n == current { Image(systemName: "checkmark").font(.caption2.bold()) }
                    }
                    .foregroundStyle(n == current ? accent : ink.opacity(0.65))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Canvas { context, size in
                context.withCGContext { cg in
                    cg.setFillColor(gray: light ? 0.08 : 0.94, alpha: 1)
                    system.draw(in: cg, rect: CGRect(origin: .zero, size: size))
                }
            }
            .aspectRatio(system.width / system.height, contentMode: .fit)
        }
        .overlay {
            HStack(spacing: 0) {
                ForEach(system.at.indices, id: \.self) { column in
                    let n = number + column
                    Button {
                        audition.stop()
                        selected = n
                    } label: {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(accent.opacity(n == current ? 0.12 : 0))
                            .overlay(alignment: .bottom) {
                                if n == current { Capsule().fill(accent).frame(height: 2) }
                            }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("第 \(n + 1) 小节，\(ClipRange.clock(system.at[column]))")
                    .accessibilityAddTraits(n == current ? [.isSelected] : [])
                }
            }
        }
    }
}
#endif
