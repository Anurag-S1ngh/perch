import SwiftUI
import Combine

/// Base class for every island feature (battery, focus, shelf, media, …).
///
/// - Override `isLive` to claim the collapsed island with a compact view.
/// - Call `flash(for:)` for short-lived moments (charger plugged in, CI finished).
/// - Override the view builders. Views should observe the module themselves.
@MainActor
class IslandModule: ObservableObject, Identifiable {
    let id: String
    let name: String
    let icon: String
    let basePriority: Int

    @Published private(set) var isFlashing = false
    /// True while this module's tab is on screen in the expanded island.
    @Published var isTabVisible = false {
        didSet { if isTabVisible != oldValue { tabVisibilityChanged() } }
    }

    private var flashTask: Task<Void, Never>?

    init(id: String, name: String, icon: String, basePriority: Int) {
        self.id = id
        self.name = name
        self.icon = icon
        self.basePriority = basePriority
    }

    /// Whether the module wants the collapsed island right now.
    var isLive: Bool { isFlashing }
    /// Higher wins when several modules are live. Flashes jump the queue.
    var priority: Int { isFlashing ? basePriority + 100 : basePriority }
    var hasTab: Bool { true }
    var expandedHeight: CGFloat { 150 }
    /// Override for a wider expanded island. nil = default width.
    var expandedWidth: CGFloat? { nil }
    /// Override for a taller live view (e.g. two-line notifications). nil = menu bar height.
    var compactHeight: CGFloat? { nil }
    /// Override for a wider live view. nil = default live width.
    var compactWidth: CGFloat? { nil }
    var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "module.\(id).enabled") as? Bool ?? true
    }

    func start() {}
    func tabVisibilityChanged() {}

    func flash(for seconds: Double) {
        isFlashing = true
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.isFlashing = false
        }
    }

    func compactLeading() -> AnyView { AnyView(EmptyView()) }
    func compactTrailing() -> AnyView { AnyView(EmptyView()) }
    func expanded() -> AnyView { AnyView(EmptyView()) }
    /// Tiny view for the side bubble when this is the *second* live activity.
    func compactBubble() -> AnyView {
        AnyView(Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white))
    }
}

@MainActor
final class ModuleRegistry: ObservableObject {
    @Published private(set) var modules: [IslandModule] = []
    private var subscriptions: [String: AnyCancellable] = [:]

    func register(_ module: IslandModule) {
        modules.append(module)
        subscriptions[module.id] = module.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        module.start()
    }

    func module(_ id: String) -> IslandModule? { modules.first { $0.id == id } }

    var tabModules: [IslandModule] { modules.filter { $0.hasTab && $0.isEnabled } }

    /// The module that currently owns the collapsed island.
    var activeModule: IslandModule? {
        modules.filter { $0.isEnabled && $0.isLive }.max { $0.priority < $1.priority }
    }

    /// A second ongoing activity, shown as a bubble beside the pill (like the
    /// iPhone's split island). Short-lived notifications and HUDs don't count.
    var secondaryModule: IslandModule? {
        let active = activeModule
        return modules
            .filter { $0.isEnabled && $0.isLive && $0 !== active && !["toasts", "hud"].contains($0.id) }
            .max { $0.priority < $1.priority }
    }
}

extension Notification.Name {
    static let perchOpenSettings = Notification.Name("perchOpenSettings")
    static let perchAPIKeyChanged = Notification.Name("perchAPIKeyChanged")
    static let perchRequestAccessibility = Notification.Name("perchRequestAccessibility")
    static let perchOpenWelcome = Notification.Name("perchOpenWelcome")
}
