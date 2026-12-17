import SwiftUI

@MainActor
final class HomeModule: IslandModule {
    let battery: BatteryModule
    let media: MediaModule
    let focus: FocusModule
    let awake: AwakeModule
    let system: SystemMonitor

    init(battery: BatteryModule, media: MediaModule, focus: FocusModule, awake: AwakeModule, system: SystemMonitor) {
        self.battery = battery
        self.media = media
        self.focus = focus
        self.awake = awake
        self.system = system
        super.init(id: "home", name: "Home", icon: "house.fill", basePriority: 0)
    }

    override var isLive: Bool { false }
    override var isEnabled: Bool { true }
    override var expandedHeight: CGFloat { showsStrip ? 112 + HomeView.stripHeight + HomeView.stripGap : 112 }
    override var expandedWidth: CGFloat? {
        guard media.player == nil else { return nil }
        guard showsStats else { return 412 }
        return UserDefaults.standard.bool(forKey: Prefs.homeNetworkSpeed) ? nil : 470
    }

    var showsStats: Bool { Prefs.showsHomeStats }
    var showsStrip: Bool { showsStats || awake.isEnabled }

    override func start() { system.start() }
    override func tabVisibilityChanged() { system.setActive(isTabVisible && showsStats) }

    override func expanded() -> AnyView {
        AnyView(HomeView(battery: battery, media: media, focus: focus, awake: awake, system: system,
                         showsStats: showsStats, showsAwake: awake.isEnabled))
    }
}

private let homeRed = Color(red: 1.0, green: 0.27, blue: 0.33)

private struct HomeView: View {
    static let stripHeight: CGFloat = 24
    static let stripGap: CGFloat = 8

    @ObservedObject var battery: BatteryModule
    @ObservedObject var media: MediaModule
    @ObservedObject var focus: FocusModule
    let awake: AwakeModule
    let system: SystemMonitor
    let showsStats: Bool
    let showsAwake: Bool

    var body: some View {
        VStack(spacing: Self.stripGap) {
            cards.frame(height: 112)
            if showsStats || showsAwake {
                HStack(spacing: 8) {
                    if showsStats { SystemStrip(system: system) }
                    Spacer(minLength: 0)
                    if showsAwake { AwakeChip(awake: awake) }
                }
                .frame(height: Self.stripHeight)
            }
        }
    }

    private var cards: some View {
        HStack(spacing: 8) {
            ClockBlock()
                .frame(width: 140, alignment: .leading)
                .padding(.trailing, 12)
            if media.player != nil {
                NowPlayingCard(media: media)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                StatusCard(battery: battery, focus: focus, wide: false)
                    .frame(width: 86)
            } else {
                StatusCard(battery: battery, focus: focus, wide: true)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
        .animation(IslandView.morphSpring, value: media.player != nil)
    }
}

private struct Card<Content: View>: View {
    var action: (() -> Void)? = nil
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(.white.opacity(hovering && action != nil ? 0.11 : 0.07))
            )
            .contentShape(RoundedRectangle(cornerRadius: 16))
            .onTapGesture { action?() }
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

private struct ClockBlock: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 0) {
                Text(context.date, format: .dateTime.weekday(.wide))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(homeRed)
                    .textCase(.uppercase)
                Text(context.date, format: .dateTime.hour().minute())
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                Text(context.date, format: .dateTime.day().month(.wide))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .frame(maxHeight: .infinity)
        }
    }
}

private struct NowPlayingCard: View {
    @ObservedObject var media: MediaModule
    @EnvironmentObject var controller: IslandController

    var body: some View {
        Card(action: { withAnimation(IslandView.morphSpring) { controller.selectTab("media") } }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    MediaArtwork(module: media, size: 40, radius: 9)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(media.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(media.artist)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .lineLimit(1)
                }
                HStack(spacing: 0) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let fraction = media.duration > 0 ? media.currentPosition(at: context.date) / media.duration : 0
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.15))
                                Capsule().fill(media.tint).frame(width: geo.size.width * min(1, max(0, fraction)))
                            }
                        }
                        .frame(height: 3)
                    }
                    Spacer(minLength: 10)
                    HStack(spacing: 2) {
                        MiniButton(icon: "backward.fill") { media.send("previous track") }
                        MiniButton(icon: media.isPlaying ? "pause.fill" : "play.fill", prominent: true) {
                            media.togglePlayPause()
                        }
                        MiniButton(icon: "forward.fill") { media.send("next track") }
                    }
                }
            }
        }
    }
}

private struct StatusCard: View {
    @ObservedObject var battery: BatteryModule
    @ObservedObject var focus: FocusModule
    let wide: Bool

