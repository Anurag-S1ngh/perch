import SwiftUI

@MainActor
final class MediaModule: IslandModule {
    enum Player: String {
        case spotify = "Spotify"
        case music = "Music"

        var bundleID: String { self == .spotify ? "com.spotify.client" : "com.apple.Music" }
        var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
    }

    @Published private(set) var player: Player?
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var positionDate = Date()
    @Published private(set) var artwork: NSImage? {
        didSet { tint = artwork.map(Self.vividColor(of:)) ?? .pink }
    }
    @Published private(set) var tint: Color = .pink
    @Published private(set) var permissionDenied = false

    private var artworkKey = ""

    init() { super.init(id: "media", name: "Now Playing", icon: "music.note", basePriority: 60) }

    override var expandedHeight: CGFloat { player == nil ? 104 : 136 }
    override var isLive: Bool { isFlashing || isPlaying }
    override var compactWidth: CGFloat? {
        isFlashing ? 380 : CGFloat(UserDefaults.standard.double(forKey: Prefs.pillWidth)) + 50
    }
    override var notchWing: CGFloat { 54 }
    override var prefersBelowNotch: Bool { isFlashing }

    static func vividColor(of image: NSImage) -> Color {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .pink }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .pink }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let average = NSColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                              blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        average.usingColorSpace(.deviceRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s < 0.12 { return Color(white: 0.92) }
        return Color(hue: h, saturation: min(1, max(0.45, s * 1.3)), brightness: max(0.85, b))
    }

    override func start() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: .init("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            MainActor.assumeIsolated { self?.handle(info, from: .spotify) }
        }
        center.addObserver(forName: .init("com.apple.Music.playerInfo"), object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            MainActor.assumeIsolated { self?.handle(info, from: .music) }
        }
        if Player.spotify.isRunning { refresh(.spotify) } else if Player.music.isRunning { refresh(.music) }

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self, let player = self.player, player.bundleID == bundleID else { return }
                self.clear()
            }
        }
    }

    override func tabVisibilityChanged() {
        if isTabVisible, let player { refresh(player) }
    }

    func currentPosition(at date: Date) -> TimeInterval {
        guard isPlaying else { return position }
        return min(duration, position + date.timeIntervalSince(positionDate))
    }

    private func handle(_ info: [AnyHashable: Any], from source: Player) {
        let state = info["Player State"] as? String
        if state == "Stopped" {
            if player == source { clear() }
            return
        }
        if player != nil, player != source, isPlaying, state != "Playing" { return }

        let previousTitle = title
        player = source
        isPlaying = state == "Playing"
        if let name = info["Name"] as? String { title = name }
        if isPlaying, !previousTitle.isEmpty, title != previousTitle, !isTabVisible,
           UserDefaults.standard.bool(forKey: Prefs.notifySongChange), !ToastModule.isQuiet {
            flash(for: 3.5)
        }
        if let artist = info["Artist"] as? String { self.artist = artist }
        if let ms = (info["Duration"] ?? info["Total Time"]) as? Double { duration = ms / 1000 }
        if let pos = info["Playback Position"] as? Double {
            position = pos
            positionDate = Date()
        }
        refresh(source)
    }

    private func clear() {
        player = nil
        title = ""
        artist = ""
        isPlaying = false
        artwork = nil
        artworkKey = ""
    }

    private func refresh(_ source: Player) {
        guard source.isRunning else {
            if player == source { clear() }
            return
        }
        let app = source.rawValue
        let script = """
        tell application "\(app)"
            set s to player state as string
            if s is "stopped" then return s
            set t to current track
            return s & linefeed & (name of t) & linefeed & (artist of t) & linefeed & ((duration of t) as string) & linefeed & ((player position) as string)
        end tell
        """
        Task {
            let result = await AppleScriptRunner.run(script)
            if result.errorCode == -1743 { permissionDenied = true; return }
            guard let text = result.string else { return }
            permissionDenied = false
            let parts = text.components(separatedBy: "\n")
            if parts.first == "stopped" { if player == source { clear() }; return }
            guard parts.count >= 5 else { return }
            player = source
            isPlaying = parts[0] == "playing"
            title = parts[1]
            artist = parts[2]
            let rawDuration = Self.number(parts[3])
            duration = source == .spotify ? rawDuration / 1000 : rawDuration
            position = Self.number(parts[4])
            positionDate = Date()
            loadArtwork(source)
        }
    }

    private static func number(_ s: String) -> Double {
        Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
    }

    private func loadArtwork(_ source: Player) {
        let key = "\(source.rawValue)|\(title)|\(artist)"
        guard key != artworkKey else { return }
        artworkKey = key
        artwork = nil
        Task {
            switch source {
            case .spotify:
                let result = await AppleScriptRunner.run(#"tell application "Spotify" to return artwork url of current track"#)
                guard let s = result.string, let url = URL(string: s),
                      let (data, _) = try? await URLSession.shared.data(from: url) else { return }
                if artworkKey == key { artwork = NSImage(data: data) }
            case .music:
                let result = await AppleScriptRunner.run(#"tell application "Music" to return raw data of artwork 1 of current track"#)
                if let data = result.data, artworkKey == key { artwork = NSImage(data: data) }
            }
        }
    }

    func send(_ command: String) {
        guard let player, player.isRunning else { return }
        Task {
            _ = await AppleScriptRunner.run(#"tell application "\#(player.rawValue)" to \#(command)"#)
            try? await Task.sleep(for: .milliseconds(250))
            refresh(player)
        }
    }

    func togglePlayPause() {
        position = currentPosition(at: Date())
        positionDate = Date()
        isPlaying.toggle()
        send("playpause")
    }

    func seek(to seconds: TimeInterval) {
        guard let player, player.isRunning, duration > 0 else { return }
        let target = min(max(0, seconds), duration - 0.5)
        position = target
        positionDate = Date()
        let value = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), target)
        Task {
            _ = await AppleScriptRunner.run(#"tell application "\#(player.rawValue)" to set player position to \#(value)"#)
            try? await Task.sleep(for: .milliseconds(300))
            refresh(player)
        }
    }

    func openPlayer() {
        guard let player,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    override func compactLeading() -> AnyView { AnyView(MediaCompactLeading(module: self)) }
    override func compactTrailing() -> AnyView { AnyView(EqualizerBars(isPlaying: isPlaying, tint: tint)) }
    override func expanded() -> AnyView { AnyView(MediaExpanded(module: self)) }
    override func compactBubble() -> AnyView { AnyView(MediaArtwork(module: self, size: 16, radius: 4)) }
}

private struct MediaCompactLeading: View {
    @ObservedObject var module: MediaModule

    var body: some View {
        HStack(spacing: 8) {
            MediaArtwork(module: module, size: 18, radius: 4)
            if module.isFlashing {
                HStack(spacing: 4) {
                    Text(module.title).foregroundStyle(.white)
                    Text("·").foregroundStyle(.white.opacity(0.4))
                    Text(module.artist).foregroundStyle(.white.opacity(0.6))
                }
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: 250, alignment: .leading)
                .transition(.opacity.combined(with: .offset(x: -6)))
            }
        }
    }
}

struct MediaArtwork: View {
    @ObservedObject var module: MediaModule
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let artwork = module.artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.45, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }
}

