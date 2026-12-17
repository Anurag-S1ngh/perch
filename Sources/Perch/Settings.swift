import SwiftUI
import ServiceManagement
import ApplicationServices

struct SettingsView: View {
    struct ModuleInfo: Identifiable {
        let id: String
        let name: String
        let icon: String
    }

    let modules: [ModuleInfo]

    @AppStorage(Prefs.pillWidth) private var pillWidth = 150.0
    @AppStorage(Prefs.hoverDelay) private var hoverDelay = 0.12
    @AppStorage(Prefs.haptics) private var haptics = true
    @AppStorage(Prefs.hoverKeyboard) private var hoverKeyboard = true
    @AppStorage(Prefs.hudVolume) private var hudVolume = true
    @AppStorage(Prefs.hudBrightness) private var hudBrightness = true
    @AppStorage(Prefs.hudStyle) private var hudStyle = HUDModule.Style.both.rawValue
    @AppStorage(Prefs.hudTint) private var hudTint = HUDModule.Tint.white.rawValue
    @AppStorage(Prefs.notifyBluetooth) private var notifyBluetooth = true
    @AppStorage(Prefs.notifyUnlock) private var notifyUnlock = true
    @AppStorage(Prefs.notifyLowPower) private var notifyLowPower = true
    @AppStorage(Prefs.notifySongChange) private var notifySongChange = true
    @AppStorage(Prefs.swipeGestures) private var swipeGestures = true
    @AppStorage(Prefs.hudReplaceSystem) private var hudReplaceSystem = false
    @AppStorage(Prefs.lockScreenWidgets) private var lockScreenWidgets = true
    @AppStorage(Prefs.hideIconsEnabled) private var hideIcons = true
    @AppStorage(Prefs.hideIconsAutoHide) private var autoHideIcons = true
    @AppStorage(Prefs.focusMinutes) private var focusMinutes = 25
    @AppStorage(Prefs.restMinutes) private var restMinutes = 5
    @AppStorage(Prefs.aiProvider) private var aiProviderID = AIProvider.opencodeGo.rawValue
    @AppStorage(Prefs.hideFullscreenMedia) private var hideFullscreenMedia = true
    @AppStorage(Prefs.hideScreenSharing) private var hideScreenSharing = true
    @AppStorage(Prefs.shrinkForMenus) private var shrinkForMenus = true
    @AppStorage(Prefs.quietMode) private var quietMode = false
    @AppStorage(Prefs.focusSound) private var focusSound = "Glass"
    @AppStorage(Prefs.shelfAutoClearDays) private var shelfAutoClearDays = 7
    @AppStorage(Prefs.notifyNetwork) private var notifyNetwork = true
    @AppStorage(Prefs.homeCPU) private var homeCPU = true
    @AppStorage(Prefs.homeMemory) private var homeMemory = true
    @AppStorage(Prefs.homeNetworkSpeed) private var homeNetworkSpeed = false
    @AppStorage(Prefs.homeDiskSpace) private var homeDiskSpace = false
    @AppStorage(Prefs.awakeDisplay) private var awakeDisplay = true
    @AppStorage(Prefs.awakeLowBatteryStop) private var awakeLowBatteryStop = true
    @AppStorage(Prefs.clipboardLimit) private var clipboardLimit = 50
    @AppStorage(Prefs.clipboardPaste) private var clipboardPaste = false
    @AppStorage(Prefs.clipboardPersist) private var clipboardPersist = true
    @AppStorage(Prefs.clipboardFlash) private var clipboardFlash = false
    @AppStorage(Prefs.downloadsToShelf) private var downloadsToShelf = true
    @State private var confirmClearClipboard = false
    @AppStorage(Prefs.simulateNotch) private var simulateNotch = false

    private var hasNotch: Bool { Notch.mainScreenHasNotch || simulateNotch }

