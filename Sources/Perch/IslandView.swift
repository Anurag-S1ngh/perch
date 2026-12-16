import SwiftUI

/// Island outline: flat top flush with the screen edge, small concave
/// "ears" where it meets the edge, rounded bottom corners.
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

    /// Opening: a little overshoot so the island feels like it breathes out.
    static var expandSpring: Animation { Motion.reduced ? Motion.fade : .spring(response: 0.48, dampingFraction: 0.74) }
    /// Closing and live changes: quicker and settled, no wobble.
    static var collapseSpring: Animation { Motion.reduced ? Motion.fade : .spring(response: 0.36, dampingFraction: 0.9) }
    /// Tab switches, hover peek, width tweaks.
    static var morphSpring: Animation { Motion.reduced ? Motion.fade : .spring(response: 0.4, dampingFraction: 0.82) }

    var body: some View {
        let mode = controller.mode
        let size = displaySize(for: mode)
        let topR = IslandController.topRadius(for: mode)
        let bottomR: CGFloat = mode == .expanded ? 30 : min(size.height / 2, 22)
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
            // Shadow on the plain shape only: much cheaper to redraw every
            // frame than shadowing the whole composited content.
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
            // A second live activity rides alongside as a small bubble.
            .overlay(alignment: .topTrailing) {
                if mode == .live, let second = controller.registry.secondaryModule {
                    SecondaryBubble(module: second, height: size.height) {
                        controller.selectTab(second.id)
                        controller.setExpanded(true, autoSelectTab: false)
                        controller.takeKeyboardFocusFromMouse(deliberate: true)
                    }
                    .offset(x: IslandController.bubbleGap + IslandController.bubbleWidth(height: size.height))
                    .transition(.scale(scale: Motion.reduced ? 1 : 0.4, anchor: .leading).combined(with: .opacity))
                }
            }

            Spacer(minLength: 0)
        }
        .frame(width: IslandController.canvas.width, height: IslandController.canvas.height)
        // Get out of the way during full-screen video, screen sharing or a snooze.
        .opacity(controller.isHidden ? 0 : 1)
        .animation(Motion.fade, value: controller.isHidden)
        // Inner modifier wins when both change, so mode changes use their own spring.
        .animation(mode == .expanded ? Self.expandSpring : Self.collapseSpring, value: mode)
        .animation(Self.morphSpring, value: size)
        .animation(.easeOut(duration: 0.15), value: controller.isDropTargeted)
        .environment(\.colorScheme, .dark)
    }

    /// Island size, grown slightly while the pointer hovers the collapsed pill.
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
            Color.clear

        case .live:
            if let module = controller.registry.activeModule {
                HStack(spacing: 8) {
                    module.compactLeading()
                    Spacer(minLength: 8)
                    module.compactTrailing()
                }
                .padding(.horizontal, 12)
                .frame(width: size.width, height: size.height)
                .id(module.id)
                .transition(.islandContent)
            }

        case .expanded:
            VStack(spacing: 0) {
                ExpandedHeader(controller: controller)
                    .frame(height: IslandController.headerHeight)
                // ZStack, not VStack: old and new tab overlap while they
                // cross-fade instead of stacking and making the layout jump.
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
            // Laid out at full size and revealed by the growing shape,
            // so text never reflows mid-animation.
            .frame(width: size.width, height: size.height, alignment: .top)
            .transition(.islandContent)
        }
    }
}

/// Second live activity, shown as a small island beside the main pill.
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

/// Right-click menu on the pill.
private struct IslandQuickActions: View {
    @ObservedObject var controller: IslandController

    var body: some View {
        let focus = controller.registry.module("focus") as? FocusModule
        let shelf = controller.registry.module("shelf") as? ShelfModule
        let ai = controller.registry.module("ai") as? AIModule

        if let focus {
            Button(focus.isRunning ? "Pause Focus" : "Start Focus") { focus.startPause() }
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

/// Blur + fade + slight scale from the top edge.
private struct BlurFade: ViewModifier {
    let amount: Double // 0 = shown, 1 = hidden
    var scale: Double = 0.05

    func body(content: Content) -> some View {
        content
            .blur(radius: 10 * amount)
            .opacity(1 - amount)
            .scaleEffect(1 - scale * amount, anchor: .top)
    }
}

/// Honours System Settings › Accessibility › Display › Reduce motion.
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let fade = Animation.easeInOut(duration: 0.2)
}

extension AnyTransition {
    /// Content appears just after the shape starts growing and leaves
    /// quickly as it shrinks, so it never looks squeezed.
    static var islandContent: AnyTransition {
        if Motion.reduced { return .opacity.animation(Motion.fade) }
        return .asymmetric(
            insertion: .modifier(active: BlurFade(amount: 1), identity: BlurFade(amount: 0))
                .animation(.easeOut(duration: 0.3).delay(0.07)),
            removal: .modifier(active: BlurFade(amount: 1), identity: BlurFade(amount: 0))
                .animation(.easeIn(duration: 0.12))
        )
    }

    static var tabSwap: AnyTransition {
        if Motion.reduced { return .opacity.animation(Motion.fade) }
        return .asymmetric(
            insertion: .modifier(active: BlurFade(amount: 1, scale: 0.02), identity: BlurFade(amount: 0, scale: 0.02))
                .animation(.easeOut(duration: 0.24).delay(0.04)),
            removal: .modifier(active: BlurFade(amount: 1, scale: 0.02), identity: BlurFade(amount: 0, scale: 0.02))
                .animation(.easeIn(duration: 0.1))
        )
    }
}

/// Tab strip across the top of the expanded island.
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
                            // One highlight that slides between tabs.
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
                        // Number hint while the island has keyboard focus.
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
                .help(index < 9 ? "\(module.name)  (\(index + 1))" : module.name)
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

/// 🔔 with an unseen count; lists recent island notifications.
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
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { if $0 { toasts.markSeen() } }
        .help("Recent notifications")
    }
}


// MARK: Shared bits

/// Small pill-style icon button used across modules.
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

/// Copy button that confirms with a green checkmark for a moment.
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
    /// 1:05 or 1:02:03
    var clock: String {
        let s = Int(self.rounded(.down))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
