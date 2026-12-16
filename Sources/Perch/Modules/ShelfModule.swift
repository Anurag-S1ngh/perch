import SwiftUI
import UniformTypeIdentifiers
import QuickLook

struct ShelfItem: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case file, link, text }

    var id = UUID()
    let kind: Kind
    /// File path, URL string or the text itself.
    let value: String
    /// When it was dropped (nil for items saved by older versions).
    var added: Date? = Date()

    var fileURL: URL? { kind == .file ? URL(fileURLWithPath: value) : nil }

    /// What sharing/AirDrop should send.
    var shareItem: Any {
        switch kind {
        case .file: return URL(fileURLWithPath: value)
        case .link: return URL(string: value) as Any? ?? value
        case .text: return value
        }
    }

    var title: String {
        switch kind {
        case .file: return (value as NSString).lastPathComponent
        case .link: return URL(string: value)?.host() ?? value
        case .text:
            let line = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? value
            return String(line.prefix(60))
        }
    }

    var fileExists: Bool { kind != .file || FileManager.default.fileExists(atPath: value) }

    func itemProvider() -> NSItemProvider {
        switch kind {
        case .file: return NSItemProvider(contentsOf: URL(fileURLWithPath: value)) ?? NSItemProvider()
        case .link: return URL(string: value).map { NSItemProvider(object: $0 as NSURL) } ?? NSItemProvider()
        case .text: return NSItemProvider(object: value as NSString)
        }
    }
}

/// Temporary holding area: drop files, links or text on the island,
/// drag them back out later.
@MainActor
final class ShelfModule: IslandModule {
    static let dropTypes: [UTType] = [.fileURL, .url, .plainText]
    private static let storageKey = "shelf.items"

    @Published private(set) var items: [ShelfItem] = []
    @Published private(set) var lastAdded: ShelfItem?
    /// File shown in Quick Look (nil = closed).
    @Published var previewURL: URL?
    /// Tile under the pointer, for Space → Quick Look.
    var hoveredItemID: UUID?

    init() { super.init(id: "shelf", name: "Shelf", icon: "tray.full.fill", basePriority: 20) }

    override var expandedHeight: CGFloat { 118 }

    override func start() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([ShelfItem].self, from: data) {
            items = saved.filter(\.fileExists)
        }
        // Auto-clear: drop items older than the chosen number of days (0 = never).
        let days = UserDefaults.standard.integer(forKey: Prefs.shelfAutoClearDays)
        if days > 0 {
            let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
            let before = items.count
            items = items.map { var item = $0; if item.added == nil { item.added = Date() }; return item }
                .filter { ($0.added ?? Date()) > cutoff }
            if items.count != before { save() }
        }
    }

    /// Quick Look the hovered file (or the newest one). Returns false if there's nothing to preview.
    @discardableResult
    func quickLookHovered() -> Bool {
        if previewURL != nil { previewURL = nil; return true } // Space again closes it
        let item = items.first { $0.id == hoveredItemID && $0.kind == .file } ?? items.first { $0.kind == .file }
        guard let url = item?.fileURL else { return false }
        previewURL = url
        return true
    }

    func airDrop(_ item: ShelfItem) {
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: [item.shareItem])
    }

    func add(_ item: ShelfItem) {
        items.removeAll { $0.kind == item.kind && $0.value == item.value }
        items.insert(item, at: 0)
        lastAdded = item
        save()
        if !isTabVisible { flash(for: 2.5) }
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    func open(_ item: ShelfItem) {
        switch item.kind {
        case .file: NSWorkspace.shared.open(URL(fileURLWithPath: item.value))
        case .link: if let url = URL(string: item.value) { NSWorkspace.shared.open(url) }
        case .text: copy(item)
        }
    }

    func copy(_ item: ShelfItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.kind {
        case .file: pb.writeObjects([URL(fileURLWithPath: item.value) as NSURL])
        case .link, .text: pb.setString(item.value, forType: .string)
        }
    }

    func reveal(_ item: ShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.value)])
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                handled = true
                _ = provider.loadObject(ofClass: NSURL.self) { [weak self] object, _ in
                    guard let url = (object as? NSURL) as URL? else { return }
                    let item = url.isFileURL
                        ? ShelfItem(kind: .file, value: url.path)
                        : ShelfItem(kind: .link, value: url.absoluteString)
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.add(item) } }
                }
            } else if provider.canLoadObject(ofClass: NSString.self) {
                handled = true
                _ = provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
                    guard let text = object as? String, !text.isEmpty else { return }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isLink = URL(string: trimmed)?.scheme?.hasPrefix("http") == true && !trimmed.contains(" ")
                    let item = ShelfItem(kind: isLink ? .link : .text, value: isLink ? trimmed : text)
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.add(item) } }
                }
            }
        }
        return handled
    }

    override func compactLeading() -> AnyView {
        AnyView(
            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill").foregroundStyle(.cyan)
                Text("Added to Shelf").foregroundStyle(.white)
            }
            .font(.system(size: 12, weight: .semibold))
        )
    }

    override func compactTrailing() -> AnyView {
        AnyView(ShelfCount(module: self))
    }

    override func expanded() -> AnyView { AnyView(ShelfExpanded(module: self)) }
}

