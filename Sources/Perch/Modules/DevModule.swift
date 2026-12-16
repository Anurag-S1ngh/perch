import SwiftUI

struct ListeningPort: Identifiable, Equatable {
    var id: Int { port }
    let port: Int
    let process: String
    let pid: Int32
}

struct CIRun: Decodable, Equatable {
    let status: String
    let conclusion: String
    let name: String
    let headBranch: String
    let url: String

    var isRunning: Bool { status != "completed" }
    var succeeded: Bool { conclusion == "success" }
}

struct RepoStatus: Identifiable, Equatable {
    var id: String { path }
    let path: String
    var name: String { (path as NSString).lastPathComponent }
    var branch = "?"
    var changes = 0
    var ahead = 0
    var behind = 0
    var ci: CIRun?
    var isValid = true
}

/// Developer glance: local listening ports, git state of chosen repos and
/// their latest GitHub Actions run (via the `gh` CLI, if installed).
@MainActor
final class DevModule: IslandModule {
    @Published private(set) var ports: [ListeningPort] = []
    @Published private(set) var repos: [RepoStatus] = []
    @Published private(set) var lastFinished: (repo: String, run: CIRun)?
    @Published private(set) var hasGH = Shell.which("gh") != nil

    private var pollTask: Task<Void, Never>?
    private var lastCIFetch = Date.distantPast

    /// Processes macOS itself keeps listening; not interesting here.
    private static let systemProcesses: Set<String> = [
        "rapportd", "ControlCenter", "ControlCe", "sharingd", "remoted", "identityservicesd",
        "WiFiAgent", "AirPlayXPCHelper", "launchd", "mDNSResponder", "figma_agent",
    ]

    init() { super.init(id: "dev", name: "Dev", icon: "chevron.left.forwardslash.chevron.right", basePriority: 40) }

    override var expandedHeight: CGFloat { 150 }
    override var isLive: Bool { isFlashing || repos.contains { $0.ci?.isRunning == true } }

    static var repoPaths: [String] {
        get { UserDefaults.standard.stringArray(forKey: Prefs.devRepos) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Prefs.devRepos) }
    }

    override func start() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.isEnabled { await self.poll() }
                let running = self.repos.contains { $0.ci?.isRunning == true }
                let interval: Double = self.isTabVisible ? 4 : (running ? 15 : 60)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    override func tabVisibilityChanged() {
        if isTabVisible { Task { await poll(forceCI: true) } }
    }

    func refreshNow() { Task { await poll(forceCI: true) } }

    /// One poll at a time: overlapping polls (tab opened / refresh during a
    /// background poll) both saw the same CI run finish and both announced it.
    private var isPolling = false

    private func poll(forceCI: Bool = false) async {
        guard !isPolling else { return }
        isPolling = true
        defer { isPolling = false }
        if isTabVisible { ports = await Self.scanPorts() }

        let paths = Self.repoPaths
        var updated: [RepoStatus] = []
        let running = repos.contains { $0.ci?.isRunning == true }
        let ciInterval: TimeInterval = running ? 15 : (isTabVisible ? 30 : 120)
        let fetchCI = hasGH && (forceCI || Date().timeIntervalSince(lastCIFetch) >= ciInterval)
        if fetchCI { lastCIFetch = Date() }

        for path in paths {
            var status = await Self.gitStatus(path)
            let previous = repos.first { $0.path == path }
            if fetchCI, status.isValid {
                status.ci = await Self.latestRun(path)
                if let old = previous?.ci, old.isRunning, let new = status.ci, !new.isRunning {
                    lastFinished = (status.name, new)
                    ToastModule.log(new.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill",
                                    "\(status.name): CI \(new.succeeded ? "passed" : new.conclusion)", new.name)
                    if !ToastModule.isQuiet { flash(for: 8) }
                }
            } else {
                status.ci = previous?.ci
            }
            updated.append(status)
        }
        if updated != repos { repos = updated }
    }

    // MARK: Data sources

    private static func scanPorts() async -> [ListeningPort] {
        guard let out = await Shell.run("lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"])?.stdout else { return [] }
        var result: [Int: ListeningPort] = [:]
        var pid: Int32 = 0
        var command = ""
        for line in out.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0
            case "c": command = value
            case "n":
                guard let portText = value.split(separator: ":").last, let port = Int(portText),
                      !systemProcesses.contains(command) else { continue }
                result[port] = ListeningPort(port: port, process: command, pid: pid)
            default: break
            }
        }
        return result.values.sorted { $0.port < $1.port }
    }

    private static func gitStatus(_ path: String) async -> RepoStatus {
        var status = RepoStatus(path: path)
        guard let out = await Shell.run("git", ["-C", path, "status", "--porcelain=v1", "--branch"]),
              out.status == 0 else {
            status.isValid = false
            return status
        }
        let lines = out.stdout.split(separator: "\n", omittingEmptySubsequences: true)
        if let header = lines.first, header.hasPrefix("## ") {
            var info = header.dropFirst(3)
            // Fresh repo: "## No commits yet on main". Strip the prefix before
            // splitting on spaces, or the branch comes out as "No".
            let fresh = "No commits yet on "
            if info.hasPrefix(fresh) { info = info.dropFirst(fresh.count) }
            let branchPart = info.split(separator: " ").first.map(String.init) ?? ""
            status.branch = branchPart.components(separatedBy: "...").first ?? branchPart
            if let r = info.range(of: #"ahead (\d+)"#, options: .regularExpression) {
                status.ahead = Int(info[r].split(separator: " ").last ?? "") ?? 0
            }
            if let r = info.range(of: #"behind (\d+)"#, options: .regularExpression) {
                status.behind = Int(info[r].split(separator: " ").last ?? "") ?? 0
            }
        }
        status.changes = lines.dropFirst().count
        return status
    }

    private static func latestRun(_ path: String) async -> CIRun? {
        guard let out = await Shell.run("gh", ["run", "list", "--limit", "1",
                                               "--json", "status,conclusion,name,headBranch,url"], cwd: path),
              out.status == 0,
              let runs = try? JSONDecoder().decode([CIRun].self, from: Data(out.stdout.utf8)) else { return nil }
        return runs.first
    }

    func kill(_ port: ListeningPort) {
        Darwin.kill(port.pid, SIGTERM)
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            ports = await Self.scanPorts()
        }
    }

    // MARK: Views

    override func compactLeading() -> AnyView { AnyView(DevCompact(module: self, leading: true)) }
    override func compactTrailing() -> AnyView { AnyView(DevCompact(module: self, leading: false)) }
    override func expanded() -> AnyView { AnyView(DevExpanded(module: self)) }
    override func compactBubble() -> AnyView { AnyView(Spinner().frame(width: 11, height: 11)) }
}

