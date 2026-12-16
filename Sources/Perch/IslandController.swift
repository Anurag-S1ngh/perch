import AppKit
import SwiftUI
import Combine

@MainActor
final class IslandController: ObservableObject {
    enum Mode: Equatable { case idle, live, expanded }

    static let canvas = CGSize(width: 640, height: 360)
    static let expandedWidth: CGFloat = 520
    static let headerHeight: CGFloat = 34
    static let bottomPadding: CGFloat = 16

    let registry: ModuleRegistry
    let visibility = VisibilityWatcher()
    @Published private(set) var isExpanded = false

    var isHidden: Bool { visibility.hiddenReason != nil && !isExpanded }
    @Published private(set) var selectedTab = UserDefaults.standard.string(forKey: "island.lastTab") ?? "home"
    @Published var holdOpen = false
    @Published var isDropTargeted = false
    @Published private(set) var isPeeking = false
    var wantsAIFocus = false

    private var panel: IslandPanel!
    private var monitors: [Any] = []
    private var pollTimer: Timer?
    private var enteredAt: Date?
    private var speedSample: (point: NSPoint, time: Date)?
    private var restingSince: Date?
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

    var mode: Mode {
        if isExpanded { return .expanded }
        return registry.activeModule != nil ? .live : .idle
    }

    var notch: CGSize? { Notch.size(of: targetScreen) }
    var notchInset: CGFloat { notch?.height ?? 0 }

    static let indicatorWing: CGFloat = 30

    func isBelowNotch(_ module: IslandModule?) -> Bool {
        notch != nil && module?.prefersBelowNotch == true
    }

    var barHeight: CGFloat {
        if let notch { return notch.height }
        guard let screen = targetScreen else { return 24 }
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        return max(menuBar > 0 ? menuBar : NSStatusBar.system.thickness, 22)
    }

    var pillWidth: CGFloat { CGFloat(UserDefaults.standard.double(forKey: Prefs.pillWidth)) }

    var idleWidth: CGFloat {
        guard let menusEnd = visibility.menusMaxX, let screen = targetScreen else { return pillWidth }
        let room = (screen.frame.midX - (screen.frame.minX + menusEnd) - 12) * 2 - Self.topRadius(for: .idle) * 2
        return max(40, min(pillWidth, room))
    }

    var selectedModule: IslandModule? {
        let tabs = registry.tabModules
        return tabs.first { $0.id == selectedTab } ?? tabs.first
    }

    func size(for mode: Mode) -> CGSize {
        switch mode {
        case .idle:
            if let notch {
                let wings = registry.indicatorModules.isEmpty ? 0 : 2 * Self.indicatorWing
                return CGSize(width: notch.width + wings, height: notch.height)
            }
            return CGSize(width: idleWidth, height: barHeight)
        case .live:
            let active = registry.activeModule
            let width = active?.compactWidth ?? pillWidth + 130
            if let notch, let active {
                if active.prefersBelowNotch {
                    return CGSize(width: max(width, notch.width + 60),
                                  height: notch.height + (active.compactHeight ?? 30))
                }
                return CGSize(width: notch.width + 2 * active.notchWing, height: notch.height)
            }
            return CGSize(width: width, height: max(barHeight, active?.compactHeight ?? 0))
        case .expanded:
            let content = selectedModule?.expandedHeight ?? 150
            let width = selectedModule?.expandedWidth ?? Self.expandedWidth
            return CGSize(width: max(width, (notch?.width ?? 0) + 180),
                          height: notchInset + Self.headerHeight + content + Self.bottomPadding)
        }
    }

    static func topRadius(for mode: Mode) -> CGFloat { mode == .expanded ? 12 : 6 }

    static let bubbleGap: CGFloat = 6
    static func bubbleWidth(height: CGFloat) -> CGFloat { height + 14 }

    private var targetScreen: NSScreen? { NSScreen.screens.first }

