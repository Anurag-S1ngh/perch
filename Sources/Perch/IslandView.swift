import SwiftUI

struct IslandShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let t = topRadius
        let b = max(0, min(bottomRadius, (w - 2 * t) / 2, h - t))
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: t, y: t), control: CGPoint(x: t, y: 0))
        p.addLine(to: CGPoint(x: t, y: h - b))
        p.addQuadCurve(to: CGPoint(x: t + b, y: h), control: CGPoint(x: t, y: h))
        p.addLine(to: CGPoint(x: w - t - b, y: h))
        p.addQuadCurve(to: CGPoint(x: w - t, y: h - b), control: CGPoint(x: w - t, y: h))
        p.addLine(to: CGPoint(x: w - t, y: t))
        p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - t, y: 0))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @ObservedObject var controller: IslandController

    static var expandSpring: Animation { Motion.reduced ? Motion.fade : .spring(response: 0.38, dampingFraction: 0.78) }
    static var collapseSpring: Animation { Motion.reduced ? Motion.fade : .spring(response: 0.28, dampingFraction: 0.92) }
    static var morphSpring: Animation { Motion.reduced ? Motion.fade : .spring(response: 0.32, dampingFraction: 0.84) }

    var body: some View {
        let mode = controller.mode
        let size = displaySize(for: mode)
        let topR = IslandController.topRadius(for: mode)
        let bottomR: CGFloat = mode == .expanded ? 30
            : (controller.notch != nil && mode == .idle ? 10 : min(size.height / 2, 22))
        let shape = IslandShape(topRadius: topR, bottomRadius: bottomR)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                content(mode: mode, size: size)
                    .padding(.horizontal, topR)
                    .offset(x: controller.swipeNudge)
                if controller.isDropTargeted {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(.white.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .padding(EdgeInsets(top: 6, leading: topR + 8, bottom: 8, trailing: topR + 8))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width + topR * 2, height: size.height)
            .compositingGroup()
            .clipShape(shape)
            .background {
                shape
                    .fill(.black)
                    .shadow(color: .black.opacity(mode == .expanded ? 0.42 : 0), radius: 16, y: 8)
            }
            .contentShape(shape)
            .onTapGesture {
                if !controller.isExpanded {
                    controller.setExpanded(true)
                    controller.takeKeyboardFocusFromMouse(deliberate: true)
                }
            }
            .onDrop(of: ShelfModule.dropTypes, isTargeted: $controller.isDropTargeted) { providers in
                (controller.registry.module("shelf") as? ShelfModule)?.handleDrop(providers) ?? false
            }
            .contextMenu { IslandQuickActions(controller: controller) }
            .overlay(alignment: .topTrailing) {
                if mode == .live, let second = controller.registry.secondaryModule {
                    SecondaryBubble(module: second, height: controller.notch?.height ?? size.height) {
                        controller.selectTab(second.expandTab)
                        controller.setExpanded(true, autoSelectTab: false)
                        controller.takeKeyboardFocusFromMouse(deliberate: true)
                    }
                    .offset(x: IslandController.bubbleGap + IslandController.bubbleWidth(height: controller.notch?.height ?? size.height))
                    .transition(.scale(scale: Motion.reduced ? 1 : 0.4, anchor: .leading).combined(with: .opacity))
                }
            }

            Spacer(minLength: 0)
        }
        .frame(width: IslandController.canvas.width, height: IslandController.canvas.height)
        .opacity(controller.isHidden ? 0 : 1)
        .animation(Motion.fade, value: controller.isHidden)
        .animation(mode == .expanded ? Self.expandSpring : Self.collapseSpring, value: mode)
        .animation(Self.morphSpring, value: size)
        .animation(.easeOut(duration: 0.15), value: controller.isDropTargeted)
        .environment(\.colorScheme, .dark)
    }

    private func displaySize(for mode: IslandController.Mode) -> CGSize {
        var size = controller.size(for: mode)
        if controller.isPeeking, mode != .expanded, !Motion.reduced {
            size.width += 16
            size.height += 3
        }
        return size
    }

    @ViewBuilder
    private func content(mode: IslandController.Mode, size: CGSize) -> some View {
        switch mode {
        case .idle:
            let indicators = controller.registry.indicatorModules
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                ForEach(indicators) { module in
                    module.compactBubble()
                        .scaleEffect(0.85)
                        .help(module.name)
                }
            }
            .padding(.horizontal, 10)
            .frame(width: size.width, height: size.height)
            .opacity(size.width >= 70 ? 1 : 0)
            .transition(.opacity)

        case .live:
            if let module = controller.registry.activeModule {
                Group {
                    if let notch = controller.notch, controller.isBelowNotch(module) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: notch.height)
                            HStack(spacing: 8) {
                                module.compactLeading()
                                Spacer(minLength: 8)
                                module.compactTrailing()
                            }
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(maxHeight: .infinity)
                        }
                    } else if let notch = controller.notch {
                        let wing = max(0, (size.width - notch.width) / 2)
                        HStack(spacing: 0) {
                            module.compactLeading()
                                .lineLimit(1)
                                .padding(.leading, 12)
                                .padding(.trailing, 6)
                                .frame(width: wing, alignment: .leading)
                                .clipped()
                            Color.clear.frame(width: notch.width)
                            module.compactTrailing()
                                .lineLimit(1)
                                .padding(.trailing, 12)
                                .padding(.leading, 6)
                                .frame(width: wing, alignment: .trailing)
                                .clipped()
                        }
                    } else {
                        HStack(spacing: 8) {
                            module.compactLeading()
                            Spacer(minLength: 8)
                            module.compactTrailing()
                        }
                        .padding(.horizontal, 12)
                    }
                }
                .frame(width: size.width, height: size.height)
                .id(module.id)
                .transition(.islandContent)
            }

        case .expanded:
            VStack(spacing: 0) {
                Color.clear.frame(height: controller.notchInset)
                ExpandedHeader(controller: controller)
                    .frame(height: IslandController.headerHeight)
                    .zIndex(1) // tooltips hang below the header, over the module content
                ZStack(alignment: .top) {
                    if let module = controller.selectedModule {
                        module.expanded()
                            .frame(height: module.expandedHeight)
                            .id(module.id)
                            .transition(.tabSwap)
                    }
                }
            }
            .padding(.horizontal, 22)
            .frame(width: size.width, height: size.height, alignment: .top)
            .transition(.islandContent)
        }
    }
}

