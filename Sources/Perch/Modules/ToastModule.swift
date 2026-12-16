import SwiftUI
import IOBluetooth
import CoreBluetooth

extension Notification.Name {
    static let perchEnableBluetooth = Notification.Name("perchEnableBluetooth")
    static let perchBluetoothChanged = Notification.Name("perchBluetoothChanged")
}

/// A short-lived island notification.
struct Toast: Identifiable {
    enum Accessory {
        case none
        case text(String)
        case battery(Int)
    }

    let id = UUID()
    var icon: String
    var tint: Color
    var title: String
    var subtitle: String?
    var accessory: Accessory = .none
    var duration: Double = 3
    /// Celebratory sparkle burst behind the icon.
    var sparkle = false
    /// Animate a closed padlock opening.
    var unlock = false
    /// Quick acknowledgements: dropped if they can't show within a moment,
    /// so they never appear stale (e.g. after the island closes).
    var ephemeral = false
    let postedAt = Date()

    /// Short "done" confirmation in the pill.
    static func ack(_ icon: String, _ title: String, tint: Color = .white) -> Toast {
        Toast(icon: icon, tint: tint, title: title, duration: 1.3, ephemeral: true)
    }
}

/// Shows system events in the island, one at a time:
/// Bluetooth devices (with AirPods battery), unlock greeting, Low Power Mode,
/// and anything other modules post (full charge, etc.).
@MainActor
final class ToastModule: IslandModule {
    private static weak var shared: ToastModule?

    /// Post from anywhere; ignored if notifications are turned off.
    static func post(_ toast: Toast) { shared?.enqueue(toast) }

    /// Record something in Recent without showing it in the pill.
    static func log(_ icon: String, _ title: String, _ subtitle: String? = nil, tint: Color = .white) {
        shared?.remember(Toast(icon: icon, tint: tint, title: title, subtitle: subtitle))
    }

    /// Quiet mode: notifications go to Recent silently (manual, or synced with
    /// macOS Focus through Shortcuts → perch://quiet/on|off).
    static var isQuiet: Bool { UserDefaults.standard.bool(forKey: Prefs.quietMode) }

    struct Recent: Identifiable {
        let id = UUID()
        let icon: String
        let title: String
        let subtitle: String?
        let date: Date
    }

    @Published private(set) var current: Toast?
    /// Last 25 notifications, newest first (this session).
    @Published private(set) var recent: [Recent] = []
    @Published private(set) var lastSeen = Date()

    var unseenCount: Int { recent.filter { $0.date > lastSeen }.count }
    func markSeen() { lastSeen = Date() }
    func clearRecent() { recent.removeAll() }

    private func remember(_ toast: Toast) {
        guard !toast.ephemeral else { return } // quick acks aren't worth keeping
        recent.insert(Recent(icon: toast.icon, title: toast.title, subtitle: toast.subtitle ?? accessoryText(toast), date: Date()), at: 0)
        if recent.count > 25 { recent.removeLast(recent.count - 25) }
    }

    private func accessoryText(_ toast: Toast) -> String? {
        switch toast.accessory {
        case .text(let text): return text
        case .battery(let percent): return "\(percent)%"
        case .none: return nil
        }
    }
    private var queue: [Toast] = []
    private var bluetooth: BluetoothWatcher?

    init() {
        super.init(id: "toasts", name: "Notifications", icon: "bell.badge.fill", basePriority: 200)
        Self.shared = self
    }

    override var hasTab: Bool { false }
    override var isLive: Bool { current != nil }
    override var compactHeight: CGFloat? { current?.subtitle == nil ? nil : 46 }
    override var compactWidth: CGFloat? { 360 }

    override func start() {
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            let on = ProcessInfo.processInfo.isLowPowerModeEnabled
            MainActor.assumeIsolated {
                guard UserDefaults.standard.bool(forKey: Prefs.notifyLowPower) else { return }
                ToastModule.post(Toast(icon: on ? "bolt.badge.automatic.fill" : "bolt.fill", tint: .yellow,
                                       title: "Low Power Mode", accessory: .text(on ? "On" : "Off")))
            }
        }

        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard UserDefaults.standard.bool(forKey: Prefs.notifyUnlock) else { return }
                ToastModule.post(Toast(icon: "lock.fill", tint: .white, title: Self.greeting(),
                                       duration: 2.2, unlock: true))
            }
        }

        // Only start Bluetooth watching if permission was already granted: the
        // permission prompt blocks the app until answered, so it must come from
        // the user turning the setting on, never from launch.
        if UserDefaults.standard.bool(forKey: Prefs.notifyBluetooth), CBManager.authorization == .allowedAlways {
            bluetooth = BluetoothWatcher()
        }
        NotificationCenter.default.addObserver(forName: .perchEnableBluetooth, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.bluetooth == nil else { return }
                self.bluetooth = BluetoothWatcher() // asks for permission if needed
            }
        }
    }

    static var bluetoothStatus: String {
        switch CBManager.authorization {
        case .allowedAlways: return "Allowed"
        case .denied, .restricted: return "Denied: turn on Perch in Privacy & Security › Bluetooth"
        default: return "Not asked yet"
        }
    }

    private func enqueue(_ toast: Toast) {
        guard isEnabled else { return }
        remember(toast)
        // Quiet mode keeps the pill still; acknowledgements of your own actions still show.
        if Self.isQuiet, !toast.ephemeral { return }
        queue.append(toast)
        if !isCycling { showNext() }
    }

    /// True from the first toast until the queue drains, including the pause
    /// between toasts (`current` is nil then, so it can't be used to check).
    /// Without this, a toast arriving in that pause started a second display
    /// loop and the two loops cut each other's toasts short.
    private var isCycling = false

    private func showNext() {
        queue.removeAll { $0.ephemeral && Date().timeIntervalSince($0.postedAt) > 2 }
        guard !queue.isEmpty else {
            isCycling = false
            return
        }
        isCycling = true
        let toast = queue.removeFirst()
        current = toast
        Task {
            try? await Task.sleep(for: .seconds(toast.duration))
            current = nil
            try? await Task.sleep(for: .milliseconds(350)) // let the island settle between toasts
            showNext()
        }
    }

    static func greeting(now: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<22: return "Good evening"
        default: return "Welcome back"
        }
    }

    override func compactLeading() -> AnyView {
        AnyView(ToastView(module: self))
    }
}

