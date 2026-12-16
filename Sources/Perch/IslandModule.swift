import SwiftUI
import Combine

@MainActor
class IslandModule: ObservableObject, Identifiable {
    let id: String
    let name: String
    let icon: String
    let basePriority: Int

    @Published private(set) var isFlashing = false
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

    var isLive: Bool { isFlashing }
    var priority: Int { isFlashing ? basePriority + 100 : basePriority }
    var hasTab: Bool { true }
    var expandedHeight: CGFloat { 150 }
    var expandedWidth: CGFloat? { nil }
    var compactHeight: CGFloat? { nil }
    var compactWidth: CGFloat? { nil }
    var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "module.\(id).enabled") as? Bool ?? true
    }
    var showsIndicator: Bool { false }
    var notchWing: CGFloat { 110 }
    var prefersBelowNotch: Bool { false }
    var expandTab: String { hasTab ? id : "home" }

    func start() {}
    func tabVisibilityChanged() {}
    func handleKey(_ code: UInt16, controller: IslandController) -> Bool { false }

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

    var activeModule: IslandModule? {
        modules.filter { $0.isEnabled && $0.isLive }.max { $0.priority < $1.priority }
    }

    var secondaryModule: IslandModule? {
        let active = activeModule
        return modules
            .filter { $0.isEnabled && ($0.isLive || $0.showsIndicator) && $0 !== active && !["toasts", "hud"].contains($0.id) }
            .max { $0.priority < $1.priority }
    }

    var indicatorModules: [IslandModule] { modules.filter { $0.isEnabled && $0.showsIndicator } }
}

extension Notification.Name {
    static let perchOpenSettings = Notification.Name("perchOpenSettings")
    static let perchAPIKeyChanged = Notification.Name("perchAPIKeyChanged")
    static let perchRequestAccessibility = Notification.Name("perchRequestAccessibility")
    static let perchOpenWelcome = Notification.Name("perchOpenWelcome")
    static let perchClipboardSettingsChanged = Notification.Name("perchClipboardSettingsChanged")
    static let perchClearClipboard = Notification.Name("perchClearClipboard")
}