private struct DevCompact: View {
    @ObservedObject var module: DevModule
    let leading: Bool

    var body: some View {
        let running = module.repos.first { $0.ci?.isRunning == true }
        if module.isFlashing, let finished = module.lastFinished {
            if leading {
                HStack(spacing: 6) {
                    Image(systemName: finished.run.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(finished.run.succeeded ? .green : .red)
                    Text(finished.repo).foregroundStyle(.white).lineLimit(1)
                }
                .font(.system(size: 12, weight: .semibold))
            } else {
                Text(finished.run.succeeded ? "CI passed" : "CI \(finished.run.conclusion)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(finished.run.succeeded ? .green : .red)
            }
        } else if let running {
            if leading {
                HStack(spacing: 6) {
                    Spinner().frame(width: 11, height: 11)
                    Text(running.name).foregroundStyle(.white).lineLimit(1)
                }
                .font(.system(size: 12, weight: .semibold))
            } else {
                Text(running.ci?.name ?? "CI")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.yellow)
                    .lineLimit(1)
                    .frame(maxWidth: 110, alignment: .trailing)
            }
        }
    }
}

struct Spinner: View {
    var body: some View {
        TimelineView(.animation) { context in
            let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
            Circle()
                .trim(from: 0.15, to: 0.85)
                .stroke(.yellow, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(angle))
        }
    }
}

private struct DevExpanded: View {
    @ObservedObject var module: DevModule

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "PORTS")
                if module.ports.isEmpty {
                    Text("Nothing listening").font(.system(size: 11)).foregroundStyle(.tertiary)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(module.ports) { PortRow(port: $0, module: module) }
                        }
                    }
                }
            }
            .frame(width: 170, alignment: .leading)

            Rectangle().fill(.white.opacity(0.1)).frame(width: 1)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SectionLabel(text: "REPOS")
                    Spacer()
                    Button { module.refreshNow() } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                if module.repos.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Add git repositories to watch.")
                            .font(.system(size: 11)).foregroundStyle(.tertiary)
                        Button("Open Settings") { NotificationCenter.default.post(name: .perchOpenSettings, object: nil) }
                            .controlSize(.small)
                    }
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(module.repos) { RepoRow(repo: $0, hasGH: module.hasGH) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 4)
    }
}

private struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .tracking(0.8)
            .foregroundStyle(.white.opacity(0.4))
    }
}

private struct PortRow: View {
    let port: ListeningPort
    let module: DevModule
    @State private var hovering = false
    /// First click arms "Stop?"; a second click within 3s actually stops it.
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(.green).frame(width: 5, height: 5)
            Text(verbatim: ":\(port.port)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
            Text(port.process)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if confirming {
                Button {
                    confirming = false
                    module.kill(port)
                } label: {
                    Text("Stop?")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.red))
                }
                .buttonStyle(.plain)
                .help("Click again to stop \(port.process) (pid \(port.pid))")
            } else if hovering {
                Button {
                    confirming = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirming = false }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help("Stop \(port.process) (pid \(port.pid))")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(hovering ? 0.08 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { NSWorkspace.shared.open(URL(string: "http://localhost:\(port.port)")!) }
        .help("Open http://localhost:\(port.port)")
    }
}

private struct RepoRow: View {
    let repo: RepoStatus
    let hasGH: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(repo.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if repo.isValid {
                Label(repo.branch, systemImage: "arrow.triangle.branch")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if repo.changes > 0 {
                    Text("±\(repo.changes)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.orange)
                }
                if repo.ahead > 0 { Text("↑\(repo.ahead)").font(.system(size: 10, weight: .bold)).foregroundStyle(.cyan) }
                if repo.behind > 0 { Text("↓\(repo.behind)").font(.system(size: 10, weight: .bold)).foregroundStyle(.purple) }
            } else {
                Text("not a git repo").font(.system(size: 10)).foregroundStyle(.red)
            }
            Spacer(minLength: 0)
            if let ci = repo.ci {
                Button { if let url = URL(string: ci.url) { NSWorkspace.shared.open(url) } } label: {
                    ciIcon(ci)
                }
                .buttonStyle(.plain)
                .help("\(ci.name) on \(ci.headBranch): \(ci.isRunning ? ci.status : ci.conclusion)")
            } else if !hasGH {
                Image(systemName: "questionmark.circle").foregroundStyle(.tertiary).help("Install the gh CLI for CI status")
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func ciIcon(_ ci: CIRun) -> some View {
        if ci.isRunning {
            Spinner().frame(width: 11, height: 11)
        } else {
            Image(systemName: ci.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ci.succeeded ? .green : .red)
        }
    }
}
