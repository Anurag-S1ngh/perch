import SwiftUI

@MainActor
final class DownloadsModule: IslandModule {
    struct Item: Identifiable, Equatable {
        let id: ObjectIdentifier
        var name: String
        var fraction: Double?
        var bytes: Int64
        var receiving: Bool
    }

    struct Finished: Equatable {
        let name: String
        let url: URL?
        let receiving: Bool
        let date: Date
    }

    private static let partialExtensions = ["crdownload", "download", "part", "partial", "opdownload"]

    @Published private(set) var items: [Item] = []
    @Published private(set) var finished: Finished?

    private let shelf: ShelfModule
    private var tracked: [ObjectIdentifier: Progress] = [:]
    private var finishing: [ObjectIdentifier: Item] = [:]
    private var subscriber: Any?
    private var ticker: Timer?
    private var addedToShelf = false
    private var recentlyFinished: [String: Date] = [:]

    init(shelf: ShelfModule) {
        self.shelf = shelf
        super.init(id: "downloads", name: "Downloads", icon: "arrow.down.circle.fill", basePriority: 65)
    }

    override var hasTab: Bool { false }
    override var isLive: Bool { isFlashing || !items.isEmpty }
    override var compactWidth: CGFloat? { 340 }
    override var notchWing: CGFloat { 140 }
    override var prefersBelowNotch: Bool { items.isEmpty && finished != nil }
    override var expandTab: String { items.isEmpty && addedToShelf && shelf.isEnabled ? "shelf" : "home" }

    var totalFraction: Double? {
        let known = items.compactMap(\.fraction)
        guard !known.isEmpty else { return nil }
        return known.reduce(0, +) / Double(known.count)
    }