private struct SecondaryBubble: View {
    @ObservedObject var module: IslandModule
    let height: CGFloat
    let open: () -> Void

    var body: some View {
        let shape = IslandShape(topRadius: 6, bottomRadius: height / 2)
        ZStack {
            shape.fill(.black)
            module.compactBubble()
        }
        .frame(width: IslandController.bubbleWidth(height: height), height: height)
        .contentShape(shape)
        .onTapGesture(perform: open)
        .help(module.name)
    }
}

private struct IslandQuickActions: View {
    @ObservedObject var controller: IslandController

    var body: some View {
        let focus = controller.registry.module("focus") as? FocusModule
        let shelf = controller.registry.module("shelf") as? ShelfModule
        let ai = controller.registry.module("ai") as? AIModule
        let awake = controller.registry.module("awake") as? AwakeModule
        let clipboard = controller.registry.module("clipboard") as? ClipboardModule

        if let focus {
            Button(focus.isRunning ? "Pause Focus" : "Start Focus") { focus.startPause() }
        }
        if let awake, awake.isEnabled {
            if awake.isActive {
                Button("Turn Off Keep Awake") { awake.stop() }
            } else {
                Menu("Keep Awake") {
                    ForEach(AwakeModule.durations, id: \.minutes) { option in
                        Button(option.label) { awake.start(minutes: option.minutes) }
                    }
                }
            }
        }
        if let clipboard, clipboard.isEnabled {
            Button("Clipboard History") { controller.toggleClipboard() }
        }
        if let ai, ai.isEnabled {
            Button("New AI Chat") {
                ai.newChat()
                controller.toggleAI()
            }
        }
        if let shelf, !shelf.items.isEmpty {
            Button("Clear Shelf (\(shelf.items.count))") { shelf.clear() }
        }
        Divider()
        Toggle("Quiet Mode", isOn: Binding(
            get: { UserDefaults.standard.bool(forKey: Prefs.quietMode) },
            set: { UserDefaults.standard.set($0, forKey: Prefs.quietMode) }))
        Button("Hide Island for 1 Hour") {
            controller.collapse()
            controller.visibility.snooze(for: 3600)
        }
        Divider()
        Button("Welcome & Permissions…") { NotificationCenter.default.post(name: .perchOpenWelcome, object: nil) }
        Button("Settings…") { NotificationCenter.default.post(name: .perchOpenSettings, object: nil) }
    }
}