private struct ToastView: View {
    @ObservedObject var module: ToastModule

    var body: some View {
        if let toast = module.current {
            HStack(spacing: 10) {
                ZStack {
                    if toast.sparkle { SparkleBurst(tint: toast.tint).frame(width: 44, height: 44) }
                    if toast.unlock {
                        UnlockGlyph()
                    } else {
                        Image(systemName: toast.icon)
                            .font(.system(size: toast.subtitle == nil ? 12 : 15, weight: .semibold))
                            .foregroundStyle(toast.tint)
                            .symbolEffect(.bounce, value: toast.id)
                    }
                }
                .frame(width: toast.subtitle == nil ? 16 : 30, height: toast.subtitle == nil ? 16 : 30)
                .background {
                    if toast.subtitle != nil { Circle().fill(toast.tint.opacity(0.18)) }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(toast.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let subtitle = toast.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                accessory(toast.accessory)
            }
            .id(toast.id)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func accessory(_ accessory: Toast.Accessory) -> some View {
        switch accessory {
        case .none:
            EmptyView()
        case .text(let text):
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
        case .battery(let percent):
            HStack(spacing: 5) {
                Text("\(percent)%")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(percent <= 20 ? .red : .green)
                BatteryGlyph(percent: percent, tint: percent <= 20 ? .red : .green)
            }
        }
    }
}

/// Padlock that springs open, for the unlock greeting.
private struct UnlockGlyph: View {
    @State private var open = false

    var body: some View {
        Image(systemName: open ? "lock.open.fill" : "lock.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .contentTransition(.symbolEffect(.replace))
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { open = true }
                }
            }
    }
}

/// A one-shot burst of small sparks, used for celebrations.
struct SparkleBurst: View {
    var tint: Color = .yellow
    @State private var start = Date()

    var body: some View {
        if Motion.reduced {
            Color.clear // no particle burst with Reduce Motion
        } else {
            burst
        }
    }

    private var burst: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSince(start)
            Canvas { gc, size in
                let progress = min(1, t / 0.9)
                guard progress < 1 else { return }
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let eased = 1 - pow(1 - progress, 3)
                for i in 0..<12 {
                    let angle = Double(i) / 12 * .pi * 2 + 0.3
                    let distance = (size.width / 2) * eased
                    let p = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
                    let r = 1.8 * (1 - progress) + 0.4
                    let colors: [Color] = [tint, .white, .yellow, .pink]
                    gc.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                            with: .color(colors[i % colors.count].opacity(1 - progress)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Posts a toast when Bluetooth devices connect or disconnect.
/// AirPods battery levels come from IOBluetooth properties that exist on
/// recent macOS but aren't public, so they're read defensively.
final class BluetoothWatcher: NSObject {
    private var connectNotification: IOBluetoothUserNotification?
    private let startedAt = Date()

    override init() {
        super.init()
        connectNotification = IOBluetoothDevice.register(forConnectNotifications: self,
                                                         selector: #selector(deviceConnected(_:device:)))
    }

    @objc private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        device.register(forDisconnectNotification: self, selector: #selector(deviceDisconnected(_:device:)))
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            NotificationCenter.default.post(name: .perchBluetoothChanged, object: nil)
        }
        // Registering reports devices that were already connected; skip those.
        guard Date().timeIntervalSince(startedAt) > 3 else { return }
        // Battery levels arrive a moment after the connection.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let toast = Toast(icon: Self.icon(for: device), tint: .blue,
                              title: device.name ?? "Bluetooth device", subtitle: "Connected",
                              accessory: Self.battery(of: device).map { .battery($0) } ?? .none)
            MainActor.assumeIsolated { ToastModule.post(toast) }
        }
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .perchBluetoothChanged, object: nil) }
        let toast = Toast(icon: Self.icon(for: device), tint: .gray,
                          title: device.name ?? "Bluetooth device", subtitle: "Disconnected")
        DispatchQueue.main.async { MainActor.assumeIsolated { ToastModule.post(toast) } }
    }

    static func battery(of device: IOBluetoothDevice) -> Int? {
        func read(_ key: String) -> Int? {
            guard device.responds(to: NSSelectorFromString(key)),
                  let value = device.value(forKey: key) as? Int, value > 0 else { return nil }
            return value
        }
        if let single = read("batteryPercentSingle") { return single }
        let buds = [read("batteryPercentLeft"), read("batteryPercentRight")].compactMap { $0 }
        return buds.min() ?? read("batteryPercentCombined")
    }

    static func icon(for device: IOBluetoothDevice) -> String {
        let name = (device.name ?? "").lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        if name.contains("beats") { return "beats.headphones" }
        if name.contains("keyboard") { return "keyboard.fill" }
        if name.contains("mouse") { return "magicmouse.fill" }
        if name.contains("trackpad") { return "rectangle.and.hand.point.up.left.fill" }
        if device.deviceClassMajor == UInt32(kBluetoothDeviceClassMajorAudio) { return "headphones" }
        return "dot.radiowaves.left.and.right"
    }
}