    @State private var repos = DevModule.repoPaths
    @State private var apiKeyDraft = ""
    @State private var keysSaved = Set(AIProvider.allCases.filter { SecretStore.get($0.keychainAccount) != nil })
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        TabView {
            generalTab.tabItem { Label("General", systemImage: "gearshape") }
            islandTab.tabItem { Label("Island", systemImage: "capsule") }
            notificationsTab.tabItem { Label("Alerts & HUDs", systemImage: "bell.badge") }
            modulesTab.tabItem { Label("Modules", systemImage: "square.grid.2x2") }
            aiTab.tabItem { Label("Ask AI", systemImage: "sparkles") }
        }
        .padding(.top, 6)
        .frame(width: 500, height: 600)
    }

    private var generalTab: some View {
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Permissions & shortcuts")
                        Text("Calendar, Spotify/Music, Bluetooth, Accessibility")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open…") { NotificationCenter.default.post(name: .perchOpenWelcome, object: nil) }
                }
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }

            Section("Keyboard shortcuts") {
                LabeledContent("Open the island", value: "Double-tap ⌥")
                if !AXIsProcessTrusted() {
                    Text("Double-tap ⌥ needs Accessibility permission (Welcome & Permissions). Until then, use ⌥⇧Space.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Ask AI", value: "⌥Space")
                LabeledContent("Clipboard history", value: "⌃⌥V")
                LabeledContent("Switch tabs", value: "← →  or  1–9")
                LabeledContent("Move through clipboard history", value: "↑ ↓  then  ↩")
                LabeledContent("Play / pause · Quick Look on Shelf", value: "Space")
                LabeledContent("Close", value: "Esc")
            }

            Section {
                Toggle("Hide menu bar icons", isOn: $hideIcons)
                Toggle("Hide them again after 12 seconds", isOn: $autoHideIcons)
                    .disabled(!hideIcons)
            } header: {
                Text("Menu bar")
            } footer: {
                Text("Hold ⌘ and drag icons to the left of the thin │ divider to hide them. Click Perch's capsule icon to show or hide them; right-click it for the menu.")
            }
        }
        .formStyle(.grouped)
    }

    private var islandTab: some View {
        Form {
            Section {
                if Notch.mainScreenHasNotch {
                    Label("Notch detected: the island wraps around it", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Toggle("Simulate a notch", isOn: $simulateNotch)
                        .help("Preview how Perch looks on a MacBook with a notch.")
                }
            } header: {
                Text("Notch")
            } footer: {
                Text("On MacBooks with a notch, the idle island is the notch itself: hover it to open. Live activities sit on both sides of it, and longer messages drop down below it. With an external display as the main screen, Perch uses the normal pill there.")
            }

            Section("Pill") {
                LabeledContent("Idle width") {
                    Slider(value: $pillWidth, in: 100...280, step: 10)
                    Text("\(Int(pillWidth)) pt").monospacedDigit().frame(width: 50, alignment: .trailing)
                }
                .disabled(hasNotch)
                .help(hasNotch ? "With a notch, the idle island matches the notch." : "")
                LabeledContent("Hover delay") {
                    Slider(value: $hoverDelay, in: 0...0.6, step: 0.04)
                    Text("\(Int(hoverDelay * 1000)) ms").monospacedDigit().frame(width: 50, alignment: .trailing)
                }
                Toggle("Haptic feedback", isOn: $haptics)
                Toggle("Keyboard control when opened with the mouse", isOn: $hoverKeyboard)
                    .help("While the island is open, ← → / 1–9 / Space / Esc control it. Your app gets focus back when it closes.")
                Toggle("Swipe gestures", isOn: $swipeGestures)
                    .help("Two-finger swipe on the island: down opens, up closes, left/right skips songs or switches tabs.")
            }

            Section {
                Toggle("During full-screen video & presentations", isOn: $hideFullscreenMedia)
                Toggle("While the screen is shared or recorded", isOn: $hideScreenSharing)
                Toggle("Shrink when an app's menus reach the middle", isOn: $shrinkForMenus)
                    .disabled(hasNotch)
                if shrinkForMenus, !hasNotch, !AXIsProcessTrusted() {
                    Text("Needs Accessibility permission (Welcome & Permissions).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Get out of the way")
            } footer: {
                Text("Right-click the pill for “Hide Island for 1 Hour”. Double-tap ⌥ still opens it while hidden.")
            }

            Section {
                Toggle("Show the island and widgets on the lock screen", isOn: $lockScreenWidgets)
            } header: {
                Text("Lock screen")
            } footer: {
                Text("Now Playing with controls, battery, next meeting and a running focus timer, under the lock screen clock. Uses private macOS APIs that a future update could break.")
            }
        }
        .formStyle(.grouped)
    }

    private var notificationsTab: some View {
        Form {
            Section {
                Toggle("Bluetooth devices & AirPods battery", isOn: $notifyBluetooth)
                if notifyBluetooth, ToastModule.bluetoothStatus != "Allowed" {
                    HStack {
                        Text(ToastModule.bluetoothStatus).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Allow Bluetooth…") {
                            NotificationCenter.default.post(name: .perchEnableBluetooth, object: nil)
                        }
                    }
                }
                Toggle("Greeting when you unlock", isOn: $notifyUnlock)
                Toggle("Low Power Mode", isOn: $notifyLowPower)
                Toggle("Song changes", isOn: $notifySongChange)
                Toggle("Going offline and back online", isOn: $notifyNetwork)
                Toggle("Flash when you copy something", isOn: $clipboardFlash)
            } header: {
                Text("Notifications")
            } footer: {
                Text("Everything also lands in 🔔 Recent in the island's header.")
            }

            Section {
                Toggle("Quiet mode", isOn: $quietMode)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Follow macOS Focus automatically")
                        .font(.callout.weight(.medium))
                    Text("In Shortcuts → Automation, add “When any Focus turns on → Open URL perch://quiet/on”, and a second one for “turns off” with perch://quiet/off.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Open Shortcuts") {
                            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
                                NSWorkspace.shared.openApplication(at: url, configuration: .init())
                            }
                        }
                        Button("Copy “on” link") { copy("perch://quiet/on") }
                        Button("Copy “off” link") { copy("perch://quiet/off") }
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("Quiet mode")
            } footer: {
                Text("Quiet mode keeps the pill still: notifications go to 🔔 Recent instead. Low battery still shows.")
            }

            Section {
                Toggle("Volume", isOn: $hudVolume)
                Toggle("Brightness", isOn: $hudBrightness)
                Picker("Style", selection: $hudStyle) {
                    ForEach(HUDModule.Style.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Picker("Colour", selection: $hudTint) {
                    ForEach(HUDModule.Tint.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Replace the macOS indicator", isOn: $hudReplaceSystem)
                    .onChange(of: hudReplaceSystem) { _, on in
                        if on, !SystemHUDReplacer.isTrusted {
                            NotificationCenter.default.post(name: .perchRequestAccessibility, object: nil)
                        }
                    }
                if hudReplaceSystem {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        if SystemHUDReplacer.isTrusted {
                            Label("Active: macOS's own indicator is hidden", systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundStyle(.green)
                        } else {
                            HStack {
                                Label("Waiting for Accessibility permission", systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption).foregroundStyle(.orange)
                                Spacer()
                                Button("Open Accessibility Settings") {
                                    NotificationCenter.default.post(name: .perchRequestAccessibility, object: nil)
                                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("HUDs")
            } footer: {
                Text("Volume and brightness changes show in the island. To hide macOS's own indicator, Perch handles the volume and brightness keys itself, which needs Accessibility permission.")
            }
        }
        .formStyle(.grouped)
    }

    private var modulesTab: some View {
        Form {
            Section("Tabs & activities") {
                ForEach(modules) { ModuleToggle(info: $0) }
            }

            Section {
                Toggle("CPU usage", isOn: $homeCPU)
                Toggle("Memory usage", isOn: $homeMemory)
                Toggle("Free disk space", isOn: $homeDiskSpace)
                Toggle("Download and upload speed", isOn: $homeNetworkSpeed)
            } header: {
                Text("Home")
            } footer: {
                Text("A strip under the Home cards. Click it to open Activity Monitor.")
            }

            Section {
                Toggle("Keep the display on too", isOn: $awakeDisplay)
                Toggle("Stop below 10% battery", isOn: $awakeLowBatteryStop)
            } header: {
                Text("Keep Awake")
            } footer: {
                Text("Start it from the cup on Home, the right-click menu or perch://awake?minutes=60. Changes apply the next time you start it.")
            }

            Section {
                Picker("Remember", selection: $clipboardLimit) {
                    Text("25 items").tag(25)
                    Text("50 items").tag(50)
                    Text("100 items").tag(100)
                    Text("200 items").tag(200)
                }
                .onChange(of: clipboardLimit) { _, _ in
                    NotificationCenter.default.post(name: .perchClipboardSettingsChanged, object: nil)
                }
                Toggle("Keep history after quitting", isOn: $clipboardPersist)
                    .onChange(of: clipboardPersist) { _, _ in
                        NotificationCenter.default.post(name: .perchClipboardSettingsChanged, object: nil)
                    }
                Toggle("Paste right away when you pick an item", isOn: $clipboardPaste)
                if clipboardPaste, !AXIsProcessTrusted() {
                    HStack {
                        Text("Needs Accessibility permission; until then items are only copied.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Allow…") { NotificationCenter.default.post(name: .perchOpenWelcome, object: nil) }
                            .controlSize(.small)
                    }
                }
                Button("Clear Clipboard History…", role: .destructive) { confirmClearClipboard = true }
                    .confirmationDialog("Clear all clipboard history, including pinned items?",
                                        isPresented: $confirmClearClipboard) {
                        Button("Clear", role: .destructive) {
                            NotificationCenter.default.post(name: .perchClearClipboard, object: nil)
                        }
                    }
            } header: {
                Text("Clipboard")
            } footer: {
                Text("⌃⌥V opens it from anywhere. Pinned items are kept beyond the limit. Passwords copied from password managers are never saved, and history stays on this Mac (~/Library/Application Support/Perch/Clipboard).")
            }

            Section {
                Toggle("Add finished downloads to the Shelf", isOn: $downloadsToShelf)
            } header: {
                Text("Downloads")
            } footer: {
                Text("Shows progress for downloads into your Downloads folder from apps that report it to macOS, the same progress Finder shows on the file (Safari and Chrome-based browsers do). macOS may ask once for access to the Downloads folder.")
            }

            Section("Focus") {
                Stepper("Focus length: \(focusMinutes) min", value: $focusMinutes, in: 1...120)
                Stepper("Break length: \(restMinutes) min", value: $restMinutes, in: 1...30)
                Picker("Sound when a session ends", selection: $focusSound) {
                    ForEach(FocusModule.endSounds, id: \.self) { Text($0).tag($0) }
                }
                .onChange(of: focusSound) { _, sound in FocusModule.playEndSound(sound) }
            }

            Section("Shelf") {
                Picker("Clear items after", selection: $shelfAutoClearDays) {
                    Text("1 day").tag(1)
                    Text("3 days").tag(3)
                    Text("1 week").tag(7)
                    Text("1 month").tag(30)
                    Text("Never").tag(0)
                }
            }

            Section {
                ForEach(repos, id: \.self) { path in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text((path as NSString).lastPathComponent)
                            Text((path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            repos.removeAll { $0 == path }
                            DevModule.repoPaths = repos
                        } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                    }
                }
                Button("Add Repository…", action: addRepos)
            } header: {
                Text("Dev repositories")
            } footer: {
                Text(Shell.which("gh") == nil
                     ? "Install the GitHub CLI (brew install gh) and run gh auth login to see CI status."
                     : "CI status comes from your logged-in gh CLI.")
            }
        }
        .formStyle(.grouped)
    }

    private var aiTab: some View {
        Form {
            Section {
                Picker("Provider", selection: $aiProviderID) {
                    ForEach(AIProvider.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .onChange(of: aiProviderID) { _, _ in apiKeyDraft = "" }

                ModelPicker(provider: provider)
                    .id(provider.rawValue)

                if keysSaved.contains(provider) {
                    HStack {
                        Label("\(provider.displayName) key saved", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Spacer()
                        Button("Remove") {
                            SecretStore.set(nil, for: provider.keychainAccount)
                            keyChanged()
                        }
                    }
                } else {
                    HStack {
                        SecureField(provider.keyPlaceholder, text: $apiKeyDraft)
                        Button("Save") {
                            SecretStore.set(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: provider.keychainAccount)
                            apiKeyDraft = ""
                            keyChanged()
                        }
                        .disabled(apiKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            } header: {
                Text("Provider")
            } footer: {
                Text("Press ⌥Space anywhere to open the prompt. \(provider.keyHelp)")
            }
        }
        .formStyle(.grouped)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var provider: AIProvider { AIProvider(rawValue: aiProviderID) ?? .opencodeGo }

    private func keyChanged() {
        keysSaved = Set(AIProvider.allCases.filter { SecretStore.get($0.keychainAccount) != nil })
        NotificationCenter.default.post(name: .perchAPIKeyChanged, object: nil)
    }

    private func addRepos() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Watch"
        panel.message = "Choose git repositories to show in the Dev tab"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !repos.contains(url.path) { repos.append(url.path) }
        DevModule.repoPaths = repos
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let current = SMAppService.mainApp.status == .enabled
        guard enabled != current else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't update: \(error.localizedDescription). Move Perch.app to /Applications and try again."
            launchAtLogin = current
        }
    }
}

private struct ModelPicker: View {
    let provider: AIProvider
    @AppStorage private var model: String

    init(provider: AIProvider) {
        self.provider = provider
        _model = AppStorage(wrappedValue: provider.models[0].id, provider.modelPrefKey)
    }

    var body: some View {
        Picker("Model", selection: $model) {
            ForEach(provider.models, id: \.id) { Text($0.name).tag($0.id) }
        }
    }
}

private struct ModuleToggle: View {
    let info: SettingsView.ModuleInfo
    @AppStorage private var enabled: Bool

    init(info: SettingsView.ModuleInfo) {
        self.info = info
        _enabled = AppStorage(wrappedValue: true, "module.\(info.id).enabled")
    }

    var body: some View {
        Toggle(isOn: $enabled) {
            Label(info.name, systemImage: info.icon)
        }
    }
}

@MainActor
final class SettingsWindowController {
    private let modules: [SettingsView.ModuleInfo]
    private var window: NSWindow?

    init(modules: [SettingsView.ModuleInfo]) { self.modules = modules }

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(modules: modules)))
            w.title = "Perch Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window = w
        }
        NSApp.activate()
        if let window {
            window.fitAndCenter()
            window.makeKeyAndOrderFront(nil)
        }
    }
}
