import SwiftUI
import EventKit
import CoreBluetooth
import ApplicationServices

// MARK: Permission status

enum PermissionState: Equatable {
    case granted
    case notAsked
    case denied
    case unavailable(String)

    var label: String {
        switch self {
        case .granted: return "Allowed"
        case .notAsked: return "Not set up"
        case .denied: return "Denied"
        case .unavailable(let why): return why
        }
    }

    var color: Color {
        switch self {
        case .granted: return .green
        case .notAsked: return .secondary
        case .denied: return .orange
        case .unavailable: return .secondary
        }
    }
}

/// One place that knows how to check and request each permission Perch uses.
@MainActor
enum Permissions {
    static var calendar: PermissionState {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    static var bluetooth: PermissionState {
        switch CBManager.authorization {
        case .allowedAlways: return .granted
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    static var accessibility: PermissionState { AXIsProcessTrusted() ? .granted : .notAsked }

    static let mediaApps: [(name: String, bundleID: String)] = [
        ("Spotify", "com.spotify.client"), ("Music", "com.apple.Music"),
    ]

    /// Automation (Apple Events) permission for Spotify / Music. macOS can only
    /// check this while the app is running.
    nonisolated static func automation(_ bundleID: String, ask: Bool = false) -> PermissionState {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
            return .unavailable("Open it first")
        }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .notAsked }
        switch AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        default: return .notAsked // errAEEventWouldRequireUserConsent
        }
    }

    static func openPrivacyPane(_ anchor: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
    }
}

// MARK: Views

/// Rows for every permission, with live status and an action button.
/// Used in the welcome window and in Settings.
struct PermissionsList: View {
    let calendarModule: CalendarModule?

    var body: some View {
        // Re-check every second so statuses update as soon as you answer a prompt.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 10) {
                PermissionRow(icon: "calendar", tint: .red, title: "Calendar",
                              detail: "Meeting alerts in the island, the Calendar tab and lock screen.",
                              state: Permissions.calendar) {
                    if Permissions.calendar == .denied {
                        Permissions.openPrivacyPane("Privacy_Calendars")
                    } else {
                        Task { await calendarModule?.requestAccess() }
                    }
                }
                ForEach(Permissions.mediaApps, id: \.bundleID) { app in
                    let state = Permissions.automation(app.bundleID)
                    PermissionRow(icon: app.name == "Spotify" ? "music.note.list" : "music.note", tint: .pink,
                                  title: "Control \(app.name)",
                                  detail: "Track info, artwork and play/skip/seek in Now Playing.",
                                  state: state) {
                        if state == .denied {
                            Permissions.openPrivacyPane("Privacy_Automation")
                        } else {
                            // Asking blocks until answered, so do it off the main thread.
                            DispatchQueue.global().async { _ = Permissions.automation(app.bundleID, ask: true) }
                        }
                    }
                }
                PermissionRow(icon: "dot.radiowaves.left.and.right", tint: .blue, title: "Bluetooth",
                              detail: "AirPods and other devices connecting, with battery level.",
                              state: Permissions.bluetooth) {
                    if Permissions.bluetooth == .denied {
                        Permissions.openPrivacyPane("Privacy_Bluetooth")
                    } else {
                        UserDefaults.standard.set(true, forKey: Prefs.notifyBluetooth)
                        NotificationCenter.default.post(name: .perchEnableBluetooth, object: nil)
                    }
                }
                PermissionRow(icon: "accessibility", tint: .purple, title: "Accessibility",
                              detail: "Hide macOS's volume/brightness indicator, and send selected text to Ask AI.",
                              state: Permissions.accessibility) {
                    NotificationCenter.default.post(name: .perchRequestAccessibility, object: nil)
                    Permissions.openPrivacyPane("Privacy_Accessibility")
                }
            }
        }
    }
}

private struct PermissionRow: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    let state: PermissionState
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9).fill(tint.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch state {
            case .granted:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.green)
            case .unavailable(let why):
                Text(why).font(.system(size: 11)).foregroundStyle(.secondary)
            case .denied:
                Button("Open Settings", action: action).controlSize(.small)
            case .notAsked:
                Button("Allow", action: action).controlSize(.small).buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct WelcomeView: View {
    let calendarModule: CalendarModule
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Capsule()
                    .fill(.black)
                    .frame(width: 64, height: 24)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Perch").font(.system(size: 22, weight: .bold))
                    Text("A floating island for your Mac's menu bar.").foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("HOW IT WORKS").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                Tip(icon: "cursorarrow", text: "Hover the pill to open it. Swipe down/up with two fingers to open/close, left/right to skip songs or switch tabs.")
                Tip(icon: "keyboard", text: "⌥⇧Space opens the island from anywhere: ← → or 1–7 switch tabs, Space plays/pauses, Esc closes.")
                Tip(icon: "sparkles", text: "⌥Space asks AI. Select text first to ask about it, or attach your clipboard.")
                Tip(icon: "capsule", text: "Click the capsule in the menu bar to show/hide extra icons; right-click it for settings.")
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("PERMISSIONS").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                PermissionsList(calendarModule: calendarModule)
                Text("All optional: features that need a permission stay off until you allow it. You can come back here from the menu bar: right-click the capsule → Welcome & Permissions.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

private struct Tip: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .frame(width: 18)
                .foregroundStyle(.secondary)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

@MainActor
final class WelcomeWindowController {
    private let calendar: CalendarModule
    private var window: NSWindow?

    init(calendar: CalendarModule) { self.calendar = calendar }

    func show() {
        if window == nil {
            let view = WelcomeView(calendarModule: calendar) { [weak self] in
                UserDefaults.standard.set(true, forKey: Prefs.onboardingDone)
                self?.window?.close()
            }
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Welcome to Perch"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            // Open on the Space you're in, even over a full-screen app.
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            w.level = .floating
            // Closing with the red button counts as "seen" too; otherwise the
            // welcome window would pop up again on every launch.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                UserDefaults.standard.set(true, forKey: Prefs.onboardingDone)
            }
            window = w
        }
        NSApp.activate()
        if let window {
            // Size to the SwiftUI content first, then centre on the current screen.
            if let size = window.contentViewController?.view.fittingSize, size.width > 0 {
                window.setContentSize(size)
            }
            if let screen = NSScreen.main ?? NSScreen.screens.first {
                let area = screen.visibleFrame
                window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2,
                                              y: area.midY - window.frame.height / 2))
            }
            window.makeKeyAndOrderFront(nil)
        }
    }
}
