import AppKit
import SwiftUI

/// Island and widgets on the macOS lock screen.
///
/// Normal windows can't appear above the lock screen. SkyLight (the private
/// window-server framework) can create a "space" with an absolute level above
/// it; windows moved into that space render over the lock screen. Because the
/// space is above everything, the windows are ordered out whenever the Mac is
/// unlocked.
@MainActor
final class LockScreenController {
    private let media: MediaModule
    private let battery: BatteryModule
    private let calendar: CalendarModule
    private let focus: FocusModule
    private let state = LockScreenState()

    private var islandWindow: NSWindow?
    private var widgetWindow: NSWindow?
    private var hideWork: DispatchWorkItem?

    init(media: MediaModule, battery: BatteryModule, calendar: CalendarModule, focus: FocusModule) {
        self.media = media
        self.battery = battery
        self.calendar = calendar
        self.focus = focus

        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.locked() }
        }
        center.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.unlocked() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
    }

    private var isEnabled: Bool { UserDefaults.standard.bool(forKey: Prefs.lockScreenWidgets) }

    private func locked() {
        guard isEnabled, let space = LockScreenSpace.shared else { return }
        hideWork?.cancel()
        if islandWindow == nil {
            islandWindow = makeWindow(LockIslandView(state: state, media: media), space: space)
            widgetWindow = makeWindow(LockWidgetsView(state: state, media: media, battery: battery,
                                                      calendar: calendar, focus: focus), space: space)
        }
        layout()
        state.isLocked = true
        state.isVisible = false
        islandWindow?.orderFrontRegardless()
        widgetWindow?.orderFrontRegardless()
        DispatchQueue.main.async { self.state.isVisible = true } // animate in
    }

    /// Fade straight out: the regular island takes over with its own
    /// opening-padlock greeting in the same spot.
    private func unlocked() {
        guard islandWindow?.isVisible == true else { return }
        state.isLocked = false
        state.isVisible = false
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.state.isLocked else { return }
            self.islandWindow?.orderOut(nil)
            self.widgetWindow?.orderOut(nil)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func layout() {
        guard let screen = NSScreen.screens.first else { return }
        let f = screen.frame
        islandWindow?.setFrame(NSRect(x: f.midX - 180, y: f.maxY - 70, width: 360, height: 70), display: true)
        // Below the system clock, above the password field.
        let widgetSize = CGSize(width: 460, height: 230)
        widgetWindow?.setFrame(NSRect(x: f.midX - widgetSize.width / 2,
                                      y: f.maxY - f.height * 0.40 - widgetSize.height,
                                      width: widgetSize.width, height: widgetSize.height), display: true)
    }

    private func makeWindow(_ view: some View, space: LockScreenSpace) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = IslandHostingView(rootView: view.environment(\.colorScheme, .dark))
        space.adopt(window)
        return window
    }
}

final class LockScreenState: ObservableObject {
    @Published var isLocked = true
    @Published var isVisible = false
}

/// Wraps the private SkyLight calls. nil if they're missing on this macOS.
@MainActor
final class LockScreenSpace {
    static let shared = LockScreenSpace()

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SetAbsoluteLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    /// kSLSSpaceAbsoluteLevelNotificationCenterAtScreenLock: just above the lock screen.
    private static let aboveLockScreenLevel: Int32 = 400

    private let connection: Int32
    private let space: Int32
    private let addWindows: AddWindows

    private init?() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_LAZY),
              let mainConnection = dlsym(handle, "SLSMainConnectionID").map({ unsafeBitCast($0, to: MainConnection.self) }),
              let spaceCreate = dlsym(handle, "SLSSpaceCreate").map({ unsafeBitCast($0, to: SpaceCreate.self) }),
              let setLevel = dlsym(handle, "SLSSpaceSetAbsoluteLevel").map({ unsafeBitCast($0, to: SetAbsoluteLevel.self) }),
              let showSpaces = dlsym(handle, "SLSShowSpaces").map({ unsafeBitCast($0, to: ShowSpaces.self) }),
              let addWindows = dlsym(handle, "SLSSpaceAddWindowsAndRemoveFromSpaces").map({ unsafeBitCast($0, to: AddWindows.self) })
        else {
            NSLog("Perch: SkyLight lock screen APIs unavailable")
            return nil
        }
        connection = mainConnection()
        space = spaceCreate(connection, 1, 0)
        _ = setLevel(connection, space, Self.aboveLockScreenLevel)
        _ = showSpaces(connection, [space] as CFArray)
        self.addWindows = addWindows
    }

    func adopt(_ window: NSWindow) {
        _ = addWindows(connection, space, [window.windowNumber] as CFArray, 7)
    }
}

