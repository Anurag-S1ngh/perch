import AppKit
import ApplicationServices

@MainActor
final class VisibilityWatcher: ObservableObject {
    @Published private(set) var hiddenReason: String?
    @Published private(set) var menusMaxX: CGFloat?

    private var timer: Timer?
    private var menuCache: [pid_t: CGFloat] = [:]

    private typealias WatcherPresent = @convention(c) () -> Bool
    private let screenWatcherPresent: WatcherPresent? = {
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_LAZY)
        return dlsym(handle, "SLSIsScreenWatcherPresent").map { unsafeBitCast($0, to: WatcherPresent.self) }
    }()

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private let copyManagedDisplaySpaces: (() -> [[String: Any]]?)? = {
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_LAZY)
        guard let connection = dlsym(handle, "SLSMainConnectionID").map({ unsafeBitCast($0, to: MainConnection.self) }),
              let copy = dlsym(handle, "SLSCopyManagedDisplaySpaces").map({ unsafeBitCast($0, to: CopySpaces.self) })
        else { return nil }
        return { copy(connection())?.takeRetainedValue() as? [[String: Any]] }
    }()

    private static let fullScreenSpaceType = 4

    private static let presentationApps: Set<String> = ["com.apple.iWork.Keynote", "com.microsoft.Powerpoint"]
    private static let mediaApps: Set<String> = [
        "com.apple.QuickTimePlayerX", "com.colliderli.iina", "org.videolan.vlc", "com.firecore.infuse",
        "com.apple.TV", "com.apple.Photos",
    ]
    private static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox",
        "com.brave.Browser", "com.microsoft.edgemac", "net.imput.helium", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.menuCache.removeAll()
                    self?.evaluate()
                }
            }
        }
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        evaluate()
    }

    func snooze(for seconds: TimeInterval) {
        UserDefaults.standard.set(Date().addingTimeInterval(seconds), forKey: Prefs.snoozedUntil)
        evaluate()
    }

    func unsnooze() {
        UserDefaults.standard.removeObject(forKey: Prefs.snoozedUntil)
        evaluate()
    }

    var snoozedUntil: Date? {
        guard let date = UserDefaults.standard.object(forKey: Prefs.snoozedUntil) as? Date, date > Date() else { return nil }
        return date
    }

    func evaluate() {
        let defaults = UserDefaults.standard
        var reason: String?
        if let until = snoozedUntil {
            reason = "Hidden until \(until.formatted(date: .omitted, time: .shortened))"
        } else if defaults.bool(forKey: Prefs.hideScreenSharing), screenWatcherPresent?() == true {
            reason = "Screen is being shared or recorded"
        } else if defaults.bool(forKey: Prefs.hideFullscreenMedia), frontmostIsFullScreenMedia() {
            reason = "Full-screen video or presentation"
        }
        if reason != hiddenReason { hiddenReason = reason }

        let menus = defaults.bool(forKey: Prefs.shrinkForMenus) ? frontmostMenusMaxX() : nil
        if menus != menusMaxX { menusMaxX = menus }
    }

    private func frontmostIsFullScreenMedia() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier,
              let screen = NSScreen.screens.first else { return false }
        if Self.presentationApps.contains(id) {
            return appCoversScreen(app, screen: screen) || mainDisplayIsInFullScreenSpace(screen) == true
        }
        guard Self.mediaApps.contains(id) || Self.browsers.contains(id) else { return false }
        if let fullScreen = mainDisplayIsInFullScreenSpace(screen) { return fullScreen }
        return appCoversScreen(app, screen: screen)
    }

    private func mainDisplayIsInFullScreenSpace(_ screen: NSScreen) -> Bool? {
        guard let displays = copyManagedDisplaySpaces?(), !displays.isEmpty else { return nil }
        var uuid: String?
        if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
           let cfUUID = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() {
            uuid = CFUUIDCreateString(nil, cfUUID) as String?
        }
        let display = displays.first { ($0["Display Identifier"] as? String) == uuid }
            ?? displays.first { ($0["Display Identifier"] as? String) == "Main" }
            ?? displays[0]
        guard let current = display["Current Space"] as? [String: Any],
              let type = current["type"] as? Int else { return nil }
        return type == Self.fullScreenSpaceType
    }

    private func appCoversScreen(_ app: NSRunningApplication, screen: NSScreen) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let size = screen.frame.size
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let w = (bounds["Width"] as? NSNumber)?.doubleValue,
                  let h = (bounds["Height"] as? NSNumber)?.doubleValue else { return false }
            return w >= size.width - 1 && h >= size.height - 1
        }
    }

    private func frontmostMenusMaxX() -> CGFloat? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        if let cached = menuCache[app.processIdentifier] { return cached > 0 ? cached : nil }
        menuCache[app.processIdentifier] = 0

        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.2)
        var menuBar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXMenuBarAttribute as CFString, &menuBar) == .success,
              let bar = menuBar else { return nil }
        let barElement = bar as! AXUIElement
        AXUIElementSetMessagingTimeout(barElement, 0.2)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barElement, kAXChildrenAttribute as CFString, &children) == .success,
              let items = children as? [AXUIElement] else { return nil }

        var maxX: CGFloat = 0
        for item in items {
            var posValue: CFTypeRef?, sizeValue: CFTypeRef?
            var pos = CGPoint.zero, size = CGSize.zero
            if AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &posValue) == .success,
               AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &sizeValue) == .success {
                AXValueGetValue(posValue as! AXValue, .cgPoint, &pos)
                AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
                maxX = max(maxX, pos.x + size.width)
            }
        }
        guard maxX > 0 else { return nil }
        menuCache[app.processIdentifier] = maxX
        return maxX
    }
}
