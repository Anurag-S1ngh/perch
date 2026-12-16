import Foundation
import Security
import Carbon.HIToolbox

// MARK: Shell

/// Runs command-line tools off the main thread. GUI apps get a minimal
/// PATH, so tools are resolved from the usual install locations.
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
                env["GIT_OPTIONAL_LOCKS"] = "0" // never fight the user's own git commands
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

// MARK: AppleScript

struct ScriptResult {
    var string: String?
    var data: Data?
    var errorCode: Int?
}

/// NSAppleScript isn't thread-safe; everything runs on one serial queue.
enum AppleScriptRunner {
    private static let queue = DispatchQueue(label: "local.perch.applescript")

    static func run(_ source: String) async -> ScriptResult {
        await withCheckedContinuation { continuation in
            queue.async {
                var error: NSDictionary?
                let descriptor = NSAppleScript(source: source)?.executeAndReturnError(&error)
                if let error {
                    continuation.resume(returning: ScriptResult(errorCode: error[NSAppleScript.errorNumber] as? Int ?? -1))
                } else {
                    continuation.resume(returning: ScriptResult(string: descriptor?.stringValue, data: descriptor?.data))
                }
            }
        }
    }
}

// MARK: Secrets

/// API keys, stored in a private file (~/Library/Application Support/Perch/
/// secrets.json, readable only by your user), like CLI tools such as OpenCode do.
///
/// Not the Keychain: without an Apple Team ID, macOS ties Keychain items to
/// each exact build, so every rebuild would ask for your login password.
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

// MARK: Global hotkey

/// System-wide shortcut via Carbon (no Accessibility permission needed).
final class HotKey {
    nonisolated(unsafe) private static var handlers: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var handlerInstalled = false
    private var ref: EventHotKeyRef?

    init?(keyCode: Int, modifiers: Int, id: UInt32, handler: @escaping () -> Void) {
        Self.installHandlerIfNeeded()
        let hotKeyID = EventHotKeyID(signature: OSType(0x5052_4348), id: id) // 'PRCH'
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
