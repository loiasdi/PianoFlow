import SwiftUI
import AVKit
import UniformTypeIdentifiers
import CoreImage

#if os(iOS)
import PhotosUI
@main struct PianoFlowApp: App {
    var body: some Scene {
        WindowGroup {
            StudioView()
                .preferredColorScheme(.dark)
                .tint(FlowDesign.accent)
        }
    }
}
#endif

struct Settings: Equatable {
    var split = 0, track = -1, fps = 30, style = 0
    var portrait = false, showScore = true, showKeyNames = false
    // Before the first plan the duration is unknown. The engine clips this
    // upper bound to the true song end and Studio saves the resolved range.
    static let fullLength = 1800.01
    var start = 0.0, length = Settings.fullLength
}

private func poster(_ plan: Plan, _ settings: Settings, _ resources: URL,
                    check: () throws -> Void) throws -> CGImage {
    try check()
    let renderer = try FrameRenderer(resources: resources, portrait: settings.portrait,
                                     systems: settings.showScore ? plan.systems : [],
                                     showKeyNames: settings.showKeyNames)
    var pixel: CVPixelBuffer?
    let attrs = [kCVPixelBufferMetalCompatibilityKey as String: true,
                 kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
    guard CVPixelBufferCreate(nil, renderer.width, renderer.height, kCVPixelFormatType_32BGRA,
                              attrs, &pixel) == kCVReturnSuccess, let pixel
    else { throw FlowError("预览画面初始化失败。") }
    try renderer.submit(frame: plan.posterFrame, style: settings.style, pixel: pixel, check: check).finish()
    try check()
    let image = CIImage(cvPixelBuffer: pixel)
    guard let result = CIContext().createCGImage(image, from: image.extent)
    else { throw FlowError("无法显示预览。") }
    return result
}

@MainActor final class Studio: ObservableObject {
    #if os(iOS)
    // iPad windows can queue overlapping exports on the shared worker.
    private static var exportingWindows = 0
    private static var previousIdleSetting = false
    #endif
    // Only views displaying playback time observe the 20 Hz audition clock.
    lazy var audition = Audition { [weak self] error in self?.message = error }
    private var editorVisible = true
    @Published var settings = Settings()
    @Published var source = Source.demo("星汐")
    @Published var plan: Plan?
    @Published var still: CGImage?
    @Published var player: AVPlayer?
    @Published var result: URL?
    @Published private(set) var lastExport: URL?
    private enum Job: Equatable { case running(UUID), cancelling }
    @Published private var job: Job?
    var busy: Bool { job != nil }
    var cancelling: Bool { job == .cancelling }
    @Published private(set) var readingFile = false
    @Published private(set) var movieProgress: Double?
    @Published var exporting = false
    @Published var progress = 0.0
    @Published var message: String?
    private var saved = Settings()
    private var task: Task<Void, Never>?
    private var phase: ScenePhase = .inactive
    private var playWhenActive = false
    // Only an interrupted initial preview should restart on foregrounding.
    // A manual stop or a real load error waits for an explicit retry.
    private var initialPreviewPending = true
    private let preferences: UserDefaults
    private static let keyNamesPreference = "showKeyNames"

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        settings.showKeyNames = preferences.bool(forKey: Self.keyNamesPreference)
        saved = settings
    }

    // Keep reading position across appearance-only edits. A different
    // source or a different track can have a different number of measures.
    struct ScoreIdentity: Hashable {
        let source: URL
        let track: Int
    }
    var scoreIdentity: ScoreIdentity { ScoreIdentity(source: source.url, track: saved.track) }

    var needsUpdate: Bool { saved != settings || plan == nil }
    func apply(_ edit: Settings) {
        guard !busy, phase != .background, edit != settings else { return }
        settings = edit
        if settings.track != saved.track { settings.start = 0; settings.length = Settings.fullLength }
        load()
    }

    func load(demo: String? = nil, file: URL? = nil,
              movie: (() async throws -> Movie)? = nil) {
        guard !busy, phase != .background else { return }
        let id = UUID()
        job = .running(id)
        initialPreviewPending = plan == nil && demo == nil && file == nil && movie == nil
        readingFile = file != nil
        movieProgress = movie == nil ? nil : -1
        if movie != nil { Self.keepAwake(true) }
        pausePlayback()
        let previous = source
        let next = demo != nil || file != nil || movie != nil
        var options = settings
        if next { options.start = 0; options.length = Settings.fullLength; options.track = -1 }
        let config = options
        let resources = Bundle.main.bundleURL
        task = Task {
            var pendingImport: URL?
            defer {
                if let pendingImport { try? FileManager.default.removeItem(at: pendingImport) }
                if movie != nil { Self.keepAwake(false) }
                movieProgress = nil
                readingFile = false
                task = nil
                job = nil
                // A foreground transition can arrive before PFPlan returns.
                // Retry a cancelled first load, never a genuine parse failure.
                if initialPreviewPending && Task.isCancelled && phase == .active { load() }
            }
            do {
                try Task.checkCancellation()
                let input: Source
                if let movie {
                    let video = try await movie()
                    try Task.checkCancellation()
                    input = try await video.transcribe(resources: resources) { [weak self] fraction in
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.job == .running(id), let old = self.movieProgress else { return }
                            self.movieProgress = max(old, fraction)
                        }
                    }
                    pendingImport = input.url
                    try Task.checkCancellation()
                    movieProgress = 1
                } else if let demo {
                    input = .demo(demo)
                } else if let file {
                    input = try await Source.copyFile(file)
                    pendingImport = input.url
                    // Re-selecting the same file through Files produces a new
                    // URL. Keep the edited plan and video, not the spare copy.
                    if plan != nil, await input.matchesImport(previous) { return }
                    readingFile = false
                } else {
                    input = previous
                }
                try Task.checkCancellation()
                let (summary, image) = try await PythonWorker.shared.run { check in
                    let summary = try Plan.load(resources, file: input.url, split: config.split,
                                                fps: config.fps, start: config.start, track: config.track, length: config.length)
                    return (summary, try poster(summary, config, resources, check: check))
                }
                try Task.checkCancellation()
                initialPreviewPending = false
                pendingImport = nil
                if next && previous.imported { try? FileManager.default.removeItem(at: previous.url) }
                // A trim gesture must not silently destroy the last export.
                if let result {
                    lastExport = result
                    self.result = nil
                    player = nil
                    playWhenActive = false
                }
                var loaded = config
                loaded.length = min(config.length, summary.duration - config.start)
                if saved.showKeyNames != loaded.showKeyNames {
                    preferences.set(loaded.showKeyNames, forKey: Self.keyNamesPreference)
                }
                source = input; plan = summary; still = image; saved = loaded; settings = loaded
            } catch {
                if plan != nil { settings = saved }
                guard !Task.isCancelled else { return }
                initialPreviewPending = false
                guard !(error is CancellationError) else { return }
                message = error.localizedDescription
            }
        }
    }

    func clearClip() {
        playWhenActive = false
        player?.pause()
        player = nil
        if let result { try? FileManager.default.removeItem(at: result) }
        result = nil
        if let lastExport { try? FileManager.default.removeItem(at: lastExport) }
        lastExport = nil
    }

    func pageChanged(editor: Bool) {
        editorVisible = editor
        audition.stop()
        if !editor {
            playWhenActive = false
            player?.pause()
        }
    }

    func pausePlayback() {
        playWhenActive = false
        audition.stop()
        player?.pause()
    }

    private func cancelJob() {
        pausePlayback()
        guard let task, !cancelling else { return }
        job = .cancelling
        task.cancel()
    }

    func stop() {
        initialPreviewPending = false
        cancelJob()
    }

    func sceneChanged(_ phase: ScenePhase) {
        self.phase = phase
        if phase == .background {
            cancelJob()
        } else if phase != .active {
            // Control Center or a system dialog should not discard an export.
            audition.stop()
            player?.pause()
        } else if initialPreviewPending && !busy {
            load()
        } else if playWhenActive && !busy {
            playPreview()
        }
    }

    private func playPreview() {
        // A finished export stays available for manual playback even if
        // another tab is visible. Never start audio behind the score/library.
        let autoplay = editorVisible && phase == .active
        playWhenActive = editorVisible && phase == .inactive
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            if autoplay { try session.setActive(true) }
        } catch {
            // The MP4 is still valid and shareable if another app owns audio.
            message = "视频已生成，暂时无法启用预览声音：" + error.localizedDescription
            return
        }
        #endif
        if autoplay { player?.play() }
    }

    private static func keepAwake(_ started: Bool) {
        #if os(iOS)
        if started && exportingWindows == 0 { previousIdleSetting = UIApplication.shared.isIdleTimerDisabled }
        exportingWindows += started ? 1 : -1
        UIApplication.shared.isIdleTimerDisabled = exportingWindows > 0 || previousIdleSetting
        #endif
    }

    func export() {
        guard !busy, !needsUpdate, phase == .active else { return }
        pausePlayback()
        let id = UUID()
        job = .running(id); exporting = true; progress = 0
        Self.keepAwake(true)
        let config = settings, input = source, resources = Bundle.main.bundleURL
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("PianoFlow-\(UUID().uuidString).mp4")
        task = Task {
            defer {
                exporting = false; task = nil; job = nil
                Self.keepAwake(false)
            }
            var wroteClip = false
            do {
                try await PythonWorker.shared.run { check in
                    // Always rebind: another window or a failed preview may have changed the plan.
                    let snapshot = try Plan.load(resources, file: input.url, split: config.split,
                                                 fps: config.fps, start: config.start, track: config.track, length: config.length)
                    try ClipWriter.write(snapshot, resources: resources, output: output,
                                         portrait: config.portrait, style: config.style, showScore: config.showScore,
                                         showKeyNames: config.showKeyNames, check: check) { fraction in
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.job == .running(id) else { return }
                            self.progress = max(self.progress, fraction)
                        }
                    }
                }
                wroteClip = true
                try Task.checkCancellation()
                let asset = AVURLAsset(url: output)
                let video = try await asset.loadTracks(withMediaType: .video)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                guard !video.isEmpty && !audio.isEmpty else { throw FlowError("成片缺少画面或声音。") }
                try Task.checkCancellation()
                clearClip()
                result = output
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                playPreview()
            } catch {
                if wroteClip { try? FileManager.default.removeItem(at: output) }
                if !Task.isCancelled && !(error is CancellationError) { message = error.localizedDescription }
            }
        }
    }
}