    override func start() {
        guard let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        subscriber = Progress.addSubscriber(forFileURL: folder) { [weak self] progress in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.began(progress) } }
            return { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(progress) } }
            }
        }
    }

    private static func fileURL(of progress: Progress) -> URL? {
        progress.fileURL ?? progress.userInfo[.fileURLKey] as? URL
    }

    private static func operationKind(of progress: Progress) -> String? {
        let value = progress.userInfo[.fileOperationKindKey]
        return (value as? Progress.FileOperationKind)?.rawValue ?? value as? String
    }

    private static func finalURL(for url: URL) -> URL {
        Self.partialExtensions.contains(url.pathExtension.lowercased()) ? url.deletingPathExtension() : url
    }

    private func began(_ progress: Progress) {
        guard isEnabled else { return }
        let kind = Self.operationKind(of: progress)
        guard kind == Progress.FileOperationKind.downloading.rawValue
                || kind == Progress.FileOperationKind.receiving.rawValue else { return }
        tracked[ObjectIdentifier(progress)] = progress
        addedToShelf = false
        refresh()
        startTicker()
    }

    private func ended(_ progress: Progress) {
        let key = ObjectIdentifier(progress)
        guard tracked.removeValue(forKey: key) != nil else { return }
        let fraction = progress.totalUnitCount > 0 ? progress.fractionCompleted : nil
        let cancelled = progress.isCancelled
        let receiving = Self.operationKind(of: progress) == Progress.FileOperationKind.receiving.rawValue
        let url = Self.fileURL(of: progress)
        if !cancelled, var last = items.first(where: { $0.id == key }) {
            last.fraction = fraction.map { _ in 1 }
            finishing[key] = last
        }
        refresh()
        if tracked.isEmpty { stopTicker() }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            self.finishing[key] = nil
            self.complete(url: url, fraction: fraction, cancelled: cancelled, receiving: receiving)
            self.refresh()
        }
    }

    private func complete(url: URL?, fraction: Double?, cancelled: Bool, receiving: Bool) {
        let candidate = url.map(Self.finalURL)
        let existing = [candidate, url].compactMap { $0 }.first {
            FileManager.default.fileExists(atPath: $0.path) && !Self.partialExtensions.contains($0.pathExtension.lowercased())
        }
        if existing == nil, cancelled || (fraction ?? 0) < 0.99 { return }
        let name = (existing ?? candidate)?.lastPathComponent ?? "File"

        let dedupeKey = (existing ?? candidate)?.path ?? name
        recentlyFinished = recentlyFinished.filter { Date().timeIntervalSince($0.value) < 30 }
        guard recentlyFinished[dedupeKey] == nil else { return }
        recentlyFinished[dedupeKey] = Date()

        finished = Finished(name: name, url: existing, receiving: receiving, date: Date())
        if let existing, UserDefaults.standard.bool(forKey: Prefs.downloadsToShelf), shelf.isEnabled {
            shelf.add(ShelfItem(kind: .file, value: existing.path), flash: false)
            addedToShelf = true
        }
        ToastModule.log("arrow.down.circle.fill", receiving ? "Received" : "Downloaded", name)
        if !ToastModule.isQuiet { flash(for: 5) }
    }

    func revealFinished() {
        guard let url = finished?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func refresh() {
        let next = tracked.map { key, progress -> Item in
            let url = Self.fileURL(of: progress)
            let name = url.map { Self.finalURL(for: $0).lastPathComponent } ?? "Download"
            let fraction = progress.totalUnitCount > 0 ? min(1, max(0, progress.fractionCompleted)) : nil
            return Item(id: key, name: name, fraction: fraction, bytes: max(0, progress.completedUnitCount),
                        receiving: Self.operationKind(of: progress) == Progress.FileOperationKind.receiving.rawValue)
        }
        let all = (next + finishing.values).sorted { $0.name < $1.name }
        if all != items { items = all }
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    override func compactLeading() -> AnyView { AnyView(DownloadsCompactLeading(module: self)) }
    override func compactTrailing() -> AnyView { AnyView(DownloadsCompactTrailing(module: self)) }
    override func compactBubble() -> AnyView { AnyView(DownloadsBubble(module: self)) }
}

private struct DownloadsCompactLeading: View {
    @ObservedObject var module: DownloadsModule

    var body: some View {
        HStack(spacing: 6) {
            if module.items.isEmpty, let finished = module.finished {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .symbolEffect(.bounce, value: finished.date)
                Text(finished.receiving ? "Received" : "Downloaded")
                    .foregroundStyle(.white)
                    .fixedSize()
                Text(finished.name)
                    .foregroundStyle(.white.opacity(0.6))
                    .truncationMode(.middle)
            } else {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                if module.items.count == 1, let item = module.items.first {
                    Text(item.name)
                        .foregroundStyle(.white)
                        .truncationMode(.middle)
                } else {
                    Text("\(module.items.count) downloads").foregroundStyle(.white)
                }
            }
        }
        .lineLimit(1)
        .font(.system(size: 12, weight: .semibold))
    }
}

private struct DownloadsCompactTrailing: View {
    @ObservedObject var module: DownloadsModule

    var body: some View {
        if module.items.isEmpty, let finished = module.finished {
            Group {
                if let url = finished.url {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 18, height: 18)
                        .onTapGesture { module.revealFinished() }
                        .help("Show in Finder")
                }
            }
        } else {
            HStack(spacing: 6) {
                if let fraction = module.totalFraction {
                    Text("\(Int((fraction * 100).rounded(.down)))%")
                } else if let item = module.items.first {
                    Text(DownloadsModule.size(item.bytes))
                }
                ProgressRing(progress: module.totalFraction ?? 0.08, tint: .blue, lineWidth: 2.5)
                    .frame(width: 13, height: 13)
            }
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.85))
            .fixedSize()
        }
    }
}

private struct DownloadsBubble: View {
    @ObservedObject var module: DownloadsModule

    var body: some View {
        if module.items.isEmpty {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.green)
        } else {
            ProgressRing(progress: module.totalFraction ?? 0.08, tint: .blue, lineWidth: 2.5)
                .frame(width: 13, height: 13)
        }
    }
}