    private func hitRect(for mode: Mode) -> NSRect {
        guard let frame = targetScreen?.frame else { return .zero }
        let s = size(for: mode)
        var w = s.width + Self.topRadius(for: mode) * 2 + 16
        if mode == .live, registry.secondaryModule != nil {
            w += 2 * (Self.bubbleGap + Self.bubbleWidth(height: notch?.height ?? s.height))
        }
        let h = s.height + 8
        return NSRect(x: frame.midX - w / 2, y: frame.maxY - h, width: w, height: h + 1)
    }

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
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.dragBaseline = NSPasteboard(name: .drag).changeCount }
            return event
        }) { monitors.append(m) }

        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            let key = KeyPress(code: event.keyCode, characters: event.charactersIgnoringModifiers,
                               modifiers: event.modifierFlags)
            let handled = MainActor.assumeIsolated { self.handleKey(key) }
            return handled ? nil : event
        }) { monitors.append(m) }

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

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.startPolling() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, self.isExpanded, self.holdOpen || self.keyboardMode, self.panel.allowsKey else { return }
                DispatchQueue.main.async { self.panel.makeKeyAndOrderFront(nil) }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: panel)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.menuOpen || Date().timeIntervalSince(self.menuClosedAt) < 0.5 { return }
                    if Date().timeIntervalSince(self.activatedAt) < 0.6, NSApp.isActive {
                        self.panel.makeKeyAndOrderFront(nil)
                        return
                    }
                    let otherWindowIsKey = NSApp.keyWindow != nil && NSApp.keyWindow !== self.panel
                    if !NSApp.isActive || otherWindowIsKey {
                        self.holdOpen = false
                        self.keyboardMode = false
                    }
                    self.startPolling()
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

    func selectTab(_ id: String) {
        guard selectedTab != id else { return }
        selectedTab = id
        UserDefaults.standard.set(id, forKey: "island.lastTab")
        updateVisibility()
    }

    func setExpanded(_ expanded: Bool, autoSelectTab: Bool = true) {
        guard expanded != isExpanded else { return }
        if expanded {
            if autoSelectTab {
                if let shelf = registry.module("shelf") as? ShelfModule, shelf.wantsReveal {
                    selectTab("shelf")
                } else if let active = registry.activeModule {
                    selectTab(active.expandTab)
                }
            }
            if UserDefaults.standard.bool(forKey: Prefs.haptics) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
        isExpanded = expanded
        updateVisibility()
    }

    func collapse() {
        holdOpen = false
        keyboardMode = false
        suppressHoverUntilExit = true
        setExpanded(false)
    }

    private var suppressHoverUntilExit = false

    @Published private(set) var keyboardMode = false

    func takeKeyboardFocusFromMouse(deliberate: Bool = false) {
        guard isExpanded, UserDefaults.standard.bool(forKey: Prefs.hoverKeyboard) else { return }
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

    struct KeyPress: Sendable {
        let code: UInt16
        let characters: String?
        let modifiers: NSEvent.ModifierFlags
    }

    private func handleKey(_ event: KeyPress) -> Bool {
        if event.code == 53 {
            collapse()
            return true
        }
        guard isExpanded, event.modifiers.intersection([.command, .control, .option]).isEmpty else { return false }
        if let module = selectedModule, module.handleKey(event.code, controller: self) { return true }
        let isArrow = event.code == 123 || event.code == 124

        if let field = panel.firstResponder as? NSTextView {
            guard isArrow, field.string.isEmpty else { return false }
        }

        let tabs = registry.tabModules
        guard !tabs.isEmpty else { return false }
        let index = tabs.firstIndex { $0.id == selectedModule?.id } ?? 0
        func go(to newIndex: Int, wrap: Bool) {
            let target = wrap ? (newIndex % tabs.count + tabs.count) % tabs.count : newIndex
            guard tabs.indices.contains(target) else { return }
            keyboardMode = true
            if tabs[target].id == "ai" { wantsAIFocus = true }
            withAnimation(IslandView.morphSpring) { selectTab(tabs[target].id) }
            panel.makeKey()
        }

        switch event.code {
        case 123: go(to: index - 1, wrap: true); return true
        case 124: go(to: index + 1, wrap: true); return true
        case 49:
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

    func toggleAI() {
        guard registry.module("ai")?.isEnabled == true else { return }
        if isExpanded, selectedTab == "ai", panel.isKeyWindow {
            collapse()
            return
        }
        (registry.module("ai") as? AIModule)?.captureSelection()
        selectTab("ai")
        setExpanded(true, autoSelectTab: false)
        wantsAIFocus = true
        activateForTyping()
        objectWillChange.send()
    }

    var wantsClipboardFocus = false

    func toggleClipboard() {
        guard registry.module("clipboard")?.isEnabled == true else { return }
        if isExpanded, selectedTab == "clipboard", panel.isKeyWindow {
            collapse()
            return
        }
        open(tab: "clipboard", typing: true)
        wantsClipboardFocus = true
        objectWillChange.send()
    }

    func open(tab id: String, typing: Bool = false) {
        selectTab(id)
        setExpanded(true, autoSelectTab: false)
        if typing { beginTyping() }
    }

    func beginTyping() {
        guard isExpanded else { return }
        keyboardMode = true
        updateVisibility()
        activateForTyping()
    }

    func askAI(about text: String) {
        guard let ai = registry.module("ai") as? AIModule, ai.isEnabled else { return }
        ai.attachment = AIAttachment(kind: .clipboard, text: String(text.prefix(20_000)))
        selectTab("ai")
        setExpanded(true, autoSelectTab: false)
        wantsAIFocus = true
        activateForTyping()
        objectWillChange.send()
    }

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

    @Published private(set) var swipeNudge: CGFloat = 0
    private var swipeTravel = CGSize.zero
    private var swipeFired = false

    func handleScroll(_ event: NSEvent) {
        guard UserDefaults.standard.bool(forKey: Prefs.swipeGestures),
              event.hasPreciseScrollingDeltas,
              event.momentumPhase.isEmpty else { return }

        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            swipeTravel = .zero
            swipeFired = false
        }
        guard !swipeFired else { return }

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
            let next = ((fingersRight ? index - 1 : index + 1) % tabs.count + tabs.count) % tabs.count
            withAnimation(IslandView.morphSpring) { selectTab(tabs[next].id) }
        } else {
            return
        }
        if UserDefaults.standard.bool(forKey: Prefs.haptics) {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
        guard !Motion.reduced else { return }
        withAnimation(.spring(response: 0.18, dampingFraction: 0.6)) { swipeNudge = fingersRight ? 10 : -10 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.65)) { self.swipeNudge = 0 }
        }
    }

    private var isDragging: Bool {
        NSEvent.pressedMouseButtons & 1 != 0 && NSPasteboard(name: .drag).changeCount != dragBaseline
    }

    private func trackPointerSpeed(_ point: NSPoint, at now: Date) {
        guard let sample = speedSample, now.timeIntervalSince(sample.time) < 0.2 else {
            speedSample = (point, now)
            restingSince = nil
            return
        }
        let dt = now.timeIntervalSince(sample.time)
        guard dt >= 0.03 else { return }
        let speed = hypot(point.x - sample.point.x, point.y - sample.point.y) / dt
        speedSample = (point, now)
        if speed < 140 {
            if restingSince == nil { restingSince = now }
        } else {
            restingSince = nil
        }
    }

    private func evaluateMouse() {
        let location = NSEvent.mouseLocation
        let inside = !isHidden && hitRect(for: mode).contains(location)
        panel.ignoresMouseEvents = !inside
        let now = Date()
        trackPointerSpeed(location, at: now)
        let mouseDown = NSEvent.pressedMouseButtons & 1 != 0
        let peeking = inside && !isExpanded
        if peeking != isPeeking { isPeeking = peeking }

        if inside {
            exitedAt = nil
            if enteredAt == nil { enteredAt = now }
            if isDragging, registry.module("shelf")?.isEnabled == true {
                selectTab("shelf")
                setExpanded(true, autoSelectTab: false)
            } else if !isExpanded, !mouseDown, !suppressHoverUntilExit {
                let delay = UserDefaults.standard.double(forKey: Prefs.hoverDelay)
                if let restingSince, now.timeIntervalSince(max(enteredAt!, restingSince)) >= delay {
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
