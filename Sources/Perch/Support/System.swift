import AppKit
import Security
import Carbon.HIToolbox

enum Shell {
    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    static func which(_ name: String) -> String? {
        searchPaths.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    struct Output { let status: Int32; let stdout: String }

    static func run(_ tool: String, _ args: [String], cwd: String? = nil, timeout: TimeInterval = 15) async -> Output? {
        guard let executable = which(tool) else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = args
                if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = searchPaths.joined(separator: ":")
                env["GH_NO_UPDATE_NOTIFIER"] = "1"
                env["GIT_OPTIONAL_LOCKS"] = "0"
                process.environment = env
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch {
                    continuation.resume(returning: nil)
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if process.isRunning { process.terminate() }
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: Output(status: process.terminationStatus,
                                                      stdout: String(decoding: data, as: UTF8.self)))
            }
        }
    }
}

struct ScriptResult {
    var string: String?
    var data: Data?
    var errorCode: Int?
}

enum AppleScriptRunner {
    private static let queue = DispatchQueue(label: "local.perch.applescript")
    nonisolated(unsafe) private static var compiled: [String: NSAppleScript] = [:]

    private static func script(for source: String) -> NSAppleScript? {
        if let cached = compiled[source] { return cached }
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        guard script.compileAndReturnError(&error) else { return script }
        if compiled.count >= 64 { compiled.removeAll() }
        compiled[source] = script
        return script
    }

    static func run(_ source: String) async -> ScriptResult {
        await withCheckedContinuation { continuation in
            queue.async {
                var error: NSDictionary?
                let descriptor = script(for: source)?.executeAndReturnError(&error)
                if let error {
                    continuation.resume(returning: ScriptResult(errorCode: error[NSAppleScript.errorNumber] as? Int ?? -1))
                } else {
                    continuation.resume(returning: ScriptResult(string: descriptor?.stringValue, data: descriptor?.data))
                }
            }
        }
    }
}

enum SecretStore {
    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Perch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent("secrets.json")
    }

    private static func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    static func get(_ account: String) -> String? {
        load()[account].flatMap { $0.isEmpty ? nil : $0 }
    }

    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        var dict = load()
        dict[account] = (value?.isEmpty ?? true) ? nil : value
        guard let data = try? JSONEncoder().encode(dict) else { return false }
        do {
            try data.write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }
}

/// Fires when a modifier key (Option by default) is tapped twice on its own, like ⌥ ⌥.
/// Watching other apps' keys needs Accessibility permission; the monitors are reinstalled
/// when that permission changes so it starts working without a relaunch.
@MainActor
final class DoubleTapModifier {
    private let flag: NSEvent.ModifierFlags
    private let handler: () -> Void
    private var monitors: [Any] = []

    /// Max time a single tap may be held, and max gap between the two taps.
    private let maxHold: TimeInterval = 0.3
    private let maxGap: TimeInterval = 0.35

    private var downAt: TimeInterval?
    private var lastTapAt: TimeInterval?
    private var wasDown = false

    init(_ flag: NSEvent.ModifierFlags = .option, handler: @escaping () -> Void) {
        self.flag = flag
        self.handler = handler
        install()
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            // The trust flag updates a moment after the notification.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { self?.install() }
            }
        }
    }

    private func install() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) { monitors.append(m) }
    }

    private func handle(_ event: NSEvent) {
        guard event.type == .flagsChanged else { return reset() } // any other key/click breaks the sequence
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        let isDown = mods.contains(flag)
        defer { wasDown = isDown }

        if mods.subtracting(flag).isEmpty == false { return reset() } // combined with another modifier
        let now = event.timestamp

        if isDown, !wasDown {
            downAt = now
        } else if !isDown, wasDown, let downAt {
            self.downAt = nil
            guard now - downAt <= maxHold else { return reset() }
            if let lastTapAt, now - lastTapAt <= maxGap {
                reset()
                handler()
            } else {
                lastTapAt = now
            }
        }
    }

    private func reset() {
        downAt = nil
        lastTapAt = nil
    }
}

final class HotKey {
    nonisolated(unsafe) private static var handlers: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var handlerInstalled = false
    private var ref: EventHotKeyRef?

    init?(keyCode: Int, modifiers: Int, id: UInt32, handler: @escaping () -> Void) {
        Self.installHandlerIfNeeded()
        let hotKeyID = EventHotKeyID(signature: OSType(0x5052_4348), id: id)
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else { return nil }
        Self.handlers[id] = handler
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
    }

    private static func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let id = hotKeyID.id
            DispatchQueue.main.async { HotKey.handlers[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
