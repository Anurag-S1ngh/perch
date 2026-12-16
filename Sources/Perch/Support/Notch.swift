import AppKit

enum Notch {
    static let simulatedSize = CGSize(width: 200, height: 32)

    static var isSimulated: Bool { UserDefaults.standard.bool(forKey: Prefs.simulateNotch) }

    static func size(of screen: NSScreen?) -> CGSize? {
        guard let screen else { return nil }
        if let real = hardwareSize(of: screen) { return real }
        return isSimulated ? simulatedSize : nil
    }

    static func hardwareSize(of screen: NSScreen) -> CGSize? {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return nil }
        let width = screen.frame.width - left.width - right.width
        guard width > 0 else { return nil }
        return CGSize(width: width, height: screen.safeAreaInsets.top)
    }

    static var mainScreenHasNotch: Bool {
        NSScreen.screens.first.flatMap(hardwareSize(of:)) != nil
    }
}