struct EqualizerBars: NSViewRepresentable {
    let isPlaying: Bool
    var tint: Color = .pink

    func makeNSView(context: Context) -> EqualizerView { EqualizerView() }

    func updateNSView(_ view: EqualizerView, context: Context) {
        view.update(isPlaying: isPlaying, color: NSColor(tint).cgColor, still: Motion.reduced)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: EqualizerView, context: Context) -> CGSize? {
        EqualizerView.size
    }
}

final class EqualizerView: NSView {
    static let size = CGSize(width: 4 * 2.5 + 3 * 2, height: 12)
    private static let periods: [CFTimeInterval] = [0.62, 0.47, 0.73, 0.40]
    private static let stillLevels: [CGFloat] = [0.5, 0.8, 0.4, 0.65]
    private static let minScale: CGFloat = 3 / 12

    private var bars: [CALayer] = []
    private var wantsAnimation = false

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        for i in 0..<4 {
            let bar = CALayer()
            bar.frame = CGRect(x: CGFloat(i) * 4.5, y: 0, width: 2.5, height: Self.size.height)
            bar.cornerRadius = 1.25
            bar.transform = CATransform3DMakeScale(1, Self.minScale, 1)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { Self.size }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsAnimation { startAnimating() }
    }

    func update(isPlaying: Bool, color: CGColor, still: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = color }
        CATransaction.commit()