    var body: some View {
        Card(action: { focus.startPause() }) {
            Group {
                if wide {
                    HStack(spacing: 14) {
                        if battery.hasBattery { ring.frame(width: 52, height: 52) }
                        VStack(alignment: .leading, spacing: 7) {
                            if battery.hasBattery {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Battery \(battery.percent)%")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.white)
                                    Text(battery.statusText)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.white.opacity(0.5))
                                        .lineLimit(1)
                                }
                            }
                            focusChip(label: true)
                            ForEach(battery.accessories.prefix(1)) { accessory in
                                accessoryLabel(accessory, showName: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                } else {
                    VStack(spacing: 6) {
                        if battery.hasBattery { ring.frame(width: 44, height: 44) }
                        focusChip(label: false)
                        if let accessory = battery.accessories.first {
                            accessoryLabel(accessory, showName: false)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .help(focus.isRunning ? "Pause focus timer" : "Start focus timer")
    }

    private var ring: some View {
        ZStack {
            ProgressRing(progress: Double(battery.percent) / 100, tint: battery.tint, lineWidth: 4)
            VStack(spacing: 0) {
                if battery.isPluggedIn {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.green)
                }
                Text("\(battery.percent)")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
        }
    }

    private func accessoryLabel(_ accessory: BatteryModule.Accessory, showName: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: accessory.icon).font(.system(size: 9, weight: .semibold))
            if showName { Text(accessory.name).lineLimit(1) }
            Text("\(accessory.percent)%").monospacedDigit()
                .foregroundStyle(accessory.percent <= 20 ? .red : .white.opacity(0.8))
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.white.opacity(0.6))
        .help("\(accessory.name): \(accessory.percent)%")
    }

    private func focusChip(label: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 4) {
                Image(systemName: focus.isRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 8, weight: .bold))
                if label { Text("Focus").font(.system(size: 11, weight: .semibold)) }
                Text(focus.remaining(at: context.date).clock)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .foregroundStyle(focus.isRunning ? focus.tint : .white.opacity(0.6))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(.white.opacity(0.08)))
        }
    }
}

private struct SystemStrip: View {
    @ObservedObject var system: SystemMonitor
    @State private var hovering = false
    @AppStorage(Prefs.homeNetworkSpeed) private var showsNetwork = false
    @AppStorage(Prefs.homeDiskSpace) private var showsDisk = false
    @AppStorage(Prefs.homeCPU) private var showsCPU = true
    @AppStorage(Prefs.homeMemory) private var showsMemory = true

    var body: some View {
        HStack(spacing: 8) {
            if showsNetwork {
                stat(icon: "arrow.down", text: SystemMonitor.rate(system.download), tint: .cyan)
                stat(icon: "arrow.up", text: SystemMonitor.rate(system.upload), tint: .pink)
            }
            if showsCPU { meter("CPU", system.cpu) }
            if showsMemory { meter("RAM", system.memory) }
            if showsDisk { disk }
        }
        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(Capsule().fill(.white.opacity(hovering ? 0.11 : 0.07)))
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .onTapGesture { SystemMonitor.openActivityMonitor() }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help("System status · click to open Activity Monitor")
    }

    private var disk: some View {
        let low = (system.diskFree ?? .max) < 10_000_000_000
        return HStack(spacing: 4) {
            Image(systemName: "internaldrive").font(.system(size: 9, weight: .bold))
                .foregroundStyle(low ? .orange : .white.opacity(0.45))
            Text("\(SystemMonitor.size(system.diskFree)) free")
                .foregroundStyle(low ? .orange : .white.opacity(0.85))
        }
        .fixedSize()
    }

    private func stat(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 8.5, weight: .heavy)).foregroundStyle(tint)
            Text(text).foregroundStyle(.white.opacity(0.85))
        }
        .fixedSize()
    }

    private func meter(_ label: String, _ value: Double?) -> some View {
        let fraction = value ?? 0
        let tint: Color = fraction > 0.85 ? .orange : .white.opacity(0.75)
        return HStack(spacing: 4) {
            Text(label).foregroundStyle(.white.opacity(0.45))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                Capsule().fill(tint).frame(width: 20 * fraction)
            }
            .frame(width: 20, height: 4)
            Text(value.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
                .foregroundStyle(.white.opacity(0.85))
                .contentTransition(.numericText(value: fraction))
                .frame(minWidth: 26, alignment: .leading)
        }
        .fixedSize()
        .animation(.easeOut(duration: 0.4), value: fraction)
    }
}

private struct AwakeChip: View {
    @ObservedObject var awake: AwakeModule
    @State private var hovering = false

    var body: some View {
        Menu {
            if awake.isActive {
                Button("Turn Off") { awake.stop() }
                Divider()
            }
            ForEach(AwakeModule.durations, id: \.minutes) { option in
                Button(option.label) { awake.start(minutes: option.minutes) }
            }
        } label: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 4) {
                    Image(systemName: "cup.and.saucer.fill").font(.system(size: 9.5, weight: .semibold))
                    Text(label(at: context.date)).font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(awake.isActive ? .black : .white.opacity(0.7))
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                .background(Capsule().fill(awake.isActive ? AnyShapeStyle(awakeTint) : AnyShapeStyle(.white.opacity(hovering ? 0.13 : 0.07))))
                .contentShape(Capsule())
            }
        } primaryAction: {
            awake.toggle()
        }
        .plainMenu()
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering = $0 }
        .help(awake.isActive ? "Keeping your Mac awake · click to stop, hold for durations"
                             : "Keep your Mac awake · click to start, hold for durations")
    }

    private func label(at date: Date) -> String {
        guard awake.isActive else { return "Keep awake" }
        return awake.remaining(at: date).map { "Awake · \(AwakeModule.shortRemaining($0))" } ?? "Awake"
    }
}

private struct MiniButton: View {
    let icon: String
    var prominent = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: prominent ? 11 : 9, weight: .bold))
                .foregroundStyle(prominent ? .black : .white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(prominent ? .white : .white.opacity(hovering ? 0.18 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