private struct BlurFade: ViewModifier {
    let amount: Double
    var scale: Double = 0.05

    func body(content: Content) -> some View {
        content
            .blur(radius: 10 * amount)
            .opacity(1 - amount)
            .scaleEffect(1 - scale * amount, anchor: .top)
    }
}

enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let fade = Animation.easeInOut(duration: 0.2)
}

extension AnyTransition {
    static var islandContent: AnyTransition {
        if Motion.reduced { return .opacity.animation(Motion.fade) }
        return .asymmetric(
            insertion: .modifier(active: BlurFade(amount: 1), identity: BlurFade(amount: 0))
                .animation(.easeOut(duration: 0.22).delay(0.03)),
            removal: .modifier(active: BlurFade(amount: 1), identity: BlurFade(amount: 0))
                .animation(.easeIn(duration: 0.1))
        )
    }

    static var tabSwap: AnyTransition {
        if Motion.reduced { return .opacity.animation(Motion.fade) }
        return .asymmetric(
            insertion: .modifier(active: BlurFade(amount: 1, scale: 0.02), identity: BlurFade(amount: 0, scale: 0.02))
                .animation(.easeOut(duration: 0.18).delay(0.02)),
            removal: .modifier(active: BlurFade(amount: 1, scale: 0.02), identity: BlurFade(amount: 0, scale: 0.02))
                .animation(.easeIn(duration: 0.08))
        )
    }
}

private struct ExpandedHeader: View {
    @ObservedObject var controller: IslandController
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(controller.registry.tabModules.enumerated()), id: \.element.id) { index, module in
                let selected = module.id == controller.selectedModule?.id
                Button {
                    withAnimation(IslandView.morphSpring) { controller.selectTab(module.id) }
                } label: {
                    Image(systemName: module.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 30, height: 22)
                        .foregroundStyle(selected ? .white : .white.opacity(0.42))
                        .background {
                            if selected {
                                Capsule()
                                    .fill(.white.opacity(0.14))
                                    .matchedGeometryEffect(id: "tab", in: selection)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if module.isLive && !selected {
                                Circle().fill(.green).frame(width: 5, height: 5).offset(x: -3, y: 2)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottomTrailing) {
                            if controller.keyboardMode, index < 9 {
                                Text("\(index + 1)")
                                    .font(.system(size: 7.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white.opacity(selected ? 0.8 : 0.45))
                                    .offset(x: -2, y: 1)
                                    .transition(.opacity)
                            }
                        }
                }
                .buttonStyle(.plain)
                .islandTip(module.name, key: index < 9 ? "\(index + 1)" : nil)
            }
            Spacer()
            if let toasts = controller.registry.module("toasts") as? ToastModule {
                RecentMenu(toasts: toasts)
            }
            Text(controller.selectedModule?.name ?? "")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
                .contentTransition(.opacity)
        }
        .padding(.top, 6)
        .animation(Motion.fade, value: controller.keyboardMode)
    }
}