// MARK: Views

private var lockSpring: Animation { Motion.reduced ? Motion.fade : .spring(response: 0.45, dampingFraction: 0.78) }

/// The island at the top of the lock screen: padlock, plus a waveform while music plays.
private struct LockIslandView: View {
    @ObservedObject var state: LockScreenState
    @ObservedObject var media: MediaModule

    var body: some View {
        let playing = media.isPlaying
        let width: CGFloat = playing ? 250 : 170
        ZStack {
            IslandShape(topRadius: 6, bottomRadius: 17).fill(.black)
            HStack(spacing: 8) {
                Image(systemName: state.isLocked ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                if playing {
                    MediaArtwork(module: media, size: 16, radius: 4)
                        .transition(.scale.combined(with: .opacity))
                }
                Spacer()
                if playing {
                    EqualizerBars(isPlaying: true, tint: media.tint)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 20)
        }
        .frame(width: width, height: 34)
        .scaleEffect(state.isVisible || Motion.reduced ? 1 : 0.6, anchor: .top)
        .opacity(state.isVisible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(state.isVisible ? lockSpring : .easeIn(duration: 0.2), value: state.isVisible)
        .animation(lockSpring, value: state.isLocked)
        .animation(lockSpring, value: playing)
    }
}

/// Widgets under the lock screen clock: Now Playing with controls, and chips
/// for battery, next meeting and a running focus timer.
private struct LockWidgetsView: View {
    @ObservedObject var state: LockScreenState
    @ObservedObject var media: MediaModule
    @ObservedObject var battery: BatteryModule
    @ObservedObject var calendar: CalendarModule
    @ObservedObject var focus: FocusModule

    var body: some View {
        VStack(spacing: 12) {
            if media.player != nil {
                HStack(spacing: 14) {
                    MediaArtwork(module: media, size: 64, radius: 13)
                    VStack(alignment: .leading, spacing: 5) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(media.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Text(media.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                        }
                        SeekBar(module: media)
                    }
                    HStack(spacing: 6) {
                        IslandButton(icon: "backward.fill", size: 11) { media.send("previous track") }
                        IslandButton(icon: media.isPlaying ? "pause.fill" : "play.fill", size: 14, prominent: true) {
                            media.togglePlayPause()
                        }
                        IslandButton(icon: "forward.fill", size: 11) { media.send("next track") }
                    }
                }
                .foregroundStyle(.white)
                .padding(16)
                .background(card)
            }

            HStack(spacing: 8) {
                if battery.hasBattery {
                    Chip {
                        BatteryGlyph(percent: battery.percent, tint: battery.tint)
                        Text("\(battery.percent)%").monospacedDigit()
                    }
                }
                if let event = calendar.upcomingEvent ?? calendar.currentEvent {
                    Chip {
                        Circle().fill(Color(cgColor: event.calendar.cgColor)).frame(width: 7, height: 7)
                        Text(event.title ?? "Event").lineLimit(1)
                        Text(CalendarModule.relative(event.startDate, now: calendar.tick)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                if focus.isRunning {
                    Chip {
                        Image(systemName: "timer").foregroundStyle(focus.tint)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(focus.remaining(at: context.date).clock).monospacedDigit()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .scaleEffect(state.isVisible || Motion.reduced ? 1 : 0.92)
        .opacity(state.isVisible && state.isLocked ? 1 : 0)
        .animation(lockSpring, value: state.isVisible)
        .animation(.easeOut(duration: 0.25), value: state.isLocked)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 24)
            .fill(.black.opacity(0.38))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.08)))
    }
}

private struct Chip<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(.black.opacity(0.38)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
    }
}
