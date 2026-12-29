import SwiftUI

// Both gestures and the precision sheet use the non-quantized song clock.
struct ClipRange {
    let duration: Double
    let start: Double
    let length: Double

    init(_ settings: Settings, duration: Double) {
        self.duration = duration
        start = min(max(0, settings.start), max(0, duration - 0.5))
        length = min(max(0.5, settings.length), duration - start)
    }

    static func clock(_ seconds: Double) -> String {
        let ticks = Int((seconds * 10).rounded())
        return String(format: "%02d:%02d.%d", ticks / 600, ticks / 10 % 60, ticks % 10)
    }

    var label: String { "\(Self.clock(start)) – \(Self.clock(start + length))" }
    var isFull: Bool { start == 0 && length == duration }
    var lastStart: Double { max(0, duration - length) }

    // Draw and hit-test the same selection even when a half-second clip
    // occupies less than one pixel. Preserve both endpoints at the song edges.
    func bounds(width: Double) -> ClosedRange<Double> {
        guard width > 0, duration > 0, lastStart > 0 else { return 0...max(0, width) }
        let span = min(width, max(28, width * length / duration))
        let x = (width - span) * (start / lastStart)
        return x...(x + span)
    }

    func moved(from x: Double, to y: Double, width: Double) -> Double {
        guard width > 0, lastStart > 0 else { return 0 }
        let box = bounds(width: width)
        let travel = width - (box.upperBound - box.lowerBound)
        let target: Double
        if box.contains(x) {
            guard travel > 0 else { return start }
            let delta = (y - x) * lastStart / travel
            if start + delta <= 0 { return 0 }
            if start + delta >= lastStart { return lastStart }
            // Keep a score-aligned (sub-tenth) start when nudging the clip.
            target = start + (delta * 10).rounded() / 10
        } else {
            target = (y / width * duration - length / 2)
            if target >= lastStart - 0.05 { return lastStart }
            return max(0, (target * 10).rounded() / 10)
        }
        return min(lastStart, max(0, target))
    }
}

extension Settings {
    func selectingFullSong(duration: Double) -> Settings {
        var draft = self
        draft.start = 0
        draft.length = duration
        return draft
    }

    func startingAtMeasure(_ time: Double, duration: Double) -> Settings {
        var draft = self
        let clip = ClipRange(self, duration: duration)
        draft.start = min(max(0, time), max(0, duration - 0.5))
        // A selection extending through the end stays anchored to the end.
        let remaining = duration - draft.start
        draft.length = clip.length >= duration - clip.start ? remaining : min(clip.length, remaining)
        return draft
    }

    // Resolve the drag role from the original hit, not the moving handles.
    func drag(from x: Double, to y: Double, width: Double, duration: Double) -> Settings {
        guard width > 0, duration > 0.5, x != y else { return self }
        let clip = ClipRange(self, duration: duration)
        let box = clip.bounds(width: width)
        let left = box.lowerBound, right = box.upperBound
        let hit = min(18, (right - left) * 0.25)
        // Panning follows the whole song; resizing must stay controllable
        // even if a few screen points would otherwise span the full clip.
        let resizeScale = (right - left) <= 28.001 ? min(duration / width, 0.1) : duration / width
        let delta = ((y - x) * resizeScale * 10).rounded() / 10
        let end = clip.start + clip.length
        var draft = self
        if x >= left - 16 && x < left + hit {
            guard delta != 0, delta < 0 || clip.length > 0.5 else { return self }
            draft.start = max(0, min(end - 0.5, clip.start + delta))
            guard draft.start != clip.start else { return self }
            draft.length = min(duration - draft.start, max(0.5, end - draft.start))
        } else if x > right - hit && x <= right + 16 {
            draft.length = min(duration - clip.start, max(0.5, clip.length + delta))
        } else {
            draft.start = clip.moved(from: x, to: y, width: width)
        }
        return draft
    }
}

#if os(iOS)
private struct PianoRoll: View, Equatable {
    let plan: Plan

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.plan === rhs.plan }

    var body: some View {
        Canvas { context, size in
            let low = plan.notes.map(\.pitch).min() ?? 21
            let high = plan.notes.map(\.pitch).max() ?? 108
            let scale = size.width / plan.duration
            let step = (size.height - 14) / Double(max(1, high - low))
            var left = Path(), right = Path()
            for n in plan.notes {
                let rect = CGRect(x: n.at * scale, y: 5 + Double(high - n.pitch) * step,
                                  width: max(2, (n.sound - n.at) * scale), height: 3)
                if n.hand == 0 { left.addRect(rect) } else { right.addRect(rect) }
            }
            context.fill(left, with: .color(.orange))
            context.fill(right, with: .color(Color(red: 0.75, green: 0.63, blue: 1)))
        }
    }
}