private struct RecentMenu: View {
    @ObservedObject var toasts: ToastModule

    var body: some View {
        Menu {
            if toasts.recent.isEmpty {
                Text("No notifications yet")
            } else {
                ForEach(toasts.recent) { item in
                    Button {} label: {
                        Label("\(item.title)\(item.subtitle.map { " · \($0)" } ?? "") — \(item.date.formatted(date: .omitted, time: .shortened))",
                              systemImage: item.icon)
                    }
                }
                Divider()
                Button("Clear") { toasts.clearRecent() }
            }
            if ToastModule.isQuiet {
                Divider()
                Text("Quiet mode is on")
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: ToastModule.isQuiet ? "bell.slash.fill" : "bell.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 22, height: 22)
                if toasts.unseenCount > 0 {
                    Text("\(min(toasts.unseenCount, 9))")
                        .font(.system(size: 7.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 11, height: 11)
                        .background(Circle().fill(.red))
                        .offset(x: 1, y: 1)
                }
            }
        }
        .plainMenu()
        .fixedSize()
        .onHover { if $0 { toasts.markSeen() } }
        .islandTip("Recent notifications")
    }
}

struct IslandButton: View {
    let icon: String
    var size: CGFloat = 14
    var prominent = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(prominent ? .black : .white)
                .frame(width: size * 2.3, height: size * 2.3)
                .background(Circle().fill(prominent ? .white : .white.opacity(hovering ? 0.18 : 0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// In-island tooltip that matches Perch's dark styling (the native `.help` bubble looks out of place on the black island).
private struct IslandTip: ViewModifier {
    let text: String
    let key: String?

    @State private var shown = false
    @State private var pending: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                pending?.cancel()
                if inside {
                    let work = DispatchWorkItem { withAnimation(.easeOut(duration: 0.14)) { shown = true } }
                    pending = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
                } else {
                    withAnimation(.easeIn(duration: 0.08)) { shown = false }
                }
            }
            .onDisappear { pending?.cancel(); shown = false }
            .overlay {
                GeometryReader { geo in
                    if shown {
                        bubble
                            .fixedSize()
                            .frame(width: geo.size.width) // centred under the control
                            .offset(y: geo.size.height + 6)
                            .transition(Motion.reduced ? .opacity
                                : .opacity.combined(with: .offset(y: -3)))
                    }
                }
                .allowsHitTesting(false)
            }
            .zIndex(shown ? 10 : 0) // draw above neighbouring controls
            .accessibilityHint(text)
    }

    private var bubble: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
            if let key {
                Text(key)
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(minWidth: 15, minHeight: 15)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(0.12)))
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, key == nil ? 9 : 4)
        .padding(.vertical, key == nil ? 5 : 3)
        .background(Capsule().fill(Color(white: 0.15)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
    }
}

extension View {
    /// Styled hover tooltip for controls inside the island. Shows below the view.
    func islandTip(_ text: String, key: String? = nil) -> some View {
        modifier(IslandTip(text: text, key: key))
    }
}

struct CopyButton: View {
    var size: CGFloat = 10
    var label: String? = nil
    let copy: () -> Void
    @State private var copied = false

    var body: some View {
        Button {
            copy()
            withAnimation(Motion.fade) { copied = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation(Motion.fade) { copied = false }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: size, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                if let label { Text(copied ? "Copied" : label).font(.system(size: size, weight: .semibold)) }
            }
            .foregroundStyle(copied ? .green : .white.opacity(0.7))
            .padding(.horizontal, label == nil ? 0 : 7)
            .frame(minWidth: size * 2.3, minHeight: size * 2.3)
            .background(Capsule().fill(.white.opacity(0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Copy")
    }
}

extension TimeInterval {
    var clock: String {
        let s = Int(self.rounded(.down))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension View {
    func plainMenu() -> some View {
        menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }
}