        if isPlaying, !still {
            startAnimating()
        } else {
            stopAnimating(levels: isPlaying ? Self.stillLevels : Array(repeating: 0, count: 4))
        }
    }

    private func startAnimating() {
        wantsAnimation = true
        guard window != nil, bars.first?.animation(forKey: "eq") == nil else { return }
        let now = CACurrentMediaTime()
        for (i, bar) in bars.enumerated() {
            let anim = CABasicAnimation(keyPath: "transform.scale.y")
            anim.fromValue = Self.minScale
            anim.toValue = 1.0
            anim.duration = Self.periods[i]
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            anim.beginTime = now - Double(i) * 0.21
            anim.isRemovedOnCompletion = false
            bar.add(anim, forKey: "eq")
        }
    }

    private func stopAnimating(levels: [CGFloat]) {
        wantsAnimation = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "eq")
            let scale = Self.minScale + (1 - Self.minScale) * levels[i]
            bar.transform = CATransform3DMakeScale(1, scale, 1)
        }
        CATransaction.commit()
    }
}

struct SeekBar: View {
    @ObservedObject var module: MediaModule
    @State private var scrub: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = module.duration
            let livePosition = module.currentPosition(at: context.date)
            let shown = scrub.map { $0 * duration } ?? livePosition
            let fraction = duration > 0 ? min(1, max(0, shown / duration)) : 0
            let active = hovering || scrub != nil

            VStack(spacing: 3) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.15))
                        Capsule().fill(module.tint).frame(width: geo.size.width * fraction)
                        if active {
                            Circle()
                                .fill(.white)
                                .frame(width: 10, height: 10)
                                .offset(x: geo.size.width * fraction - 5)
                        }
                    }
                    .frame(height: active ? 6 : 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                scrub = min(1, max(0, value.location.x / geo.size.width))
                            }
                            .onEnded { value in
                                let f = min(1, max(0, value.location.x / geo.size.width))
                                module.seek(to: f * duration)
                                scrub = nil
                            }
                    )
                }
                .frame(height: 14)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: active)

                HStack {
                    Text(shown.clock)
                    Spacer()
                    Text("-" + max(0, duration - shown).clock)
                }
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }
}

private struct MediaExpanded: View {
    @ObservedObject var module: MediaModule

    var body: some View {
        if module.player == nil {
            EmptyState(icon: "music.note", text: "Play something in Spotify or Music")
        } else {
            VStack(spacing: 10) {
            HStack(spacing: 16) {
                MediaArtwork(module: module, size: 84, radius: 14)
                    .onTapGesture { module.openPlayer() }
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(module.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(module.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    SeekBar(module: module)
                    if module.permissionDenied {
                        Text("Allow Perch under Privacy & Security → Automation for controls")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }

                HStack(spacing: 6) {
                    IslandButton(icon: "backward.fill", size: 12) { module.send("previous track") }
                    IslandButton(icon: module.isPlaying ? "pause.fill" : "play.fill", size: 15, prominent: true) {
                        module.togglePlayPause()
                    }
                    IslandButton(icon: "forward.fill", size: 12) { module.send("next track") }
                }
            }
            VolumeRow(tint: module.tint)
            }
            .frame(maxHeight: .infinity)
        }
    }
}

private struct VolumeRow: View {
    let tint: Color
    @State private var volume: Double = 0
    @State private var editing = false
    @State private var deviceName = ""

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.5))
            Slider(value: $volume, in: 0...1) { isEditing in editing = isEditing }
                .controlSize(.mini)
                .tint(tint)
                .onChange(of: volume) { _, value in
                    guard editing, let device = AudioControl.defaultOutput() else { return }
                    AudioControl.setMuted(device, false)
                    AudioControl.setVolume(device, Float(value))
                }
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.5))

            Menu {
                let current = AudioControl.defaultOutput()
                ForEach(AudioControl.outputDevices()) { device in
                    Button {
                        AudioControl.setDefaultOutput(device.id)
                        refresh()
                    } label: {
                        if device.id == current { Label(device.name, systemImage: "checkmark") } else { Text(device.name) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "airplayaudio").font(.system(size: 10, weight: .semibold))
                    Text(deviceName).font(.system(size: 10, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.7))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(.white.opacity(0.08)))
                .frame(maxWidth: 140)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Output device")
        }
        .onAppear(perform: refresh)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if !editing { refresh() }
        }
    }

    private func refresh() {
        guard let device = AudioControl.defaultOutput() else { return }
        volume = Double(AudioControl.isMuted(device) ? 0 : (AudioControl.volume(device) ?? 0))
        deviceName = AudioControl.outputDevices().first { $0.id == device }?.name ?? "Output"
    }
}