#if os(iOS)
private struct StudioView: View {
    @StateObject private var studio = Studio()
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var audition: Audition { studio.audition }
    @State private var expanded = false
    @State private var importMenu = false
    @State private var importing = false
    @State private var movieFiles = false
    @State private var choosingMovie = false
    @State private var selection: PhotosPickerItem?
    @State private var panel: EditorPanel?
    @State private var pendingSong: SongChoice?
    @State private var pendingEdit: Settings?
    @State private var replacement: Replacement?
    @State private var checkingSong = false
    private enum Replacement {
        case song(SongChoice)
        case movie(URL)
        case photo(PhotosPickerItem)
    }
    private enum Tab { case library, editor, score }
    @State private var tab: Tab = .editor

    var body: some View {
        TabView(selection: $tab) {
            LibraryView(studio: studio, importFile: showImport, open: { choice in
                if let choice { request(.song(choice)) } else { tab = .editor }
            }, read: { tab = .score }, about: { present(.about) })
                .safeAreaInset(edge: .bottom, spacing: 0) { backgroundTaskBar }
                .tabItem { Label("曲库", systemImage: "music.note.list") }.tag(Tab.library)
            editor.tabItem { Label("制作", systemImage: "film") }.tag(Tab.editor)
            // Keep the tab root stable while the plan loads or changes.
            ZStack { score }
                .safeAreaInset(edge: .bottom, spacing: 0) { backgroundTaskBar }
                .tabItem { Label("乐谱", systemImage: "music.quarternote.3") }.tag(Tab.score)
        }
        .disabled(checkingSong)
        .overlay {
            if checkingSong {
                ProgressView().padding().background(.regularMaterial, in: Circle())
            }
        }
        .onChange(of: tab) { _, page in
            studio.pageChanged(editor: page == .editor)
            if page != .editor { expanded = false }
        }
        .onAppear { studio.sceneChanged(phase) }
        .onChange(of: phase) { _, phase in studio.sceneChanged(phase) }
        .sensoryFeedback(.success, trigger: studio.result) { _, new in new != nil }
        .onDisappear {
            // A full-screen document/photo picker may hide the root view
            // without backgrounding the scene. Do not reject its completion.
            if importing || choosingMovie { silence() }
            else { studio.sceneChanged(.background) }
        }
        .confirmationDialog("导入", isPresented: $importMenu, titleVisibility: .visible) {
            Button("MIDI 文件") { movieFiles = false; importing = true }
            Button("视频文件 · MP4 / MOV") { movieFiles = true; importing = true }
            Button("从相册选择视频") { choosingMovie = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("视频在本机识别为钢琴演奏，适合钢琴独奏。成片使用钢琴重奏，不保留原声。")
        }
        .photosPicker(isPresented: $choosingMovie, selection: $selection, matching: .videos,
                      preferredItemEncoding: .current)
        .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil
            request(.photo(item))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: movieFiles ? [.mpeg4Movie, .quickTimeMovie] : [.midi]) { result in
            do {
                let url = try result.get()
                request(movieFiles ? .movie(url) : .song(.saved(url)))
            }
            catch let error as CocoaError where error.code == .userCancelled { }
            catch { studio.message = error.localizedDescription }
        }
        .sheet(item: $panel, onDismiss: finishPanel) { item in
            if item == .songs {
                SongPicker(source: studio.source, hasPlan: studio.plan != nil) { choice in
                    pendingSong = choice
                    panel = nil
                }
            } else if item == .about {
                about
            } else if let plan = studio.plan {
                if item == .notes {
                    NoteInspector(plan: plan)
                } else {
                    EditorSheet(panel: item, plan: plan, draft: studio.settings) { pendingEdit = $0 }
                }
            }
        }
        .alert("要先收藏当前曲目吗？", isPresented: Binding(
            get: { replacement != nil },
            set: { if !$0 { replacement = nil } }
        ), presenting: replacement) { next in
            Button("收藏并继续") { saveThenOpen(next) }
            Button("不收藏，继续换曲", role: .destructive) { open(next) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("「\(studio.source.title)」尚未加入曲库。不收藏就换曲，下次需要重新导入或识别。")
        }
        .alert("PianoFlow", isPresented: Binding(get: { studio.message != nil },
                                               set: { if !$0 { studio.message = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(studio.message ?? "") }
    }

    // The active job belongs to the studio, not just the editor. Keep its
    // status and cancel action reachable when another tab is selected.
    @ViewBuilder private var backgroundTaskBar: some View {
        if studio.busy {
            taskStatus.padding(.horizontal, 16).padding(.vertical, 4).background(.bar)
        }
    }

    private func showImport() {
        guard !studio.busy else { return }
        silence()
        importMenu = true
    }

    private func finishPanel() {
        // Present warnings and start work only after the sheet has closed.
        if let choice = pendingSong {
            pendingSong = nil
            request(.song(choice))
        } else if let draft = pendingEdit {
            pendingEdit = nil
            apply(draft)
        }
    }

    private func request(_ next: Replacement) {
        guard !checkingSong, !studio.busy else { return }
        silence()
        let source = studio.source
        guard source.imported, studio.plan != nil else { open(next); return }
        checkingSong = true
        Task {
            defer { checkingSong = false }
            do {
                let listing = try await SongLibrary.shared.listing(for: source)
                guard studio.source.url == source.url, !studio.busy else { return }
                if case .song(.saved(let url)) = next, listing.current == url {
                    tab = .editor
                } else if listing.current == nil {
                    replacement = next
                } else {
                    open(next)
                }
            } catch { studio.message = error.localizedDescription }
        }
    }

    private func saveThenOpen(_ next: Replacement) {
        let source = studio.source
        checkingSong = true
        Task {
            defer { checkingSong = false }
            do {
                try await SongLibrary.shared.save(source)
                guard studio.source.url == source.url else { return }
                open(next)
            } catch { studio.message = error.localizedDescription }
        }
    }

    private func open(_ next: Replacement) {
        guard !studio.busy, phase != .background else { return }
        expanded = false
        tab = .editor
        switch next {
        case .song(.demo(let name)):
            if studio.source.imported || studio.source.title != name || studio.plan == nil {
                studio.load(demo: name)
            }
        case .song(.saved(let url)):
            studio.load(file: url)
        case .movie(let url):
            studio.load(movie: { try await Movie.fromFile(url) })
        case .photo(let item):
            studio.load(movie: {
                guard let movie = try await item.loadTransferable(type: Movie.self)
                else { throw FlowError("无法读取相册视频，请先下载或改从文件导入。") }
                return movie
            })
        }
    }

    @ViewBuilder private var score: some View {
        if let plan = studio.plan {
            ScoreReader(plan: plan, title: studio.source.title, audition: audition, isActive: tab == .score, makeClip: { start in
                let draft = studio.settings.startingAtMeasure(start, duration: plan.duration)
                tab = .editor
                studio.apply(draft)
            }, inspect: { present(.notes) })
            .id(studio.scoreIdentity)
            .disabled(studio.busy)
        } else if studio.busy {
            ProgressView().accessibilityLabel("正在准备乐谱")
        } else {
            ContentUnavailableView {
                Label("还没有乐谱", systemImage: "music.note")
            } actions: {
                Button("去曲库选曲") { tab = .library }
            }
        }
    }

    private var editor: some View {
        NavigationStack {
            GeometryReader { geo in
                let wide = geo.size.width > geo.size.height && geo.size.width >= 600
                let compact = textSize >= .xxLarge || geo.size.height < 540
                let layout = wide ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 6))
                layout {
                    stage
                    if !expanded {
                        dock
                            .frame(width: wide ? min(400, geo.size.width * 0.49) : nil)
                            .fixedSize(horizontal: false, vertical: !compact)
                            .frame(maxHeight: compact ? (wide ? geo.size.height : geo.size.height * 0.65) : nil)
                            .layoutPriority(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(FlowDesign.ink.ignoresSafeArea())
            .navigationTitle(studio.source.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if expanded {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成", action: zoom).accessibilityHint("返回制作")
                    }
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("换曲") { present(.songs) }
                            .accessibilityHint("选择已收藏的 MIDI 或内置示例")
                            .disabled(studio.busy)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("导入", action: showImport)
                            .accessibilityHint("从文件或相册导入")
                            .disabled(studio.busy)
                    }
                }
            }
        }
        .toolbar(expanded ? .hidden : .visible, for: .tabBar)
    }

    private func silence() { studio.pausePlayback() }

    private func present(_ item: EditorPanel) {
        silence()
        panel = item
    }

    private func apply(_ edit: Settings) {
        guard edit != studio.settings else { return }
        silence()
        studio.apply(edit)
    }

    private var stage: some View {
        let portrait = studio.still.map { $0.height > $0.width } ?? studio.settings.portrait
        let tone = FlowDesign.themes[studio.settings.style]
        return Color.black
            .aspectRatio(portrait ? 9.0 / 16 : 16.0 / 9, contentMode: .fit)
            .overlay {
                if let player = studio.player {
                    VideoPlayer(player: player).disabled(studio.busy).allowsHitTesting(!studio.busy)
                } else if let still = studio.still {
                    Button { zoom() } label: {
                        Image(decorative: still, scale: 1).resizable().scaledToFit()
                    }.buttonStyle(.plain).disabled(studio.busy)
                        .accessibilityLabel(expanded ? "缩小演奏预览" : "放大演奏预览")
                } else if !studio.busy {
                    Image(systemName: "pianokeys").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.1), lineWidth: 1) }
            .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
            .overlay {
                if studio.busy && !studio.exporting {
                    ProgressView().tint(.white).padding().background(.regularMaterial, in: Circle())
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if studio.still != nil && studio.player == nil && !studio.busy {
                    Button(action: zoom) {
                        Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.subheadline.weight(.medium)).foregroundStyle(.white)
                            .frame(width: 34, height: 34).background(.black.opacity(0.48), in: Circle())
                            .frame(width: 44, height: 44)
                    }.buttonStyle(.plain).accessibilityLabel(expanded ? "缩小预览" : "放大预览").padding(8)
                }
            }
            .padding(.horizontal, expanded ? 0 : 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if !expanded {
                    LinearGradient(colors: [tone.high.opacity(0.22), tone.low.opacity(0.10)],
                                   startPoint: .topTrailing, endPoint: .bottomLeading)
                        .mask(LinearGradient(colors: [.clear, .white, .white, .clear],
                                             startPoint: .top, endPoint: .bottom))
                }
            }
    }

    private func zoom() {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.26)) { expanded.toggle() }
    }

    private var dock: some View {
        VStack(spacing: 12) {
            if let plan = studio.plan {
                ViewThatFits(in: .vertical) {
                    controls(plan).fixedSize(horizontal: false, vertical: true)
                    ScrollView { controls(plan) }
                }.disabled(studio.busy).allowsHitTesting(!studio.busy)
            }
            action.frame(minHeight: 50)
        }
        .padding(.horizontal, 18).padding(.bottom, 10)
        .frame(maxWidth: 620)
    }

    private func controls(_ plan: Plan) -> some View {
        VStack(spacing: 12) {
            ClipTimeline(plan: plan, settings: studio.settings, audition: audition, hasVideo: studio.player != nil,
                         edit: { present(.trim) }, apply: apply)
            let s = studio.settings
            let theme = FlowDesign.themes[s.style]
            let grid = Array(repeating: GridItem(.flexible(), spacing: 8), count: textSize >= .xxLarge ? 2 : 4)
            LazyVGrid(columns: grid, spacing: 8) {
                tool(.format, "画面", s.portrait ? "9:16" : "16:9",
                     icon: s.portrait ? "rectangle.portrait" : "rectangle")
                tool(.style, "风格", theme.name, icon: "circle.lefthalf.filled",
                     colors: [theme.low, theme.high])
                tool(.hands, "演奏", s.track == -1 ? "全部音轨" : "音轨 \(s.track)", icon: "pianokeys")
                tool(.notes, "指法", plan.warnings.isEmpty ? "逐音查看" : "查看提示",
                     icon: plan.warnings.isEmpty ? "hand.raised" : "exclamationmark.triangle")
            }
        }
    }

    private func tool(_ item: EditorPanel, _ title: String, _ detail: String,
                      icon: String, colors: [Color] = [.white, .white]) -> some View {
        Button { present(item) } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3.weight(.medium)).frame(height: 24)
                    .foregroundStyle(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(FlowDesign.surface, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.rawValue)
        .accessibilityValue(detail)
    }

    private var taskStatus: some View {
        HStack(spacing: 14) {
            if studio.cancelling {
                ProgressView()
                Text("正在取消…").font(.subheadline)
                Spacer()
            } else if let fraction = studio.movieProgress {
                if fraction < 0 {
                    Text("正在读取视频音轨…").font(.subheadline)
                    Spacer()
                } else {
                    ProgressView(value: fraction) {
                        Text(fraction == 1 ? "正在生成演奏…" : "离线识别钢琴 \(Int(100 * fraction))% · 请保持前台")
                            .font(.caption)
                    }
                }
            } else if studio.exporting {
                ProgressView(value: studio.progress) {
                    HStack {
                        Text("生成 \(Int(100 * studio.progress))% · 请保持前台")
                        Spacer()
                        Text(ClipRange.clock(studio.progress * studio.settings.length))
                            .monospacedDigit()
                    }.font(.caption)
                }
            } else {
                Text(studio.readingFile ? "正在读取 MIDI…" : "正在更新预览…").font(.subheadline)
                Spacer()
            }
            if !studio.cancelling {
                Button("取消") { studio.stop() }.frame(minWidth: 44, minHeight: 44)
            }
        }
    }

    @ViewBuilder private var action: some View {
        if studio.busy {
            taskStatus
        } else if studio.needsUpdate {
            Button { studio.load() } label: { Text("重新加载预览").frame(maxWidth: .infinity) }
                .buttonStyle(FlowAction())
        } else if let url = studio.result {
            ShareLink(item: url) {
                Label("保存或分享视频", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }.buttonStyle(FlowAction())
        } else {
            Button { silence(); studio.export() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "film")
                    Text(studio.settings.start == 0 && studio.settings.length == studio.plan?.duration
                         ? "生成整曲视频" : "生成片段视频")
                    Spacer()
                    Text("\(studio.settings.fps) fps").font(.subheadline.monospacedDigit()).layoutPriority(-1)
                    Image(systemName: "arrow.right").font(.subheadline.bold())
                }
            }.buttonStyle(FlowAction())
        }
    }

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    private var about: some View {
        NavigationStack {
            List {
                Section("离线演奏工作室") {
                    Text("在制作页点「换曲」选择曲目，点「导入」添加 MIDI 或视频。拖动选框两端裁剪，点播放按钮试听。默认整曲，裁剪后点「恢复整曲」可撤销选段。点「画面」设置画幅、帧率、五线谱和琴键音名。")
                    Text("修改片段或换曲后，可在「曲库」分享上次生成的视频。下次生成成功或退出前请另存。")
                    LabeledContent("版本", value: appVersion)
                    if let plan = studio.plan {
                        LabeledContent("Python", value: plan.python)
                        LabeledContent("NumPy", value: plan.numpy)
                    }
                }
                Section("支持与隐私") {
                    Link(destination: URL(string: "https://prompthub.xin/pianoflow/support")!) {
                        Label("使用教程与技术支持", systemImage: "questionmark.circle")
                    }
                    Link(destination: URL(string: "https://prompthub.xin/pianoflow/privacy")!) {
                        Label("隐私政策", systemImage: "hand.raised")
                    }
                    Link(destination: URL(string: "mailto:contact@prompthub.xin")!) {
                        Label("联系支持 · contact@prompthub.xin", systemImage: "envelope")
                    }
                }
                Section("视频识别") {
                    Text("Qiuqiang Kong · 钢琴转录模型（CC BY 4.0，ONNX 转换） · Microsoft ONNX Runtime")
                    Text("支持 30 分钟、4 GB 以内的钢琴视频。识别结果为估算，可在曲库收藏识别后的 MIDI。")
                }
                Section("乐谱字体") {
                    Text("Bravura · Steinberg Media Technologies GmbH · SIL Open Font License 1.1")
                }
                Section("钢琴采样") {
                    Text("Salamander Grand Piano · Alexander Holm\nCC BY 3.0 · via Tonejs/audio · 已裁切、移调并混音")
                }
            }
            .navigationTitle("关于 PianoFlow").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { panel = nil } }
        }
    }
}

