import SwiftUI
import IOKit.ps
import IOBluetooth
import CoreBluetooth

/// Shows a quick moment when the charger is connected/disconnected and
/// stays live when the battery is critically low.
@MainActor
final class BatteryModule: IslandModule {
    @Published private(set) var hasBattery = false
    @Published private(set) var percent = 100
    @Published private(set) var isCharging = false
    @Published private(set) var isPluggedIn = false
    @Published private(set) var minutesRemaining: Int?

    /// Connected Bluetooth accessories that report a battery level (e.g. AirPods).
    struct Accessory: Identifiable, Equatable {
        var id: String { name }
        let name: String
        let icon: String
        let percent: Int
    }
    @Published private(set) var accessories: [Accessory] = []
    private var accessoryTimer: Timer?

    /// Only with Bluetooth permission already granted: reading devices
    /// otherwise triggers the permission prompt.
    func refreshAccessories() {
        guard CBManager.authorization == .allowedAlways else {
            if !accessories.isEmpty { accessories = [] }
            return
        }
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let found = devices.filter { $0.isConnected() }.compactMap { device -> Accessory? in
            guard let percent = BluetoothWatcher.battery(of: device) else { return nil }
            return Accessory(name: device.name ?? "Device", icon: BluetoothWatcher.icon(for: device), percent: percent)
        }
        if found != accessories { accessories = found }
    }

    private var runLoopSource: CFRunLoopSource?
    private var didInitialRead = false
    private var warnedLow = false

    init() { super.init(id: "battery", name: "Battery", icon: "battery.100", basePriority: 30) }

    override var hasTab: Bool { false }
    override var isLive: Bool {
        isFlashing || (hasBattery && !isPluggedIn && percent <= 10)
    }

    override func start() {
        read()
        refreshAccessories()
        NotificationCenter.default.addObserver(forName: .perchBluetoothChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAccessories() }
        }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAccessories() }
        }
        RunLoop.main.add(timer, forMode: .common)
        accessoryTimer = timer
        let context = Unmanaged.passUnretained(self).toOpaque()
        runLoopSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let module = Unmanaged<BatteryModule>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { module.read() }
        }, context)?.takeRetainedValue()
        if let runLoopSource { CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .defaultMode) }
    }

    private func read() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            hasBattery = false
            return
        }
        for source in list {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }

            let current = info[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = info[kIOPSMaxCapacityKey] as? Int ?? 100
            let plugged = info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let charging = info[kIOPSIsChargingKey] as? Bool ?? false
            let ttl = (charging ? info[kIOPSTimeToFullChargeKey] : info[kIOPSTimeToEmptyKey]) as? Int

            let pluggedChanged = didInitialRead && plugged != isPluggedIn
            let newPercent = max > 0 ? current * 100 / max : 0
            if didInitialRead, plugged, percent < 100, newPercent >= 100 {
                ToastModule.post(Toast(icon: "battery.100.bolt", tint: .green, title: "Fully charged",
                                       accessory: .battery(100), sparkle: true))
            }
            hasBattery = true
            percent = max > 0 ? current * 100 / max : 0
            isCharging = charging
            isPluggedIn = plugged
            minutesRemaining = (ttl ?? -1) > 0 ? ttl : nil

            if pluggedChanged {
                ToastModule.log(plugged ? "bolt.fill" : "battery.75", plugged ? "Charger connected" : "On battery", "\(max > 0 ? current * 100 / max : 0)%")
                if !ToastModule.isQuiet { flash(for: 3.5) }
            }
            if !plugged, percent <= 20, !warnedLow, didInitialRead {
                warnedLow = true
                ToastModule.log("exclamationmark.triangle.fill", "Low battery", "\(percent)%")
                flash(for: 5) // low battery shows even in Quiet mode
            }
            if plugged { warnedLow = false }
            didInitialRead = true
            return
        }
        hasBattery = false
    }

    var tint: Color {
        if isCharging || isPluggedIn { return .green }
        return percent <= 20 ? .red : .white
    }

    var statusText: String {
        if isPluggedIn && !isCharging && percent >= 99 { return "Fully charged" }
        guard let m = minutesRemaining else { return isCharging ? "Charging" : (isPluggedIn ? "Plugged in" : "On battery") }
        let time = m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
        return isCharging ? "\(time) until full" : "\(time) remaining"
    }

    override func compactLeading() -> AnyView {
        AnyView(BatteryCompactLeading(module: self))
    }

    override func compactTrailing() -> AnyView {
        AnyView(BatteryCompactTrailing(module: self))
    }
}

private struct BatteryCompactLeading: View {
    @ObservedObject var module: BatteryModule
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: module.isPluggedIn ? "bolt.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(module.tint)
            Text(module.isPluggedIn ? (module.isCharging ? "Charging" : "Plugged in") : (module.percent <= 20 ? "Low battery" : "On battery"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

private struct BatteryCompactTrailing: View {
    @ObservedObject var module: BatteryModule
    var body: some View {
        HStack(spacing: 6) {
            Text("\(module.percent)%")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(module.tint)
            BatteryGlyph(percent: module.percent, tint: module.tint)
        }
    }
}

struct BatteryGlyph: View {
    let percent: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3.5).strokeBorder(.white.opacity(0.4), lineWidth: 1)
                RoundedRectangle(cornerRadius: 2)
                    .fill(tint)
                    .frame(width: max(2, 18 * CGFloat(percent) / 100))
                    .padding(2)
            }
            .frame(width: 24, height: 12)
            RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.4)).frame(width: 1.5, height: 4)
        }
    }
}
