import SwiftUI
import CoreAudio
import AudioToolbox

@MainActor
final class HUDModule: IslandModule {
    enum Kind { case volume, brightness }

    enum Style: String, CaseIterable, Identifiable {
        case bar, percent, both
        var id: String { rawValue }
        var label: String {
            switch self {
            case .bar: return "Bar"
            case .percent: return "Percentage"
            case .both: return "Bar + percentage"
            }
        }
    }

    enum Tint: String, CaseIterable, Identifiable {
        case white, accent, music
        var id: String { rawValue }
        var label: String {
            switch self {
            case .white: return "White"
            case .accent: return "System accent"
            case .music: return "Album artwork"
            }
        }
    }

    @Published private(set) var kind: Kind = .volume
    @Published private(set) var level: Float = 0
    @Published private(set) var muted = false
    @Published private(set) var showing = false

    private let media: MediaModule
    private var volume: VolumeWatcher?
    private var brightness: BrightnessWatcher?
    private var hideTask: Task<Void, Never>?

    init(media: MediaModule) {
        self.media = media
        super.init(id: "hud", name: "HUDs", icon: "slider.horizontal.3", basePriority: 300)
    }

    override var hasTab: Bool { false }
    override var isLive: Bool { showing }
    override var compactWidth: CGFloat? { 300 }
    override var notchWing: CGFloat { 170 }

    override func start() {
        volume = VolumeWatcher { [weak self] level, muted in
            guard UserDefaults.standard.bool(forKey: Prefs.hudVolume) else { return }
            self?.show(.volume, level: level, muted: muted)
        }
        brightness = BrightnessWatcher { [weak self] level in
            guard UserDefaults.standard.bool(forKey: Prefs.hudBrightness) else { return }
            self?.show(.brightness, level: level, muted: false)
        }
    }

    func show(_ kind: Kind, level: Float, muted: Bool) {
        guard isEnabled else { return }
        self.kind = kind
        self.level = level
        self.muted = muted
        showing = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            showing = false
        }
    }

    var style: Style { Style(rawValue: UserDefaults.standard.string(forKey: Prefs.hudStyle) ?? "") ?? .both }

    var tint: Color {
        switch Tint(rawValue: UserDefaults.standard.string(forKey: Prefs.hudTint) ?? "") ?? .white {
        case .white: return .white
        case .accent: return .accentColor
        case .music: return media.tint
        }
    }

    override func compactLeading() -> AnyView { AnyView(HUDIcon(module: self)) }
    override func compactTrailing() -> AnyView { AnyView(HUDLevel(module: self)) }
}

private struct HUDIcon: View {
    @ObservedObject var module: HUDModule

    var body: some View {
        Group {
            switch module.kind {
            case .volume:
                if module.muted || module.level == 0 {
                    Image(systemName: "speaker.slash.fill")
                } else {
                    Image(systemName: "speaker.wave.3.fill", variableValue: Double(module.level))
                }
            case .brightness:
                Image(systemName: module.level < 0.35 ? "sun.min.fill" : "sun.max.fill")
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(module.tint)
        .contentTransition(.symbolEffect(.replace))
        .frame(width: 22, alignment: .leading)
    }
}

private struct HUDLevel: View {
    @ObservedObject var module: HUDModule

    var body: some View {
        let shown = module.muted ? 0 : module.level
        HStack(spacing: 8) {
            if module.style != .percent {
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule()
                        .fill(module.tint)
                        .frame(width: max(0, 120 * CGFloat(shown)))
                }
                .frame(width: 120, height: 6)
                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: shown)
            }
            if module.style != .bar {
                Text(module.muted ? "Muted" : "\(Int((shown * 100).rounded()))")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(module.tint)
                    .contentTransition(.numericText())
                    .frame(minWidth: 26, alignment: .trailing)
            }
        }
    }
}

@MainActor
final class VolumeWatcher {
    private let onChange: (Float, Bool) -> Void
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var last: (Float, Bool)?
    private var deviceBlock: AudioObjectPropertyListenerBlock?
    private var valueBlock: AudioObjectPropertyListenerBlock?

    init(onChange: @escaping (Float, Bool) -> Void) {
        self.onChange = onChange
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.bindDefaultDevice() }
        }
        deviceBlock = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &AudioControl.defaultOutputAddress, .main, block)
        bindDefaultDevice()
    }

    private func bindDefaultDevice() {
        if device != kAudioObjectUnknown, let valueBlock {
            AudioObjectRemovePropertyListenerBlock(device, &AudioControl.volumeAddress, .main, valueBlock)
            AudioObjectRemovePropertyListenerBlock(device, &AudioControl.muteAddress, .main, valueBlock)
        }
        guard let id = AudioControl.defaultOutput() else { return }
        device = id
        last = read()

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.valueChanged() }
        }
        valueBlock = block
        AudioObjectAddPropertyListenerBlock(device, &AudioControl.volumeAddress, .main, block)
        AudioObjectAddPropertyListenerBlock(device, &AudioControl.muteAddress, .main, block)
    }

    private func valueChanged() {
        guard let now = read() else { return }
        defer { last = now }
        if let last, abs(last.0 - now.0) < 0.001, last.1 == now.1 { return }
        onChange(now.0, now.1)
    }

    private func read() -> (Float, Bool)? {
        guard let volume = AudioControl.volume(device) else { return nil }
        return (volume, AudioControl.isMuted(device))
    }
}

@MainActor
final class BrightnessWatcher {
    private let onChange: (Float) -> Void
    private var last: Float?
    private var timer: Timer?

    init(onChange: @escaping (Float) -> Void) {
        self.onChange = onChange
        guard BrightnessControl.isAvailable else { return }
        last = BrightnessControl.get()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll() {
        guard UserDefaults.standard.bool(forKey: Prefs.hudBrightness) else {
            last = nil
            return
        }
        guard let now = BrightnessControl.get() else { return }
        defer { last = now }
        guard let last else { return }
        let delta = abs(now - last)
        let recentlyFired = Date().timeIntervalSince(lastFired) < 1.8
        if delta >= 0.02 || (recentlyFired && delta >= 0.001) {
            lastFired = Date()
            onChange(now)
        }
    }

    private var lastFired = Date.distantPast
}
