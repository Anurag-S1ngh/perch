import AppKit
import SwiftUI
import Combine

@MainActor
final class IslandController: ObservableObject {
    enum Mode: Equatable { case idle, live, expanded }

    /// Fixed transparent canvas the island animates inside of.
    static let canvas = CGSize(width: 640, height: 360)
    static let expandedWidth: CGFloat = 520
    static let headerHeight: CGFloat = 34
    static let bottomPadding: CGFloat = 16

    let registry: ModuleRegistry
    let visibility = VisibilityWatcher()
    @Published private(set) var isExpanded = false

    /// Out of the way (full-screen video, screen sharing, snoozed). The shortcuts
    /// still open it; hover doesn't.
    var isHidden: Bool { visibility.hiddenReason != nil && !isExpanded }
    @Published private(set) var selectedTab = UserDefaults.standard.string(forKey: "island.lastTab") ?? "home"
    /// Keeps the island open while the mouse is away (e.g. typing in AI).
    @Published var holdOpen = false
    @Published var isDropTargeted = false
    /// Pointer is over the collapsed pill: it grows a touch before opening.
    @Published private(set) var isPeeking = false
    /// Set when the AI tab should grab keyboard focus as it appears.
    var wantsAIFocus = false

    private var panel: IslandPanel!
    private var monitors: [Any] = []
    private var pollTimer: Timer?
    private var enteredAt: Date?
    private var exitedAt: Date?
    private var dragBaseline = NSPasteboard(name: .drag).changeCount
    private var menuOpen = false
    private var menuClosedAt = Date.distantPast
    private var activatedAt = Date.distantPast
    private var cancellables = Set<AnyCancellable>()

