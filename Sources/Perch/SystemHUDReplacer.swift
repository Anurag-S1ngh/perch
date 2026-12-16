import AppKit
import ApplicationServices
import CoreAudio
import AudioToolbox

/// Replaces macOS's own volume/brightness indicator with Perch's HUD.
///
/// An event tap catches the media keys (system-defined events), Perch applies
/// the change itself and swallows the key, so macOS never draws its indicator.
/// Needs Accessibility permission; anything Perch can't handle (an output
/// without software volume, no built-in display) passes through untouched.
@MainActor
final class SystemHUDReplacer {
    private static let systemDefinedType: UInt32 = 14
    private static let keySoundUp = 0, keySoundDown = 1, keyBrightnessUp = 2, keyBrightnessDown = 3, keyMute = 7

    private let hud: HUDModule
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var trustTimer: Timer?

    init(hud: HUDModule) {
        self.hud = hud
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        apply()
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    private var wantsVolume: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: Prefs.hudReplaceSystem) && d.bool(forKey: Prefs.hudVolume) && hud.isEnabled
    }

    private var wantsBrightness: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: Prefs.hudReplaceSystem) && d.bool(forKey: Prefs.hudBrightness) && hud.isEnabled
    }

    private func apply() {
        if wantsVolume || wantsBrightness { start() } else { stop() }
    }

    /// Shows the system Accessibility prompt, then starts as soon as it's granted
    /// (no relaunch needed).
    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        waitForTrust()
    }

    private func waitForTrust() {
        guard trustTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted() else { return }
                self.trustTimer?.invalidate()
                self.trustTimer = nil
                self.apply()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trustTimer = timer
    }

    private func start() {
        guard tap == nil else { return }
        guard AXIsProcessTrusted() else {
            waitForTrust()
            return
        }
        let mask = CGEventMask(1) << CGEventMask(Self.systemDefinedType)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let replacer = Unmanaged<SystemHUDReplacer>.fromOpaque(userInfo).takeUnretainedValue()
            return MainActor.assumeIsolated { replacer.handle(type: type, event: event) }
        }
        let info = Unmanaged.passUnretained(self).toOpaque()
        for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
            if let created = CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                                               eventsOfInterest: mask, callback: callback, userInfo: info) {
                tap = created
                break
            }
        }
        guard let tap else {
            NSLog("Perch: couldn't create the media key tap")
            return
        }
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // macOS disables slow taps; switch it straight back on.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == Self.systemDefinedType,
              let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }
        let key = (ns.data1 & 0xFFFF_0000) >> 16
        let isDown = ((ns.data1 & 0xFF00) >> 8) == 0xA
        // ⌥⇧ + key = quarter steps, like macOS.
        let fine = ns.modifierFlags.contains(.option) && ns.modifierFlags.contains(.shift)
        let step: Float = fine ? 1 / 64 : 1 / 16

        switch key {
        case Self.keySoundUp, Self.keySoundDown, Self.keyMute:
            guard wantsVolume, let device = AudioControl.defaultOutput(), AudioControl.canSetVolume(device) else { break }
            if isDown {
                if key == Self.keyMute {
                    AudioControl.setMuted(device, !AudioControl.isMuted(device))
                } else {
                    let current = AudioControl.volume(device) ?? 0
                    let target = min(1, max(0, current + (key == Self.keySoundUp ? step : -step)))
                    if key == Self.keySoundUp { AudioControl.setMuted(device, false) }
                    AudioControl.setVolume(device, target)
                }
                // Show even at the limits (e.g. pressing up at 100%), like macOS does.
                hud.show(.volume, level: AudioControl.volume(device) ?? 0, muted: AudioControl.isMuted(device))
            }
            return nil

        case Self.keyBrightnessUp, Self.keyBrightnessDown:
            guard wantsBrightness, let current = BrightnessControl.get() else { break }
            if isDown {
                let target = min(1, max(0, current + (key == Self.keyBrightnessUp ? step : -step)))
                BrightnessControl.set(target)
                hud.show(.brightness, level: target, muted: false)
            }
            return nil

        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }
}

/// Default output device volume / mute via CoreAudio.
enum AudioControl {
    private static var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    private static var muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)

    static func defaultOutput() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    static func canSetVolume(_ device: AudioObjectID) -> Bool {
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &volumeAddress)
            && AudioObjectIsPropertySettable(device, &volumeAddress, &settable) == noErr
            && settable.boolValue
    }

    static func volume(_ device: AudioObjectID) -> Float? {
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &volumeAddress, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func setVolume(_ device: AudioObjectID, _ value: Float) {
        var v = Float32(value)
        AudioObjectSetPropertyData(device, &volumeAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    static func isMuted(_ device: AudioObjectID) -> Bool {
        guard AudioObjectHasProperty(device, &muteAddress) else { return false }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(device, &muteAddress, 0, nil, &size, &value)
        return value != 0
    }

    struct OutputDevice: Identifiable, Hashable {
        let id: AudioObjectID
        let name: String
    }

    /// Every device that can play sound (speakers, headphones, AirPods, AirPlay…).
    static func outputDevices() -> [OutputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }

        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioDevicePropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &nameAddress, 0, nil, &nameSize, &name) == noErr,
                  let value = name?.takeRetainedValue() as String? else { return nil }
            return OutputDevice(id: id, name: value)
        }
    }

    static func setDefaultOutput(_ id: AudioObjectID) {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = id
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &device)
    }

    static func setMuted(_ device: AudioObjectID, _ muted: Bool) {
        guard AudioObjectHasProperty(device, &muteAddress) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &muteAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}

/// Built-in display brightness through the private DisplayServices framework.
enum BrightnessControl {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: Get.self) }
    private static let setter = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: Set.self) }

    static var builtInDisplay: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &count)
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static func get() -> Float? {
        guard let getter, setter != nil, let display = builtInDisplay else { return nil }
        var value: Float = 0
        return getter(display, &value) == 0 ? value : nil
    }

    static func set(_ value: Float) {
        guard let setter, let display = builtInDisplay else { return }
        _ = setter(display, value)
    }
}
