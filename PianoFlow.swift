import AVKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

let root = Bundle.main.resourceURL!
let engine = root.appendingPathComponent("engine")
let samples = root.appendingPathComponent("示例")
let lavender = Color(red: 0.73, green: 0.65, blue: 1.0)
let mint = Color(red: 0.54, green: 0.89, blue: 0.87)
struct Track: Decodable {
  let index: Int
  let name: String
  let count: Int
}
struct Song: Decodable {
  let tracks: [Track]
  let mode: String
  let duration: Double
  let count: Int
  let bars: Int
  let bpm: Int
  let meter: String
  let warnings: [String]
  var description: String {
    let s = Int(duration.rounded())
    return String(
      format: "%d:%02d  ·  %d 小节  ·  %d 音符  ·  %@  ·  %d BPM", s / 60, s % 60, bars, count, meter,
      bpm)
  }
}

let audioExt = ["wav", "mp3", "flac", "m4a"]
let formats = audioExt + ["mid", "midi"]
let names = ["极光水晶", "黑金交响", "赛博霓虹", "星河幻境", "极简白瓷", "赤焰熔金"]
let accents: [[Color]] = [
  [.orange, lavender], [.yellow, .brown], [.cyan, .pink], [mint, .indigo], [.white, .gray],
  [.yellow, .red],
]
final class Runner: ObservableObject {
  @Published var source: URL?
  @Published var song: Song?
  @Published var track = -1
  @Published var split = 0
  @Published var quality = 1
  @Published var style = 0
  @Published var ratio = 0
  @Published var sensitivity = 1
  @Published var audio = "piano"
  @Published var score = true
  @Published var hands = true
  @Published var fx = true
  @Published var fade = false
  @Published var title = ""
  @Published var artist = ""
  @Published var mark = ""
  @Published var intro = ""
  @Published var outro = ""
  @Published var showTitle = false
  @Published var tab = 0
  @Published var applied = ""
  var isAudio: Bool { audioExt.contains(source?.pathExtension.lowercased() ?? "") }
  var take: URL { folder.appendingPathComponent("take.mid") }
  var fingerprint: String {
    [
      audio, String(style), String(ratio), String(score), String(fx), String(hands), String(fade),
      showTitle ? title : "", showTitle ? artist : "", mark, intro, outro,
    ].joined(separator: "|")
  }
  var ready: Bool { song != nil && !busy }
  private var modified: Date?
  private func stamp(_ u: URL) -> Date? {
    try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
  }
  @Published var progress = 0.0
  @Published var status = ""
  @Published var warning = ""
  @Published var error = ""
  @Published var player: AVPlayer?
  @Published var finished: URL?
  @Published var busy = false
  @Published var inspecting = false
  @Published var preview = false
  private var job: Process?
  private var cancelled = false
  private var queuedFile: URL?
  private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)
  private var tempMovie: URL?
  func clearMovie() {
    player?.pause()
    player = nil
    finished = nil
    if let path = tempMovie { try? FileManager.default.removeItem(at: path) }
    tempMovie = nil
  }
  func close() {
    cancel()
    clearMovie()
    try? FileManager.default.removeItem(at: folder)
  }
  func cancel() {
    queuedFile = nil
    cancelled = true
    if let job = job, job.isRunning { job.terminate() }
  }
  func choose() {
    let p = NSOpenPanel()
    p.title = "导入钢琴音频或 MIDI"
    p.allowedContentTypes = formats.compactMap { UTType(filenameExtension: $0) }
    p.allowsMultipleSelection = false
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
    p.beginSheetModal(for: window) { response in
      if response == .OK, let url = p.url { self.load(url) }
    }
  }
  func load(_ url: URL) {
    guard !busy else {
      if inspecting {
        cancel()
        queuedFile = url
      } else {
        error = "请等当前渲染结束后再换曲。"
      }
      return
    }
    guard url.isFileURL, formats.contains(url.pathExtension.lowercased()) else {
      error = "请选择 WAV、MP3、M4A、FLAC 或 MIDI 文件。"
      return
    }
    try? FileManager.default.removeItem(at: take)
    source = url
    modified = stamp(url)
    audio = isAudio ? "original" : "piano"
    title = url.deletingPathExtension().lastPathComponent
    track = -1
    split = 0
    song = nil
    inspect()
  }
  func retry() {
    guard let url = source, !busy, isAudio else { return }
    try? FileManager.default.removeItem(at: take)
    modified = stamp(URL(fileURLWithPath: url.path))
    inspect()
  }
  func inspect() {
    guard !busy else { return }
    song = nil
    clearMovie()
    start(nil, preview: false)
  }
  func export(midi: Bool = false) {
    guard let source = source else { return }
    let p = NSSavePanel()
    p.allowedContentTypes = midi ? [UTType(filenameExtension: "mid")!] : [.mpeg4Movie]
    p.canCreateDirectories = true
    p.nameFieldStringValue =
      source.deletingPathExtension().lastPathComponent + (midi ? " - 双手.mid" : " - PianoFlow.mp4")
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
    p.beginSheetModal(for: window) { response in
      if response == .OK, let url = p.url { self.start(url, preview: false, midi: midi) }
    }
  }
  func audition() {
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      self.error = error.localizedDescription
      return
    }
    start(folder.appendingPathComponent(UUID().uuidString + ".mp4"), preview: true)
  }
  private func start(_ output: URL?, preview: Bool, midi: Bool = false) {
    guard let source = source, !busy else { return }
    let process = Process()
    let pipe = Pipe()
    let info = output == nil
    process.executableURL = engine.appendingPathComponent("launch.sh")
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      self.error = error.localizedDescription
      return
    }
    let refreshed = URL(fileURLWithPath: source.path)
    guard let now = stamp(refreshed), now == modified else {
      error = "文件已移动或修改，请重新导入。"
      return
    }
    let recognize = isAudio && !FileManager.default.fileExists(atPath: take.path)
    let input = isAudio && !recognize ? take : source
    var args = [input.path, "--track", String(track), "--split", String(split)]
    if recognize {
      args += ["--transcribe", take.path, "--sensitivity", String(sensitivity)]
    } else if isAudio {
      args += ["--original", source.path]
    }
    if let dest = output {
      guard dest.resolvingSymlinksInPath() != source.resolvingSymlinksInPath() else {
        error = "请另存为新文件，不能覆盖原曲。"
        return
      }
      if midi {
        args += ["--midi", dest.path]
      } else {
        args += [
          "-o", dest.path, "--ratio", String(ratio), "--quality", String(quality), "--style",
          String(style), "--audio", audio, "--mark=" + mark, "--intro=" + intro, "--outro=" + outro,
        ]
        if showTitle { args += ["--title=" + title, "--artist=" + artist] }
        if !score { args.append("--no-score") }
        if !hands { args.append("--no-hands") }
        if !fx { args.append("--no-fx") }
        if fade { args.append("--fade") }
        if preview { args.append("--preview") }
      }
    } else {
      args.append("--inspect")
    }
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = pipe
    process.currentDirectoryURL = engine
    var env = ProcessInfo.processInfo.environment.filter {
      ["HOME", "USER", "TMPDIR", "LOGNAME", "LANG"].contains($0.key)
    }
    env["PYTHONUTF8"] = "1"
    process.environment = env
    do { try process.run() } catch {
      self.error = error.localizedDescription
      return
    }
    if output != nil && !midi { clearMovie() } else { player?.pause() }
    job = process
    busy = true
    cancelled = false
    inspecting = info
    self.preview = preview
    progress = 0
    error = ""
    warning = ""
    status = recognize ? "准备本地识别…" : (info ? "读取 MIDI…" : (midi ? "导出双手 MIDI…" : "启动渲染器…"))
    DispatchQueue.global(qos: .userInitiated).async {
      var buffer = Data()
      var lastError = ""
      var result: Song?
      var warnings = [String]()
      func line(_ str: String) {
        if info, let object = try? JSONDecoder().decode(Song.self, from: Data(str.utf8)) {
          result = object
          return
        }
        let fields = str.split(separator: "|", maxSplits: 1)
        if fields.count == 2, let value = Double(fields[0]) {
          let message = String(fields[1])
          DispatchQueue.main.async {
            self.progress = value
            self.status = message
          }
        } else if str.hasPrefix("warn|") {
          warnings.append(String(str.dropFirst(5)))
        } else if !str.isEmpty {
          lastError = str.hasPrefix("error|") ? String(str.dropFirst(6)) : str
        }
      }
      while true {
        let data = pipe.fileHandleForReading.availableData
        if data.isEmpty { break }
        buffer.append(data)
        while let ix = buffer.firstIndex(of: 10) {
          line(String(decoding: buffer[..<ix], as: UTF8.self))
          buffer.removeSubrange(...ix)
        }
      }
      if !buffer.isEmpty { line(String(decoding: buffer, as: UTF8.self)) }
      process.waitUntilExit()
      let message = lastError
      let parsed = result
      let notes = warnings.joined(separator: " · ")
      DispatchQueue.main.async {
        self.busy = false
        self.inspecting = false
        self.job = nil
        if let url = self.queuedFile {
          self.queuedFile = nil
          self.load(url)
          return
        }
        self.status = ""
        if self.cancelled && (info || process.terminationStatus != 0) {
          self.status = "已取消"
          return
        }
        if process.terminationStatus != 0 || (info && parsed == nil) {
          if info { self.song = nil }
          self.error = message.isEmpty ? "未能完成，请检查输入文件。" : message
          return
        }
        if let parsed = parsed {
          self.song = parsed
          self.status = self.isAudio ? "已完成本地转录 · 拍号按 4/4 估算" : "已载入 MIDI"
          self.warning = parsed.warnings.joined(separator: " · ")
        }
        if let url = output {
          self.warning = notes
          self.finished = url
          if midi {
            self.status = "已导出双手 MIDI"
            return
          }
          self.applied = self.fingerprint
          if preview { self.tempMovie = url }
          let player = AVPlayer(url: url)
          self.player = player
          self.status = preview ? "预览已生成" : "已导出整曲"
          player.play()
        }
      }
    }
  }
}
struct Playback: NSViewRepresentable {
  let player: AVPlayer
  func makeNSView(context: Context) -> AVPlayerView {
    let v = AVPlayerView()
    v.controlsStyle = .inline
    v.videoGravity = .resizeAspect
    v.player = player
    return v
  }
  func updateNSView(_ v: AVPlayerView, context: Context) {
    if v.player !== player { v.player = player }
  }
  static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player = nil }
}
let inset = Color.white.opacity(0.052)
struct Options: View {
  @ObservedObject var r: Runner
  func heading(_ s: String) -> some View {
    Text(s).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Picker("面板", selection: $r.tab) {
        Text("画面").tag(0)
        Text("演奏").tag(1)
        Text("署名").tag(2)
      }.labelsHidden().pickerStyle(.segmented)
      if r.tab == 0 { styles }
      if r.tab == 1 { playing }
      if r.tab == 2 { credits }
      Spacer(minLength: 0)
    }.disabled(r.busy).padding(16).frame(width: 272, height: 446).background(
      inset, in: RoundedRectangle(cornerRadius: 15))
  }
  var styles: some View {
    VStack(alignment: .leading, spacing: 14) {
      heading("光影风格")
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
        ForEach(names.indices, id: \.self) { i in
          Button {
            r.style = i
          } label: {
            HStack(spacing: 8) {
              Circle().fill(
                LinearGradient(
                  colors: accents[i], startPoint: .topLeading, endPoint: .bottomTrailing)
              ).frame(width: 16, height: 16)
              Text(names[i]).font(.system(size: 12, weight: .medium))
              Spacer(minLength: 0)
            }.padding(.horizontal, 11).frame(height: 34).background(
              r.style == i ? lavender.opacity(0.15) : inset, in: RoundedRectangle(cornerRadius: 8)
            ).overlay(
              RoundedRectangle(cornerRadius: 8).stroke(
                r.style == i ? lavender : .clear, lineWidth: 1.2))
          }.buttonStyle(.plain).accessibilityAddTraits(r.style == i ? .isSelected : [])
        }
      }
      Divider()
      Picker("画幅", selection: $r.ratio) {
        Text("横屏  16:9").tag(0)
        Text("竖屏  9:16").tag(1)
        Text("方形  1:1").tag(2)
      }
      Picker("画质", selection: $r.quality) {
        Text("快速 · 720 / 30 fps").tag(0)
        Text("高清 · 1080 / 60 fps").tag(1)
        Text("超清 · 2160 / 30 fps").tag(2)
      }
      Divider()
      HStack {
        Toggle("五线谱", isOn: $r.score).frame(width: 115, alignment: .leading)
        Toggle("玻璃手", isOn: $r.hands)
      }
      HStack {
        Toggle("动态光效", isOn: $r.fx).frame(width: 115, alignment: .leading)
        Toggle("画面淡入淡出", isOn: $r.fade)
      }
    }.font(.system(size: 13))
  }
  var playing: some View {
    VStack(alignment: .leading, spacing: 15) {
      heading("视频音轨")
      Picker("声音", selection: $r.audio) {
        if r.isAudio { Text("保留原声").tag("original") }
        Text("钢琴重奏").tag("piano")
        Text("静音").tag("silent")
      }.labelsHidden().pickerStyle(.segmented)
      Text(
        r.audio == "original"
          ? "原录音配音，识别出的音符驱动画面。" : r.audio == "piano" ? "使用内置钢琴采样演奏所选音符。" : "只导出画面，不包含音轨。"
      ).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Divider()
      if !r.isAudio {
        Picker(
          "音轨",
          selection: Binding(
            get: { r.track },
            set: {
              r.track = $0
              r.inspect()
            })
        ) {
          Text("全部非鼓轨").tag(-1)
          ForEach(r.song?.tracks ?? [], id: \.index) { t in
            Text("\(t.index+1) · \(t.name.prefix(17))").tag(t.index)
          }
        }.disabled(r.song == nil)
      }
      Picker(
        "分手",
        selection: Binding(
          get: { r.split },
          set: {
            r.split = $0
            r.inspect()
          })
      ) {
        Text("自动 · 优先原分轨").tag(0)
        Text("按乐句重新分手").tag(-1)
        Text("按 G3 分界").tag(55)
        Text("按 C4 分界").tag(60)
        Text("按 F4 分界").tag(65)
      }.disabled(r.song == nil)
      Divider()
      heading("音频转 MIDI")
      Picker(
        "识别模式",
        selection: Binding(
          get: { r.sensitivity },
          set: {
            r.sensitivity = $0
            if r.isAudio { r.retry() }
          })
      ) {
        Text("快速 · 单遍").tag(0)
        Text("精细 · 多遍校对").tag(1)
        Text("捕捉弱音 · 多遍").tag(2)
      }.labelsHidden().frame(maxWidth: .infinity)
      Text("适合钢琴独奏。更改模式会重新识别当前音频；捕捉弱音也可能增加误音。").font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
  var credits: some View {
    VStack(alignment: .leading, spacing: 15) {
      Toggle("显示曲名与作者", isOn: $r.showTitle)
      TextField("曲名", text: $r.title).disabled(!r.showTitle)
      TextField("作者或演奏者", text: $r.artist).disabled(!r.showTitle)
      Text("横屏显示在左下角，竖屏与方形显示在谱面上方。").font(.caption).foregroundStyle(.secondary).fixedSize(
        horizontal: false, vertical: true)
      Divider()
      heading("右下角水印")
      TextField("账号或署名（选填）", text: $r.mark)
      Divider()
      heading("片头与片尾 · 不改变曲长")
      TextField("片头文字（选填）", text: $r.intro)
      TextField("片尾文字（选填）", text: $r.outro)
      Text("片头和片尾在曲内淡入淡出，留空关闭。").font(.caption).foregroundStyle(.secondary).fixedSize(
        horizontal: false, vertical: true)
    }.textFieldStyle(.roundedBorder)
  }
}
struct Studio: View {
  @StateObject var r = Runner()
  @State var dropping = false
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 10) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
        VStack(alignment: .leading, spacing: 1) {
          Text("PianoFlow").font(.system(size: 23, weight: .semibold, design: .rounded))
          Text("玻璃琴手   /   STUDIO  4.2.0").font(.system(size: 10, weight: .medium)).tracking(1.1)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Menu("示例曲") {
          ForEach(["星汐", "余晖", "琉璃花园"], id: \.self) { s in
            Button(s) { r.load(samples.appendingPathComponent(s + ".mid")) }
          }
        }.fixedSize().disabled(r.busy)
        Button {
          r.choose()
        } label: {
          Label("导入音乐…", systemImage: "folder")
        }.keyboardShortcut("o").controlSize(.large).disabled(r.busy)
      }
      HStack(alignment: .top, spacing: 16) {
        VStack(alignment: .leading, spacing: 12) {
          stage
          HStack(spacing: 12) {
            Image(systemName: r.isAudio ? "waveform" : "pianokeys").font(.system(size: 20))
              .foregroundStyle(lavender).frame(width: 42, height: 42).background(
                inset, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
              Text(r.source?.lastPathComponent ?? "导入一首钢琴曲").font(
                .system(size: 16, weight: .semibold)
              ).lineLimit(1).truncationMode(.middle)
              Text(r.song?.description ?? "支持 WAV、MP3、M4A、FLAC 和 MIDI").foregroundStyle(.secondary)
                .monospacedDigit().font(.system(size: 12))
            }
            Spacer()
            if let url = r.finished, !r.preview {
              Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } else if r.isAudio && r.song == nil && !r.busy {
              Button("重新识别") { r.retry() }
            } else if let song = r.song {
              Text(song.mode).font(.caption).foregroundStyle(mint)
            }
          }.padding(.horizontal, 4).frame(height: 64)
        }.frame(width: 650)
        Options(r: r)
      }
      Divider()
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 5) {
          if !r.warning.isEmpty {
            Text(r.warning).foregroundStyle(.orange).lineLimit(2).help(r.warning)
          } else if r.player != nil && r.applied != r.fingerprint {
            Text("设置已更改，请重新预览").foregroundStyle(.orange)
          } else {
            Text(r.status.isEmpty ? "拖入音频或 MIDI 开始制作" : r.status).lineLimit(1)
          }
          Label("离线运行  ·  模型已内置", systemImage: "lock.fill").foregroundStyle(.secondary)
        }.font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
        if r.busy {
          Button("取消任务") { r.cancel() }.keyboardShortcut(.cancelAction)
        } else {
          Button("导出 MIDI…") { r.export(midi: true) }.disabled(!r.ready).help(
            "按当前音轨和左右手分配另存为双轨 MIDI")
          Button {
            r.audition()
          } label: {
            Label("预览前 12 秒", systemImage: "play.fill")
          }.disabled(!r.ready).keyboardShortcut("r")
          Button {
            r.export()
          } label: {
            Label("导出视频…", systemImage: "square.and.arrow.up")
          }.disabled(!r.ready).buttonStyle(.borderedProminent).tint(
            Color(red: 0.41, green: 0.31, blue: 0.83)
          ).keyboardShortcut("e")
        }
      }.controlSize(.large).frame(height: 42)
    }.padding(.horizontal, 24).padding(.vertical, 20).background(
      Color(red: 0.063, green: 0.067, blue: 0.094)
    )
    .overlay {
      if dropping {
        RoundedRectangle(cornerRadius: 16).stroke(mint, style: StrokeStyle(lineWidth: 3, dash: [9]))
          .padding(5).allowsHitTesting(false)
      }
    }
    .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { items in
      guard !r.busy, let provider = items.first else { return false }
      provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
        if let data = data, let u = URL(dataRepresentation: data, relativeTo: nil) {
          DispatchQueue.main.async { r.load(u) }
        }
      }
      return true
    }
    .onOpenURL { url in if url.isFileURL { r.load(url) } }
    .onAppear { NSApp.activate(ignoringOtherApps: true) }
    .onDisappear { r.close() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) {
      _ in r.close()
    }
    .alert(
      "未能完成", isPresented: Binding(get: { !r.error.isEmpty }, set: { if !$0 { r.error = "" } })
    ) {
      Button("好") { r.error = "" }
    } message: {
      Text(r.error)
    }
    .preferredColorScheme(.dark)
  }
  var stage: some View {
    ZStack {
      if let player = r.player {
        Playback(player: player)
      } else {
        if let img = NSImage(contentsOf: root.appendingPathComponent("stage.jpg")) {
          Image(nsImage: img).resizable().scaledToFill().opacity(r.busy ? 0.29 : 0.92)
        }
        if r.busy {
          VStack(spacing: 13) {
            Text(r.status).font(.headline).monospacedDigit()
            ProgressView(value: r.progress).tint(lavender).frame(width: 300)
            Text("\(Int(100*r.progress)) %").monospacedDigit().foregroundStyle(.secondary)
          }.padding(24).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
        } else {
          VStack(alignment: .leading) {
            HStack {
              Text("示例画面").font(.caption).padding(.horizontal, 10).padding(.vertical, 6).background(
                .black.opacity(0.58), in: Capsule())
              Spacer()
            }
            Spacer()
            HStack {
              Spacer()
              Button {
                if r.ready { r.audition() } else { r.choose() }
              } label: {
                Label(
                  r.ready ? "生成当前曲目预览" : "拖入音乐文件，或点击选择",
                  systemImage: r.ready ? "play.fill" : "arrow.down.doc"
                ).font(.system(size: 14, weight: .medium)).padding(.horizontal, 17).padding(
                  .vertical, 11
                ).background(.ultraThinMaterial, in: Capsule()).overlay(
                  Capsule().stroke(.white.opacity(0.22)))
              }.buttonStyle(.plain)
              Spacer()
            }
          }.padding(15)
        }
      }
    }.frame(width: 650, height: 366).background(.black).clipShape(
      RoundedRectangle(cornerRadius: 14))
  }
}
final class Delegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
@main struct PianoFlow: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  var body: some Scene {
    Window("PianoFlow 4.2.0 · 玻璃琴手", id: "studio") { Studio() }.windowResizability(.contentSize)
      .commands {
        CommandGroup(replacing: .help) {
          Button("PianoFlow 使用说明") {
            NSWorkspace.shared.open(root.appendingPathComponent("使用说明.txt"))
          }
        }
      }
  }
}