private struct NoteInspector: View {
    let plan: Plan
    @Environment(\.dismiss) private var dismiss
    @State private var filter = -1
    private func pitchName(_ pitch: Int) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return names[pitch % 12] + String(pitch / 12 - 1)
    }
    private var notes: [Plan.Note] {
        if filter == -1 { return plan.notes }
        return plan.notes.filter { filter == 2 ? $0.finger == nil : $0.hand == filter }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(plan.warnings, id: \.self) { text in
                    Label(text, systemImage: "info.circle").foregroundStyle(.orange)
                }
                Section("整曲 · 共 \(notes.count) 个音 · 拇指为 1，小指为 5") {
                    if notes.isEmpty {
                        Text(filter == 2 ? "所有音符都已分配手指" : "没有对应的音符").foregroundStyle(.secondary)
                    }
                    ForEach(notes) { n in
                        HStack {
                            Text(String(format: "%.3f s", n.at)).foregroundStyle(.secondary)
                            Spacer()
                            Text(pitchName(n.pitch)).fontWeight(.semibold)
                                .accessibilityLabel("MIDI \(n.pitch)")
                            Spacer()
                            Text(n.hand == 0 ? "左手" : "右手").foregroundStyle(n.hand == 0 ? Color.orange : FlowDesign.accent)
                            Text(n.finger.map { "\($0) 指" } ?? "未分配").foregroundStyle(n.finger == nil ? .cyan : .primary)
                        }.monospacedDigit().font(.subheadline)
                    }
                }
            }
            .scrollContentBackground(.hidden).background(FlowDesign.ink)
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("查看指法", selection: $filter) {
                    Text("全部").tag(-1)
                    Text("左手").tag(0)
                    Text("右手").tag(1)
                    Text("未分配").tag(2)
                }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 10).background(.bar)
            }
            .navigationTitle("逐音指法").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { dismiss() } }
        }
    }
}
#endif
