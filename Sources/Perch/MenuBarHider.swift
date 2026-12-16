import AppKit

/// Hides third-party menu bar icons, Bartender/Ice style.
///
/// A divider status item sits to the left of Perch's own icon. Icons you
/// ⌘-drag to the left of the divider are hidden by stretching the divider
/// to a huge width, which pushes them off the menu bar. Clicking Perch's
/// icon brings them back.
@MainActor
final class MenuBarHider {
    private static let collapsedLength: CGFloat = 10_000

    private let divider: NSStatusItem
    private weak var toggleItem: NSStatusItem?
    private(set) var isCollapsed = false
    private var autoHideWork: DispatchWorkItem?

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Prefs.hideIconsEnabled) }
    var isDividerVisible: Bool { divider.isVisible }

    /// Create *after* the toggle item: new status items are inserted to the
    /// left, so the divider starts out just left of Perch's icon.
    init(toggleItem: NSStatusItem) {
        self.toggleItem = toggleItem
        divider = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        divider.autosaveName = "perch.divider"
        if let button = divider.button {
            button.title = "│"
            button.font = .systemFont(ofSize: 13, weight: .ultraLight)
            button.alphaValue = 0.55
            button.toolTip = "Perch: icons left of this line hide when you click the Perch icon. ⌘-drag icons to move them."
        }
        applyEnabled()
        // Wait for the menu bar to lay the items out before measuring them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isEnabled else { return }
                self.setCollapsed(true, userInitiated: false)
            }
        }
    }

    func applyEnabled() {
        divider.isVisible = isEnabled
        if !isEnabled { setCollapsed(false, userInitiated: false) }
    }

    func toggle() {
        guard isEnabled else { return }
        setCollapsed(!isCollapsed, userInitiated: true)
    }

    func setCollapsed(_ collapsed: Bool, userInitiated: Bool) {
        autoHideWork?.cancel()
        if collapsed, !dividerIsLeftOfToggle {
            // Collapsing now would push Perch's own icon off-screen too.
            if userInitiated { showMisplacedAlert() }
            return
        }
        isCollapsed = collapsed
        divider.length = collapsed ? Self.collapsedLength : NSStatusItem.variableLength
        toggleItem?.button?.image = Self.toggleImage(collapsed: collapsed)

        if !collapsed, isEnabled, UserDefaults.standard.bool(forKey: Prefs.hideIconsAutoHide) {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.setCollapsed(true, userInitiated: false) }
            }
            autoHideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
        }
    }

    private var dividerIsLeftOfToggle: Bool {
        guard let dividerFrame = divider.button?.window?.frame,
              let toggleFrame = toggleItem?.button?.window?.frame,
              dividerFrame.width > 0, toggleFrame.width > 0 else { return true }
        return dividerFrame.midX < toggleFrame.midX
    }

    private func showMisplacedAlert() {
        let alert = NSAlert()
        alert.messageText = "Move the divider left of the Perch icon"
        alert.informativeText = "Hold ⌘ and drag the thin │ divider so it sits to the left of Perch's capsule icon. Icons left of the divider are the ones that get hidden."
        NSApp.activate()
        alert.runModal()
    }

    /// First launch only: place Perch's icon and the divider just left of the
    /// right-most system icons (clock, Control Center, Spotlight, battery,
    /// input, Bluetooth, Wi-Fi, Focus), so everything further left — the
    /// usual third-party clutter — is hidden by default. Without this, new
    /// status items land far left, often underneath the island itself.
    /// The menu bar remembers positions under these keys afterwards
    /// (including after you ⌘-drag them).
    static func seedDefaultPositions(keepVisible: Int = 8) {
        let defaults = UserDefaults.standard
        let mainKey = "NSStatusItem Preferred Position perch.main"
        let dividerKey = "NSStatusItem Preferred Position perch.divider"
        guard defaults.object(forKey: mainKey) == nil,
              let screen = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return }

        let statusLayer = Int(CGWindowLevelForKey(.statusWindow))
        let minXs: [CGFloat] = windows.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == statusLayer,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let x = (bounds["X"] as? NSNumber)?.doubleValue,
                  let y = (bounds["Y"] as? NSNumber)?.doubleValue,
                  let w = (bounds["Width"] as? NSNumber)?.doubleValue,
                  y < 1, w < 400, x >= screen.frame.minX, x < screen.frame.maxX else { return nil }
            return CGFloat(x)
        }
        .sorted(by: >)

        guard minXs.count > keepVisible else { return } // not cluttered; default placement is fine
        let anchor = minXs[keepVisible - 1]
        let position = screen.frame.maxX - anchor + 8
        defaults.set(position, forKey: mainKey)
        defaults.set(position + 18, forKey: dividerKey)
    }

    static func toggleImage(collapsed: Bool) -> NSImage? {
        let image = NSImage(systemSymbolName: collapsed ? "capsule.fill" : "capsule",
                            accessibilityDescription: collapsed ? "Show hidden menu bar icons" : "Hide menu bar icons")
        image?.isTemplate = true
        return image
    }
}
