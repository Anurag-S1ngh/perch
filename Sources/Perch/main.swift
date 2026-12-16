import AppKit

// `Perch --store-key opencode-go|anthropic` reads a key from stdin and saves it
// to Perch's private secrets file (see SecretStore).
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--store-key"), i + 1 < args.count {
    guard let provider = AIProvider(rawValue: args[i + 1]) else {
        FileHandle.standardError.write(Data("Unknown provider. Use: \(AIProvider.allCases.map(\.rawValue).joined(separator: ", "))\n".utf8))
        exit(2)
    }
    let key = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty, SecretStore.set(key, for: provider.keychainAccount) else {
        FileHandle.standardError.write(Data("Couldn't save the key.\n".utf8))
        exit(1)
    }
    print("Saved \(provider.displayName) key.")
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu-bar app, no Dock icon
    app.run()
}