private struct ShelfCount: View {
    @ObservedObject var module: ShelfModule
    var body: some View {
        Text("\(module.items.count)")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(.cyan))
    }
}

private struct ShelfExpanded: View {
    @ObservedObject var module: ShelfModule

    var body: some View {
        content.quickLookPreview($module.previewURL)
    }

    @ViewBuilder
    private var content: some View {
        if module.items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.white.opacity(0.4))
                Text("Drop files, links or text on the island")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.white.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            )
            .padding(.bottom, 4)
        } else {
            VStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(module.items) { item in
                            ShelfTile(item: item, module: module)
                        }
                    }
                }
                HStack {
                    Text("Drag out to use · click to open · Space to preview · right-click for more")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("Clear") { withAnimation { module.clear() } }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ShelfTile: View {
    let item: ShelfItem
    @ObservedObject var module: ShelfModule
    @State private var hovering = false
    @State private var copied = false

    private func confirmCopied() {
        withAnimation(Motion.fade) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(Motion.fade) { copied = false }
        }
    }

    var body: some View {
        VStack(spacing: 5) {
            icon.frame(width: 38, height: 38)
            Text(item.title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(height: 26, alignment: .top)
        }
        .padding(6)
        .frame(width: 80, height: 86)
        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(hovering ? 0.12 : 0.06)))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { withAnimation { module.remove(item) } } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .padding(3)
            }
        }
        .overlay {
            if copied {
                Label("Copied", systemImage: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(.green))
                    .transition(.opacity.combined(with: .scale(scale: Motion.reduced ? 1 : 0.8)))
            }
        }
        .onHover { inside in
            hovering = inside
            if inside { module.hoveredItemID = item.id } else if module.hoveredItemID == item.id { module.hoveredItemID = nil }
        }
        .onTapGesture {
            module.open(item)
            if item.kind == .text { confirmCopied() } // clicking text copies it
        }
        .onDrag { item.itemProvider() }
        .contextMenu {
            Button("Open") { module.open(item) }
            if let url = item.fileURL {
                Button("Quick Look") { module.previewURL = url }
                Button("Show in Finder") { module.reveal(item) }
            }
            if item.kind != .text { Button("AirDrop…") { module.airDrop(item) } }
            switch item.kind {
            case .file: ShareLink("Share…", item: URL(fileURLWithPath: item.value))
            case .link: if let url = URL(string: item.value) { ShareLink("Share…", item: url) }
            case .text: ShareLink("Share…", item: item.value)
            }
            Button("Copy") {
                module.copy(item)
                confirmCopied()
            }
            Divider()
            Button("Remove") { module.remove(item) }
        }
        .help(item.kind == .text ? item.value : item.title)
    }

    @ViewBuilder
    private var icon: some View {
        switch item.kind {
        case .file:
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.value)).resizable().scaledToFit()
        case .link:
            Image(systemName: "link").font(.system(size: 20, weight: .semibold)).foregroundStyle(.cyan)
        case .text:
            Image(systemName: "text.alignleft").font(.system(size: 20, weight: .semibold)).foregroundStyle(.yellow)
        }
    }
}