struct ClipTimeline: View {
    let plan: Plan
    let settings: Settings
    @ObservedObject var audition: Audition
    let hasVideo: Bool
    let edit: () -> Void
    let apply: (Settings) -> Void
    @GestureState private var dragging: Settings?

    var body: some View {
        let clip = ClipRange(dragging ?? settings, duration: plan.duration)
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if !hasVideo {
                    ListenButton(audition: audition, plan: plan, playback: .clip, showTitle: true)
                }
                Spacer(minLength: 0)
                if !clip.isFull && dragging == nil {
                    Button("恢复整曲") { apply(settings.selectingFullSong(duration: plan.duration)) }
                        .font(.subheadline).frame(minHeight: 44)
                }
                Button(action: edit) {
                    Label("选段", systemImage: "scissors").font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(FlowDesign.accent.opacity(0.12), in: Capsule())
                }
                .accessibilityHint("调整开始时间和时长")
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Button(action: edit) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        timeReadout(clip)
                        Spacer(minLength: 6)
                        clipLength(clip)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        timeReadout(clip)
                        clipLength(clip)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .monospacedDigit().font(.subheadline)
                .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            GeometryReader { geo in
                let width = max(1, geo.size.width - 16)
                let box = clip.bounds(width: width)
                let x = box.lowerBound, span = box.upperBound - x
                // Widen the grab area, not the highlighted time interval.
                let selectedWidth = min(width, max(1, width * clip.length / clip.duration))
                let selectedX = min(width - selectedWidth, width * clip.start / clip.duration)
                ZStack(alignment: .leading) {
                    PianoRoll(plan: plan).equatable()
                        .frame(width: width).offset(x: 8)
                    HStack(spacing: 0) {
                        Color.black.opacity(0.62).frame(width: selectedX + 8)
                        Color.clear.frame(width: selectedWidth)
                        Color.black.opacity(0.62)
                    }
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(FlowDesign.accent, lineWidth: 2)
                        .frame(width: span + 16).offset(x: x)
                    handle.offset(x: x)
                    handle.offset(x: x + span + 4)
                    if let time = audition.time {
                        Capsule().fill(.white).frame(width: 2)
                            .offset(x: 8 + min(1, time / clip.duration) * width)
                    }
                }
                .background(.white.opacity(0.065))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                // A short resize can also satisfy the system tap tolerance.
                // Recognize just one action while allowing vertical scrolling.
                .simultaneousGesture(DragGesture(minimumDistance: 6)
                    .exclusively(before: SpatialTapGesture())
                    .updating($dragging) { event, draft, _ in
                        guard case .first(let value) = event,
                              abs(value.translation.width) >= abs(value.translation.height)
                        else { draft = nil; return }
                        draft = settings.drag(from: value.startLocation.x - 8, to: value.location.x - 8,
                                              width: width, duration: plan.duration)
                    }
                    .onChanged { event in
                        if case .first(let value) = event, audition.active,
                           abs(value.translation.width) >= abs(value.translation.height) {
                            audition.stop()
                        }
                    }
                    .onEnded { event in
                        switch event {
                        case .first(let value):
                            guard abs(value.translation.width) >= abs(value.translation.height) else { return }
                            apply(settings.drag(from: value.startLocation.x - 8, to: value.location.x - 8,
                                                width: width, duration: plan.duration))
                        case .second(let tap):
                            let p = tap.location.x - 8
                            if p >= x - 8 && p <= box.upperBound + 8 { edit() }
                            else {
                                var next = settings
                                next.start = clip.moved(from: p, to: p, width: width)
                                apply(next)
                            }
                        }
                    })
            }
            .frame(height: 60)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("选中片段")
            .accessibilityValue(clip.label)
            .accessibilityAdjustableAction { direction in
                var next = settings
                next.start = min(clip.lastStart, max(0, clip.start + (direction == .increment ? 1 : -1)))
                apply(next)
            }
            HStack {
                Text("00:00")
                Spacer()
                Text(dragging != nil ? "松开以更新" : clip.isFull ? "拖动两端裁剪" : "拖动中间平移 · 两端裁剪")
                Spacer()
                Text(ClipRange.clock(clip.duration))
            }.font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func timeReadout(_ clip: ClipRange) -> some View {
        Text(audition.time.map { ClipRange.clock($0) + " / " + ClipRange.clock(clip.start + clip.length) } ?? clip.label)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func clipLength(_ clip: ClipRange) -> some View {
        Text(clip.isFull ? "整曲" : "时长 " + ClipRange.clock(clip.length))
            .foregroundStyle(FlowDesign.accent).fixedSize(horizontal: true, vertical: false)
    }

    private var handle: some View {
        RoundedRectangle(cornerRadius: 6).fill(FlowDesign.accent).frame(width: 12)
            .overlay { Capsule().fill(FlowDesign.ink).frame(width: 2, height: 17) }
    }
}

enum EditorPanel: String, Identifiable {
    case songs = "换曲", trim = "精调片段"
    case format = "画面设置", style = "视觉风格"
    case hands = "演奏设置", notes = "逐音指法", about = "关于 PianoFlow"
    var id: String { rawValue }
}

struct EditorSheet: View {
    let panel: EditorPanel
    let plan: Plan
    @State var draft: Settings
    let apply: (Settings) -> Void
    @Environment(\.dismiss) private var dismiss

    private var clip: ClipRange { ClipRange(draft, duration: plan.duration) }
    var body: some View {
        NavigationStack {
            Form {
                switch panel {
                case .trim: trim
                case .format: format
                case .style: styles
                case .hands: hands
                default: EmptyView()
                }
            }
            .navigationTitle(panel.rawValue).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        draft.start = clip.start
                        draft.length = clip.length
                        dismiss()
                        apply(draft)
                    }
                }
            }
        }
        .presentationDetents(panel == .style ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var trim: some View {
        Section {
            timeControl("开始时间", value: $draft.start, maximum: plan.duration - 0.5, minimum: 0)
            timeControl("片段时长", value: Binding(get: { clip.length }, set: { draft.length = $0 }),
                        maximum: plan.duration - clip.start, minimum: 0.5)
            Button("恢复整曲") { draft = draft.selectingFullSong(duration: plan.duration) }
                .disabled(clip.isFull)
        } header: {
            Text(clip.label).font(.headline).monospacedDigit()
        } footer: {
            Text("默认整曲，到曲末自动结束。点 − 或 + 可微调 0.1 秒。")
        }
    }

    private func timeControl(_ title: String, value: Binding<Double>, maximum: Double,
                             minimum: Double) -> some View {
        let limit = max(minimum, maximum)
        let time = Binding<Double>(get: { value.wrappedValue }, set: { proposed in
            // A MIDI file rarely ends exactly on a tenth. Keep its true endpoint.
            if proposed >= limit { value.wrappedValue = limit }
            else { value.wrappedValue = min(limit, max(minimum, (proposed * 10).rounded() / 10)) }
        })
        return VStack {
            Stepper {
                ViewThatFits(in: .horizontal) {
                    LabeledContent(title, value: ClipRange.clock(time.wrappedValue)).fixedSize()
                    VStack(alignment: .leading) {
                        Text(title)
                        Text(ClipRange.clock(time.wrappedValue)).foregroundStyle(.secondary)
                    }
                }.monospacedDigit()
            } onIncrement: { value.wrappedValue = min(limit, time.wrappedValue + 0.1) }
              onDecrement: { value.wrappedValue = max(minimum, time.wrappedValue - 0.1) }
            .disabled(limit <= minimum)
            if limit > minimum {
                Slider(value: time, in: minimum...limit) { Text(title) }
            }
        }
    }

    @ViewBuilder private var format: some View {
        Section("画幅") {
            Picker("画幅", selection: $draft.portrait) {
                Text("横屏 16:9").tag(false)
                Text("竖屏 9:16").tag(true)
            }.pickerStyle(.segmented)
        }
        Section("帧率") {
            Picker("帧率", selection: $draft.fps) {
                Text("30 fps").tag(30)
                Text("60 fps").tag(60)
            }.pickerStyle(.segmented)
        }
        let available = !plan.systems.isEmpty && MusicSystem.available
        Section {
            Toggle("显示五线谱", isOn: Binding(get: { available && draft.showScore },
                                               set: { draft.showScore = $0 })).disabled(!available)
            Toggle("显示琴键音名", isOn: $draft.showKeyNames)
        } footer: {
            Text(available ? "仅影响预览和导出，不改变乐谱页。琴键音名以 C4 标记中央 C。" : "这首曲目暂时无法排谱，仍可显示琴键音名。")
        }
    }

    private var styles: some View {
        Section {
            ForEach(FlowDesign.themes.indices, id: \.self) { i in
                Button { draft.style = i } label: {
                    HStack(spacing: 14) {
                        RollMark(theme: i).frame(width: 64, height: 40)
                        Text(FlowDesign.themes[i].name).foregroundStyle(.primary)
                        Spacer()
                        if i == draft.style { Image(systemName: "checkmark").bold() }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityAddTraits(i == draft.style ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var hands: some View {
        if plan.tracks.count > 1 {
            Section {
                Picker("音轨", selection: $draft.track) {
                    Text("全部音轨").tag(-1)
                    ForEach(plan.tracks) { t in Text("\(t.name) · \(t.index)").tag(t.index) }
                }
            } footer: { Text("切换音轨后，从曲首重新选取片段。") }
        }
        Section {
            Picker("左右手分配", selection: $draft.split) {
                Text("自动").tag(0)
                Text("按乐句重新分配").tag(-1)
                ForEach(48...72, id: \.self) { Text("按音高 · MIDI \($0)").tag($0) }
            }
        } footer: { Text("当前：\(plan.mode)") }
    }
}
#endif
