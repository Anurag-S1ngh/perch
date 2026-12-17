import Foundation

enum Prefs {
    static let pillWidth = "pillWidth"
    static let hoverDelay = "hoverDelay"
    static let haptics = "haptics"
    static let focusMinutes = "focus.minutes"
    static let restMinutes = "focus.rest"
    static let devRepos = "dev.repos"
    static let aiProvider = "ai.provider"
    static let hideIconsEnabled = "menubar.hideIcons"
    static let hideIconsAutoHide = "menubar.autoHide"
    static let swipeGestures = "gestures.swipe"
    static let hudReplaceSystem = "hud.replaceSystem"
    static let lockScreenWidgets = "lockScreen.widgets"
    static let onboardingDone = "onboarding.done"
    static let hoverKeyboard = "island.hoverKeyboard"
    static let hideFullscreenMedia = "hide.fullscreenMedia"
    static let hideScreenSharing = "hide.screenSharing"
    static let shrinkForMenus = "hide.shrinkForMenus"
    static let snoozedUntil = "hide.snoozedUntil"
    static let quietMode = "notify.quiet"
    static let shelfAutoClearDays = "shelf.autoClearDays"
    static let focusSound = "focus.sound"
    static let hudVolume = "hud.volume"
    static let hudBrightness = "hud.brightness"
    static let hudStyle = "hud.style"
    static let hudTint = "hud.tint"
    static let notifyBluetooth = "notify.bluetooth"
    static let notifyUnlock = "notify.unlock"
    static let notifyLowPower = "notify.lowPower"
    static let notifySongChange = "notify.songChange"
    static let notifyNetwork = "notify.network"
    static let homeCPU = "home.cpu"
    static let homeMemory = "home.memory"
    static let homeNetworkSpeed = "home.networkSpeed"
    static let homeDiskSpace = "home.diskSpace"
    static let awakeDisplay = "awake.display"
    static let awakeLowBatteryStop = "awake.stopOnLowBattery"
    static let clipboardLimit = "clipboard.limit"
    static let clipboardPaste = "clipboard.pasteAfterChoosing"
    static let clipboardPersist = "clipboard.persist"
    static let clipboardFlash = "clipboard.flashOnCopy"
    static let downloadsToShelf = "downloads.addToShelf"
    static let simulateNotch = "debug.simulateNotch"

    static var showsHomeStats: Bool {
        let d = UserDefaults.standard
        return [homeCPU, homeMemory, homeDiskSpace, homeNetworkSpeed].contains { d.bool(forKey: $0) }
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            pillWidth: 150.0,
            hoverDelay: 0.12,
            haptics: true,
            focusMinutes: 25,
            restMinutes: 5,
            aiProvider: "opencode-go",
            hideIconsEnabled: true,
            hideIconsAutoHide: true,
            swipeGestures: true,
            hudReplaceSystem: false,
            lockScreenWidgets: true,
            hoverKeyboard: true,
            hideFullscreenMedia: true,
            hideScreenSharing: true,
            shrinkForMenus: true,
            quietMode: false,
            shelfAutoClearDays: 7,
            focusSound: "Glass",
            hudVolume: true,
            hudBrightness: true,
            hudStyle: "both",
            hudTint: "white",
            notifyBluetooth: true,
            notifyUnlock: true,
            notifyLowPower: true,
            notifySongChange: true,
            notifyNetwork: true,
            homeCPU: true,
            homeMemory: true,
            homeNetworkSpeed: false,
            homeDiskSpace: false,
            awakeDisplay: true,
            awakeLowBatteryStop: true,
            clipboardLimit: 50,
            clipboardPaste: false,
            clipboardPersist: true,
            clipboardFlash: false,
            downloadsToShelf: true,
        ])
    }
}
