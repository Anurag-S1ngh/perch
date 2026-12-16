import AppKit
import SwiftUI

/// Borderless, transparent, non-activating panel that floats above
/// everything (including full-screen apps) without stealing focus.
final class IslandPanel: NSPanel {
    /// Only true while a tab with text input (AI) is showing, so clicking
    /// other tabs never steals keyboard focus from the app you're in.
    var allowsKey = false

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click on an inactive panel register immediately.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    /// Scroll events that no inner scroll view consumed (used for swipes).
    var scrollHandler: ((NSEvent) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        scrollHandler?(event)
        super.scrollWheel(with: event)
    }
}
