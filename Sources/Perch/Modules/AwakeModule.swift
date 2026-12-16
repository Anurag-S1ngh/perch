import SwiftUI
import IOKit.pwr_mgt

@MainActor
final class AwakeModule: IslandModule {
    static let durations: [(minutes: Int, label: String)] = [
        (15, "For 15 Minutes"),
        (30, "For 30 Minutes"),
        (60, "For 1 Hour"),
        (120, "For 2 Hours"),
        (0, "Until Turned Off"),
    ]

    @Published private(set) var isActive = false
    @Published private(set) var endDate: Date?
    @Published private(set) var lastEvent: String?

    private let battery: BatteryModule
    private var assertionID: IOPMAssertionID = 0
    private var ticker: Timer?

    init(battery: BatteryModule) {
        self.battery = battery
        super.init(id: "awake", name: "Keep Awake", icon: "cup.and.saucer.fill", basePriority: 15)
    }

    override var hasTab: Bool { false }
    override var showsIndicator: Bool { isActive }
    override var compactWidth: CGFloat? { 290 }
    override var notchWing: CGFloat { 130 }

    func remaining(at date: Date) -> TimeInterval? {
        endDate.map { max(0, $0.timeIntervalSince(date)) }
    }

    func toggle() {
        if isActive { stop() } else { start(minutes: 0) }
    }

    func start(minutes: Int) {
        releaseAssertion()
        let keepDisplay = UserDefaults.standard.bool(forKey: Prefs.awakeDisplay)
        let type = keepDisplay ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Perch Keep Awake" as CFString, &id)
        guard result == kIOReturnSuccess else {
            ToastModule.post(Toast(icon: "exclamationmark.triangle.fill", tint: .orange,
                                   title: "Couldn't keep the Mac awake"))
            return
        }
        assertionID = id
        isActive = true
        endDate = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
        startTicker()
        lastEvent = "on"
        flash(for: 2.5)
    }

    func stop(reason: String? = nil) {
        guard isActive else { return }
        releaseAssertion()
        isActive = false
        endDate = nil
        stopTicker()
        lastEvent = reason ?? "off"
        if let reason {
            ToastModule.log("cup.and.saucer", "Keep Awake ended", reason)
            if !ToastModule.isQuiet { flash(for: 3) }
        } else {
            flash(for: 2)
        }
    }

    private func releaseAssertion() {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
    }

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        if let endDate, endDate <= Date() {
            stop(reason: "Time's up")
        } else if UserDefaults.standard.bool(forKey: Prefs.awakeLowBatteryStop),
                  battery.hasBattery, !battery.isPluggedIn, battery.percent <= 10 {
            stop(reason: "Low battery")
        }
    }

    static func shortRemaining(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded(.up))
        if minutes >= 60 { return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m" }
        return "\(max(1, minutes))m"
    }

    override func compactLeading() -> AnyView { AnyView(AwakeCompactLeading(module: self)) }
    override func compactTrailing() -> AnyView { AnyView(AwakeCompactTrailing(module: self)) }
    override func compactBubble() -> AnyView { AnyView(AwakeBubble()) }
}

let awakeTint = Color(red: 0.95, green: 0.68, blue: 0.35)

private struct AwakeCompactLeading: View {
    @ObservedObject var module: AwakeModule

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: module.isActive ? "cup.and.saucer.fill" : "moon.zzz.fill")
                .foregroundStyle(module.isActive ? awakeTint : .white.opacity(0.6))
                .symbolEffect(.bounce, value: module.isActive)
            Text(module.isActive ? "Keeping awake" : "Keep Awake off")
                .foregroundStyle(.white)
        }
        .font(.system(size: 12, weight: .semibold))
    }
}

private struct AwakeCompactTrailing: View {
    @ObservedObject var module: AwakeModule

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Group {
                if module.isActive {
                    Text(module.remaining(at: context.date).map(AwakeModule.shortRemaining) ?? "∞")
                } else if let event = module.lastEvent, event != "off" {
                    Text(event)
                }
            }
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.7))
        }
    }
}

private struct AwakeBubble: View {
    var body: some View {
        Image(systemName: "cup.and.saucer.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(awakeTint)
    }
}
