import SwiftUI
import CoreAudio
import AudioToolbox

/// Volume and brightness HUDs shown in the island. With "Replace the macOS
/// indicator" on, `SystemHUDReplacer` handles the keys so only this HUD shows.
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

// MARK: Watchers

/// Listens to the default output device's volume and mute via CoreAudio.
@MainActor
final class VolumeWatcher {
    private let onChange: (Float, Bool) -> Void
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var last: (Float, Bool)?
    private var deviceBlock: AudioObjectPropertyListenerBlock?
    private var valueBlock: AudioObjectPropertyListenerBlock?

    private var defaultDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    private var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    private var muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)

    init(onChange: @escaping (Float, Bool) -> Void) {
        self.onChange = onChange
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.bindDefaultDevice() }
        }
        deviceBlock = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultDeviceAddress, .main, block)
        bindDefaultDevice()
    }

    private func bindDefaultDevice() {
        if device != kAudioObjectUnknown, let valueBlock {
            AudioObjectRemovePropertyListenerBlock(device, &volumeAddress, .main, valueBlock)
            AudioObjectRemovePropertyListenerBlock(device, &muteAddress, .main, valueBlock)
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultDeviceAddress, 0, nil, &size, &id) == noErr else { return }
        device = id
        last = read() // switching devices shouldn't pop the HUD

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.valueChanged() }
        }
        valueBlock = block
        AudioObjectAddPropertyListenerBlock(device, &volumeAddress, .main, block)
        AudioObjectAddPropertyListenerBlock(device, &muteAddress, .main, block)
    }

    private func valueChanged() {
        guard let now = read() else { return }
        defer { last = now }
        if let last, abs(last.0 - now.0) < 0.001, last.1 == now.1 { return }
        onChange(now.0, now.1)
    }

    private func read() -> (Float, Bool)? {
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectHasProperty(device, &volumeAddress),
              AudioObjectGetPropertyData(device, &volumeAddress, 0, nil, &size, &volume) == noErr else { return nil }
        var mute: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(device, &muteAddress) {
            AudioObjectGetPropertyData(device, &muteAddress, 0, nil, &size, &mute)
        }
        return (volume, mute != 0)
    }
}

/// Built-in display brightness. macOS has no public change notification,
/// so this polls a private DisplayServices call 5× a second (cheap) and only
/// reacts to key-press-sized jumps, not slow auto-brightness drift.
@MainActor
final class BrightnessWatcher {
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32

    private let onChange: (Float) -> Void
    private let getBrightness: GetBrightness?
    private var last: Float?
    private var timer: Timer?

    init(onChange: @escaping (Float) -> Void) {
        self.onChange = onChange
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        getBrightness = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetBrightness.self) }
        guard getBrightness != nil else { return }
        last = read()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func builtInDisplay() -> CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &count)
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    private func read() -> Float? {
        guard let getBrightness, let display = builtInDisplay() else { return nil }
        var value: Float = 0
        return getBrightness(display, &value) == 0 ? value : nil
    }

    private func poll() {
        // Brightness HUD off: do no work, and forget the old value so turning it
        // back on doesn't show a stale jump.
        guard UserDefaults.standard.bool(forKey: Prefs.hudBrightness) else {
            last = nil
            return
        }
        guard let now = read() else { return }
        defer { last = now }
        guard let last else { return }
        let delta = abs(now - last)
        // Brightness keys move ~6% per press; auto-brightness drifts far slower.
        // Once the HUD is up, follow every change so it settles on the exact value.
        let recentlyFired = Date().timeIntervalSince(lastFired) < 1.8
        if delta >= 0.02 || (recentlyFired && delta >= 0.001) {
            lastFired = Date()
            onChange(now)
        }
    }

    private var lastFired = Date.distantPast
}
