import AppKit
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let registry = ModuleRegistry()
    private var controller: IslandController!
    private var statusItem: NSStatusItem!
    private var settings: SettingsWindowController!
    private var aiHotKey: HotKey?
    private var islandHotKey: HotKey?
    private var welcome: WelcomeWindowController!
    private var hider: MenuBarHider!
    private var hudReplacer: SystemHUDReplacer!
    private var lockScreen: LockScreenController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()

        let battery = BatteryModule()
        let calendar = CalendarModule()
        let media = MediaModule()
        let focus = FocusModule()
        let hud = HUDModule(media: media)
        let modules: [IslandModule] = [
            HomeModule(battery: battery, media: media, focus: focus),
            media,
            focus,
            calendar,
            ShelfModule(),
            DevModule(),
            AIModule(),
            battery,
            ToastModule(),
            hud,
        ]
        modules.forEach(registry.register)

        hudReplacer = SystemHUDReplacer(hud: hud)
        lockScreen = LockScreenController(media: media, battery: battery, calendar: calendar, focus: focus)
        NotificationCenter.default.addObserver(forName: .perchRequestAccessibility, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hudReplacer.requestPermission() }
        }

        controller = IslandController(registry: registry)
        controller.show()

        settings = SettingsWindowController(modules: modules.filter { $0.id != "home" }.map {
            SettingsView.ModuleInfo(id: $0.id, name: $0.name, icon: $0.icon)
        })
        setUpStatusItem()

        aiHotKey = HotKey(keyCode: kVK_Space, modifiers: optionKey, id: 1) { [weak self] in
            MainActor.assumeIsolated { self?.controller.toggleAI() }
        }
        if aiHotKey == nil { NSLog("Perch: ⌥Space is taken by another app; AI shortcut disabled") }
        islandHotKey = HotKey(keyCode: kVK_Space, modifiers: optionKey | shiftKey, id: 2) { [weak self] in
            MainActor.assumeIsolated { self?.controller.toggleKeyboard() }
        }
        if islandHotKey == nil { NSLog("Perch: ⌥⇧Space is taken by another app; island shortcut disabled") }

        NotificationCenter.default.addObserver(forName: .perchOpenSettings, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.controller.collapse()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.settings.show() }
            }
        }

        // Seed with whatever is frontmost now, so the first link after launch
        // can also hand focus back.
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastOtherApp = front
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier { self?.lastOtherApp = app }
            }
        }

        welcome = WelcomeWindowController(calendar: calendar)
        NotificationCenter.default.addObserver(forName: .perchOpenWelcome, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.welcome.show() }
        }
        if !UserDefaults.standard.bool(forKey: Prefs.onboardingDone) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.welcome.show() }
        }

        // Links that arrived while launching.
        if !pendingURLs.isEmpty {
            let urls = pendingURLs
            pendingURLs.removeAll()
            application(NSApp, open: urls)
        }
    }

    private var pendingURLs: [URL] = []

    private func setUpStatusItem() {
        MenuBarHider.seedDefaultPositions()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "perch.main"
        statusItem.button?.image = MenuBarHider.toggleImage(collapsed: true)
        statusItem.button?.toolTip = "Click: show/hide menu bar icons · Right-click: Perch menu"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // Created after Perch's icon so it lands just to its left.
        hider = MenuBarHider(toggleItem: statusItem)

        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let hider = self?.hider else { return }
                if hider.isEnabled == hider.isDividerVisible { return }
                hider.applyEnabled()
            }
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        if hider.isEnabled {
            menu.addItem(withTitle: hider.isCollapsed ? "Show Hidden Icons" : "Hide Icons",
                         action: #selector(toggleIcons), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        let open = menu.addItem(withTitle: "Open Island", action: #selector(openIsland), keyEquivalent: " ")
        open.keyEquivalentModifierMask = [.option, .shift]
        open.target = self
        let ask = menu.addItem(withTitle: "Ask AI", action: #selector(askAI), keyEquivalent: " ")
        ask.keyEquivalentModifierMask = [.option]
        ask.target = self
        menu.addItem(.separator())
        let quiet = menu.addItem(withTitle: "Quiet Mode", action: #selector(toggleQuiet), keyEquivalent: "")
        quiet.target = self
        quiet.state = ToastModule.isQuiet ? .on : .off
        if let until = controller.visibility.snoozedUntil {
            menu.addItem(withTitle: "Show Island (hidden until \(until.formatted(date: .omitted, time: .shortened)))",
                         action: #selector(showIsland), keyEquivalent: "").target = self
        } else {
            menu.addItem(withTitle: "Hide Island for 1 Hour", action: #selector(hideForHour), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Welcome & Permissions…", action: #selector(openWelcome), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Perch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    /// Left-click toggles hidden icons; right-click (or ⌃/⌥-click) opens the menu.
    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
            || event?.modifierFlags.contains(.option) == true
            || !hider.isEnabled
        if wantsMenu {
            statusItem.menu = makeMenu()
            statusItem.button?.performClick(nil)
            statusItem.menu = nil // so the next left-click toggles again
        } else {
            hider.toggle()
        }
    }

    @objc private func toggleIcons() { hider.toggle() }
    /// perch:// links, e.g. from Shortcuts automations tied to macOS Focus:
    ///   perch://quiet/on · perch://quiet/off · perch://quiet/toggle
    ///   perch://hide?minutes=60 · perch://show
    func application(_ application: NSApplication, open urls: [URL]) {
        // A link that launches Perch can arrive before applicationDidFinishLaunching
        // has built the controller and windows; queue it until then.
        guard controller != nil else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        for url in urls where url.scheme == "perch" {
            let action = url.host() ?? ""
            let argument = url.pathComponents.dropFirst().first ?? ""
            switch action {
            case "quiet":
                let on = argument == "toggle" ? !ToastModule.isQuiet : argument != "off"
                UserDefaults.standard.set(on, forKey: Prefs.quietMode)
            case "hide":
                let minutes = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "minutes" }?.value.flatMap(Double.init) ?? 60
                controller.collapse()
                controller.visibility.snooze(for: minutes * 60)
            case "show":
                controller.visibility.unsnooze()
            case "settings":
                settings.show()
            case "welcome":
                welcome.show()
            default:
                NSLog("Perch: unknown link \(url)")
            }
        }
        // Opening a link activates Perch; give focus straight back (e.g. a Focus
        // automation shouldn't pull you out of what you're doing).
        let ownWindowOpen = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        if !ownWindowOpen { lastOtherApp?.activate() }
    }

    /// Most recent app other than Perch to be frontmost.
    private var lastOtherApp: NSRunningApplication?

    @objc private func toggleQuiet() { UserDefaults.standard.set(!ToastModule.isQuiet, forKey: Prefs.quietMode) }
    @objc private func hideForHour() {
        controller.collapse()
        controller.visibility.snooze(for: 3600)
    }
    @objc private func showIsland() { controller.visibility.unsnooze() }

    @objc private func askAI() { controller.toggleAI() }
    @objc private func openIsland() { controller.toggleKeyboard() }
    @objc private func openWelcome() { welcome.show() }
    @objc private func openSettings() { settings.show() }
}