    init(registry: ModuleRegistry) {
        self.registry = registry

        registry.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        visibility.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Re-render when Reduce Motion is toggled.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reposition()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    // MARK: Geometry

    var mode: Mode {
        if isExpanded { return .expanded }
        return registry.activeModule != nil ? .live : .idle
    }

    var barHeight: CGFloat {
        guard let screen = targetScreen else { return 24 }
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        return max(menuBar > 0 ? menuBar : NSStatusBar.system.thickness, 22)
    }

    var pillWidth: CGFloat { CGFloat(UserDefaults.standard.double(forKey: Prefs.pillWidth)) }

    /// The idle pill shrinks (down to 40pt) when the frontmost app's menus
    /// reach the middle of the menu bar, instead of covering them.
    var idleWidth: CGFloat {
        guard let menusEnd = visibility.menusMaxX, let screen = targetScreen else { return pillWidth }
        let room = (screen.frame.midX - (screen.frame.minX + menusEnd) - 12) * 2 - Self.topRadius(for: .idle) * 2
        return max(40, min(pillWidth, room))
    }

    var selectedModule: IslandModule? {
        let tabs = registry.tabModules
        return tabs.first { $0.id == selectedTab } ?? tabs.first
    }

    /// Size of the island body for a mode (excluding the top "ears").
    func size(for mode: Mode) -> CGSize {
        switch mode {
        case .idle: return CGSize(width: idleWidth, height: barHeight)
        case .live:
            let active = registry.activeModule
            return CGSize(width: active?.compactWidth ?? pillWidth + 130,
                          height: max(barHeight, active?.compactHeight ?? 0))
        case .expanded:
            let content = selectedModule?.expandedHeight ?? 150
            return CGSize(width: selectedModule?.expandedWidth ?? Self.expandedWidth,
                          height: Self.headerHeight + content + Self.bottomPadding)
        }
    }

    static func topRadius(for mode: Mode) -> CGFloat { mode == .expanded ? 12 : 6 }

    /// Side bubble for a second live activity.
    static let bubbleGap: CGFloat = 6
    static func bubbleWidth(height: CGFloat) -> CGFloat { height + 14 }

    /// Primary display (the one with the menu bar).
    private var targetScreen: NSScreen? { NSScreen.screens.first }

    private func hitRect(for mode: Mode) -> NSRect {
        guard let frame = targetScreen?.frame else { return .zero }
        let s = size(for: mode)
        var w = s.width + Self.topRadius(for: mode) * 2 + 16
        // Include the side bubble (kept symmetric so the zone stays centred).
        if mode == .live, registry.secondaryModule != nil {
            w += 2 * (Self.bubbleGap + Self.bubbleWidth(height: s.height))
        }
        let h = s.height + 8
        return NSRect(x: frame.midX - w / 2, y: frame.maxY - h, width: w, height: h + 1)
    }

    // MARK: Window

    func show() {
        panel = IslandPanel(contentRect: NSRect(origin: .zero, size: Self.canvas))
        let host = IslandHostingView(rootView: IslandView(controller: self).environmentObject(self))
        host.scrollHandler = { [weak self] event in self?.handleScroll(event) }
        host.frame = NSRect(origin: .zero, size: Self.canvas)
        panel.contentView = host
        reposition()
        panel.orderFrontRegardless()

        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluateMouse() }
        }) { monitors.append(m) }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dragBaseline = NSPasteboard(name: .drag).changeCount }
        }) { monitors.append(m) }
        // Clicks inside Perch's own windows too: otherwise, after any drag, a plain
        // click in the island looks like an incoming drag and jumps to the Shelf.
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.dragBaseline = NSPasteboard(name: .drag).changeCount }
            return event
        }) { monitors.append(m) }

        // Keyboard control while the island has focus (Esc, arrows, 1–9, Space).
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            let key = KeyPress(code: event.keyCode, characters: event.charactersIgnoringModifiers,
                               modifiers: event.modifierFlags)
            let handled = MainActor.assumeIsolated { self.handleKey(key) }
            return handled ? nil : event
        }) { monitors.append(m) }

        // Menus opened from the island (e.g. AI history) take key focus while open,
        // and macOS may hand it to another Perch window when they close. Neither
        // means you've left the island, so remember and restore.
        NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { [weak self] _ in self?.menuOpen = true }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.menuOpen = false
                self.menuClosedAt = Date()
                if self.isExpanded, self.holdOpen, self.panel.allowsKey {
                    DispatchQueue.main.async { self.panel.makeKey() }
                }
            }
            .store(in: &cancellables)

        // Perch becoming active (a Perch window opened) → keep watching the pointer.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.startPolling() }
            .store(in: &cancellables)

        // Activating Perch (⌥Space / ⌥⇧Space) makes macOS hand focus to Perch's
        // last-used window, e.g. Settings or Welcome, just after the island took it.
        // While the island is open for typing, take it back.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, self.isExpanded, self.holdOpen || self.keyboardMode, self.panel.allowsKey else { return }
                DispatchQueue.main.async { self.panel.makeKeyAndOrderFront(nil) }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: panel)
            .sink { [weak self] _ in
                // Check once things settle.
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.menuOpen || Date().timeIntervalSince(self.menuClosedAt) < 0.5 { return }
                    // Focus was just taken by app activation (see above), not by you.
                    if Date().timeIntervalSince(self.activatedAt) < 0.6, NSApp.isActive {
                        self.panel.makeKeyAndOrderFront(nil)
                        return
                    }
                    let otherWindowIsKey = NSApp.keyWindow != nil && NSApp.keyWindow !== self.panel
                    if !NSApp.isActive || otherWindowIsKey {
                        self.holdOpen = false
                        self.keyboardMode = false
                    }
                    self.startPolling() // re-evaluate: collapse if the mouse is away
                }
            }
            .store(in: &cancellables)
    }

    private func reposition() {
        guard let panel, let frame = targetScreen?.frame else { return }
        let c = Self.canvas
        panel.setFrame(NSRect(x: frame.midX - c.width / 2, y: frame.maxY - c.height,
                              width: c.width, height: c.height), display: true)
    }

    // MARK: Tabs / expansion

    func selectTab(_ id: String) {
        guard selectedTab != id else { return }
        selectedTab = id
        UserDefaults.standard.set(id, forKey: "island.lastTab")
        updateVisibility()
    }

    func setExpanded(_ expanded: Bool, autoSelectTab: Bool = true) {
        guard expanded != isExpanded else { return }
        if expanded {
            // Open on whatever is live; otherwise the last tab you used.
            if autoSelectTab, let active = registry.activeModule {
                selectTab(active.hasTab ? active.id : "home")
            }
            if UserDefaults.standard.bool(forKey: Prefs.haptics) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
        isExpanded = expanded
        updateVisibility()
    }

    /// Deliberate close (swipe up, Esc): stays closed until the pointer leaves.
    func collapse() {
        holdOpen = false
        keyboardMode = false
        suppressHoverUntilExit = true
        setExpanded(false)
    }

    private var suppressHoverUntilExit = false

    // MARK: Keyboard

    /// Opened from the keyboard shortcut: the island takes keyboard focus on every tab.
    @Published private(set) var keyboardMode = false

    /// Opened with the mouse (hover or click): take keyboard focus so arrows,
    /// 1–7, Space and Esc work, without holding the island open. Focus goes
    /// back to your app as soon as the island closes.
    func takeKeyboardFocusFromMouse(deliberate: Bool = false) {
        guard isExpanded, UserDefaults.standard.bool(forKey: Prefs.hoverKeyboard) else { return }
        // A hover while you're typing elsewhere must not steal your keystrokes
        // (Space would toggle music, digits would switch tabs). A click is deliberate.
        if !deliberate {
            let sinceLastKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
            guard sinceLastKey > 1.0 else { return }
        }
        keyboardMode = true
        updateVisibility()
        if !NSApp.isActive {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
            activatedAt = Date()
            NSApp.activate()
        }
        panel.makeKeyAndOrderFront(nil)
    }

    /// Global shortcut (⌥⇧Space): open the island with keyboard control, or close it.
    func toggleKeyboard() {
        if isExpanded, keyboardMode {
            collapse()
            return
        }
        setExpanded(true)
        keyboardMode = true
        if selectedModule?.id == "ai" { wantsAIFocus = true }
        updateVisibility()
        activateForTyping()
        objectWillChange.send()
    }

    /// The parts of a key event the island cares about (plain values, safe to pass around).
    struct KeyPress: Sendable {
        let code: UInt16
        let characters: String?
        let modifiers: NSEvent.ModifierFlags
    }

    /// Returns true if the key was handled (and should be swallowed).
    private func handleKey(_ event: KeyPress) -> Bool {
        if event.code == 53 { // Esc
            collapse()
            return true
        }
        guard isExpanded, event.modifiers.intersection([.command, .control, .option]).isEmpty else { return false }
        let isArrow = event.code == 123 || event.code == 124

        // In the Ask AI text field: keys are text, except ← → when the field is
        // empty (nothing to move the cursor through), which switch tabs.
        if let field = panel.firstResponder as? NSTextView {
            guard isArrow, field.string.isEmpty else { return false }
        }

        let tabs = registry.tabModules
        guard !tabs.isEmpty else { return false }
        let index = tabs.firstIndex { $0.id == selectedModule?.id } ?? 0
        func go(to newIndex: Int, wrap: Bool) {
            let target = wrap ? (newIndex % tabs.count + tabs.count) % tabs.count : newIndex
            guard tabs.indices.contains(target) else { return }
            // Steering with the keyboard: keep keyboard focus on every tab.
            keyboardMode = true
            if tabs[target].id == "ai" { wantsAIFocus = true }
            withAnimation(IslandView.morphSpring) { selectTab(tabs[target].id) }
            panel.makeKey() // stay focused if leaving the AI text field
        }

        switch event.code {
        case 123: go(to: index - 1, wrap: true); return true   // ← (Home wraps to the last tab)
        case 124: go(to: index + 1, wrap: true); return true   // → (last tab wraps to Home)
        case 49:                                    // Space
            // On the Shelf: Quick Look the hovered file. Elsewhere: play/pause.
            if selectedModule?.id == "shelf", let shelf = registry.module("shelf") as? ShelfModule,
               shelf.quickLookHovered() {
                return true
            }
            if let media = registry.module("media") as? MediaModule, media.player != nil {
                media.togglePlayPause()
                return true
            }
            return false
        default:
            if let chars = event.characters, let digit = Int(chars), (1...9).contains(digit) {
                go(to: digit - 1, wrap: false)
                return true
            }
            return false
        }
    }

    /// Global shortcut: open the island on the AI tab with the cursor in the prompt.
    func toggleAI() {
        guard registry.module("ai")?.isEnabled == true else { return }
        if isExpanded, selectedTab == "ai", panel.isKeyWindow {
            collapse()
            return
        }
        // Grab the other app's selected text before Perch takes focus.
        (registry.module("ai") as? AIModule)?.captureSelection()
        selectTab("ai")
        setExpanded(true, autoSelectTab: false)
        wantsAIFocus = true
        activateForTyping()
        objectWillChange.send()
    }

    /// Keyboard input only reaches the active app, so typing in the island
    /// briefly activates Perch. Focus goes back to the previous app on close.
    func activateForTyping() {
        guard isExpanded, selectedModule?.id == "ai" || keyboardMode else { return }
        if !NSApp.isActive {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
            activatedAt = Date()
            NSApp.activate()
        }
        holdOpen = true
        panel.allowsKey = true
        panel.makeKeyAndOrderFront(nil)
        startPolling()
    }

    private var previousApp: NSRunningApplication?

    private func updateVisibility() {
        let visibleID = isExpanded ? selectedModule?.id : nil
        for module in registry.modules { module.isTabVisible = module.id == visibleID }
        if !isExpanded { keyboardMode = false }
        panel?.allowsKey = isExpanded && (visibleID == "ai" || keyboardMode)
        if panel?.isKeyWindow == true, panel?.allowsKey == false {
            panel.resignKey()
            if let previousApp {
                previousApp.activate()
                self.previousApp = nil
            } else if NSApp.isActive, NSApp.windows.allSatisfy({ $0 === panel || !$0.isVisible }) {
                NSApp.deactivate()
            }
        }
    }

    // MARK: Swipe gestures

    /// Brief sideways nudge of the island content as swipe feedback.
    @Published private(set) var swipeNudge: CGFloat = 0
    private var swipeTravel = CGSize.zero
    private var swipeFired = false

    /// Two-finger trackpad swipes over the island:
    /// down opens, up closes, left/right skips tracks (music) or switches tabs.
    func handleScroll(_ event: NSEvent) {
        guard UserDefaults.standard.bool(forKey: Prefs.swipeGestures),
              event.hasPreciseScrollingDeltas,     // trackpad / Magic Mouse only
              event.momentumPhase.isEmpty else { return }

        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            swipeTravel = .zero
            swipeFired = false
        }
        guard !swipeFired else { return }

        // Normalise to finger movement: +x = fingers moved right, +y = fingers moved down.
        let inverted = event.isDirectionInvertedFromDevice
        swipeTravel.width += inverted ? event.scrollingDeltaX : -event.scrollingDeltaX
        swipeTravel.height += inverted ? event.scrollingDeltaY : -event.scrollingDeltaY

        let dx = swipeTravel.width, dy = swipeTravel.height
        if abs(dx) > 55, abs(dx) > abs(dy) * 1.4 {
            swipeFired = true
            swipeHorizontally(fingersRight: dx > 0)
        } else if abs(dy) > 35, abs(dy) > abs(dx) * 1.4 {
            swipeFired = true
            if dy > 0, !isExpanded {
                setExpanded(true)
            } else if dy < 0, isExpanded {
                collapse()
            }
        }
    }

    private func swipeHorizontally(fingersRight: Bool) {
        let media = registry.module("media") as? MediaModule
        let showingMedia = isExpanded ? selectedModule?.id == "media" : registry.activeModule === media
        if let media, showingMedia, media.player != nil {
            media.send(fingersRight ? "previous track" : "next track")
            if !isExpanded {
                ToastModule.post(.ack(fingersRight ? "backward.fill" : "forward.fill",
                                      fingersRight ? "Previous track" : "Next track", tint: media.tint))
            }
        } else if isExpanded {
            let tabs = registry.tabModules
            guard let index = tabs.firstIndex(where: { $0.id == selectedModule?.id }) else { return }
            // Wraps around, like the arrow keys.
            let next = ((fingersRight ? index - 1 : index + 1) % tabs.count + tabs.count) % tabs.count
            withAnimation(IslandView.morphSpring) { selectTab(tabs[next].id) }
        } else {
            return
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        guard !Motion.reduced else { return }
        withAnimation(.spring(response: 0.18, dampingFraction: 0.6)) { swipeNudge = fingersRight ? 10 : -10 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.65)) { self.swipeNudge = 0 }
        }
    }

    // MARK: Mouse tracking

    private var isDragging: Bool {
        NSEvent.pressedMouseButtons & 1 != 0 && NSPasteboard(name: .drag).changeCount != dragBaseline
    }

    /// Global mouse events tell us when the pointer approaches the island.
    /// While it's inside (or the island is open) we poll at 30 Hz, because
    /// the panel then receives the events instead of the global monitor.
    private func evaluateMouse() {
        // While hidden (full-screen video, sharing, snoozed) the pill ignores the pointer.
        let inside = !isHidden && hitRect(for: mode).contains(NSEvent.mouseLocation)
        panel.ignoresMouseEvents = !inside
        let now = Date()
        let mouseDown = NSEvent.pressedMouseButtons & 1 != 0
        let peeking = inside && !isExpanded
        if peeking != isPeeking { isPeeking = peeking }

        if inside {
            exitedAt = nil
            if enteredAt == nil { enteredAt = now }
            if isDragging, registry.module("shelf")?.isEnabled == true {
                // Something is being dragged in: jump straight to the shelf.
                selectTab("shelf")
                setExpanded(true, autoSelectTab: false)
            } else if !isExpanded, !mouseDown, !suppressHoverUntilExit {
                let delay = UserDefaults.standard.double(forKey: Prefs.hoverDelay)
                if now.timeIntervalSince(enteredAt!) >= delay {
                    setExpanded(true)
                    takeKeyboardFocusFromMouse()
                }
            }
        } else {
            enteredAt = nil
            suppressHoverUntilExit = false
            if isExpanded, !holdOpen, !mouseDown {
                if exitedAt == nil { exitedAt = now }
                if now.timeIntervalSince(exitedAt!) >= 0.15 {
                    setExpanded(false)
                    exitedAt = nil
                }
            }
        }

        // Keep tracking whenever the island is open: while Perch is the active app
        // (after ⌥Space), the global mouse monitor goes quiet, and without this the
        // panel wouldn't become clickable when the cursor moves onto it.
        // Also while Perch is the active app (Settings/Welcome open): the global
        // monitor only sees other apps' events, so hover would go unnoticed.
        if inside || isExpanded || NSApp.isActive { startPolling() } else { stopPolling() }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluateMouse() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}
