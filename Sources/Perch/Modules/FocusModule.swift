import SwiftUI

/// Pomodoro-style focus timer. Live while running or paused.
@MainActor
final class FocusModule: IslandModule {
    enum Phase { case focus, rest }

    @Published private(set) var phase: Phase = .focus
    @Published private(set) var endDate: Date?
    @Published private(set) var pausedRemaining: TimeInterval?
    /// Focus sessions completed today (persisted; resets at midnight).
    var sessions: Int {
        let d = UserDefaults.standard
        guard let day = d.object(forKey: Self.sessionsDayKey) as? Date,
              Calendar.current.isDateInToday(day) else { return 0 }
        return d.integer(forKey: Self.sessionsKey)
    }

    private static let sessionsKey = "focus.sessionsToday"
    private static let sessionsDayKey = "focus.sessionsDay"

    private func recordSession() {
        let d = UserDefaults.standard
        d.set(sessions + 1, forKey: Self.sessionsKey) // `sessions` is 0 on a new day
        d.set(Date(), forKey: Self.sessionsDayKey)
        objectWillChange.send()
    }
    @Published private(set) var justFinished: Phase?

    private var ticker: Timer?

    init() { super.init(id: "focus", name: "Focus", icon: "timer", basePriority: 80) }

    override var expandedHeight: CGFloat { 120 }
    override var isLive: Bool { isFlashing || endDate != nil || pausedRemaining != nil }

    var focusMinutes: Int { max(1, UserDefaults.standard.integer(forKey: Prefs.focusMinutes)) }
    var restMinutes: Int { max(1, UserDefaults.standard.integer(forKey: Prefs.restMinutes)) }
    var phaseDuration: TimeInterval { Double(phase == .focus ? focusMinutes : restMinutes) * 60 }
    var isRunning: Bool { endDate != nil }
    var tint: Color { phase == .focus ? .orange : .mint }

    func remaining(at date: Date) -> TimeInterval {
        if let endDate { return max(0, endDate.timeIntervalSince(date)) }
        return pausedRemaining ?? phaseDuration
    }

    func progress(at date: Date) -> Double {
        guard phaseDuration > 0 else { return 0 }
        return min(1, max(0, 1 - remaining(at: date) / phaseDuration))
    }

    func startPause() {
        if let endDate {
            pausedRemaining = max(0, endDate.timeIntervalSinceNow)
            self.endDate = nil
            stopTicker()
        } else {
            endDate = Date().addingTimeInterval(pausedRemaining ?? phaseDuration)
            pausedRemaining = nil
            justFinished = nil
            startTicker()
        }
    }

    func reset() {
        endDate = nil
        pausedRemaining = nil
        stopTicker()
    }

    func skip() { finish(notify: false) }

    func setFocusMinutes(_ minutes: Int) {
        UserDefaults.standard.set(minutes, forKey: Prefs.focusMinutes)
        if phase == .focus, !isRunning { pausedRemaining = nil }
    }

    /// Length of the current phase (focus or break), e.g. from dragging the ring.
    func setCurrentLength(minutes: Int) {
        let clamped = min(120, max(1, minutes))
        UserDefaults.standard.set(clamped, forKey: phase == .focus ? Prefs.focusMinutes : Prefs.restMinutes)
        if !isRunning { pausedRemaining = nil }
        objectWillChange.send()
    }

    var currentLengthMinutes: Int { phase == .focus ? focusMinutes : restMinutes }

    static let endSounds = ["Glass", "Hero", "Ping", "Purr", "Submarine", "Funk", "Blow", "Bottle", "Frog", "Pop", "Tink", "None"]

    static func playEndSound(_ name: String? = nil) {
        let sound = name ?? UserDefaults.standard.string(forKey: Prefs.focusSound) ?? "Glass"
        guard sound != "None" else { return }
        NSSound(named: sound)?.play()
    }

    private func finish(notify: Bool) {
        let finished = phase
        reset()
        if finished == .focus { recordSession() }
        phase = finished == .focus ? .rest : .focus
        if notify {
            Self.playEndSound()
            justFinished = finished
            ToastModule.log("checkmark.circle.fill", finished == .focus ? "Focus session done" : "Break over")
            flash(for: 8)
        }
    }

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let end = self.endDate, end <= Date() else { return }
                self.finish(notify: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    override func compactLeading() -> AnyView { AnyView(FocusCompactLeading(module: self)) }
    override func compactTrailing() -> AnyView { AnyView(FocusCompactTrailing(module: self)) }
    override func expanded() -> AnyView { AnyView(FocusExpanded(module: self)) }
    override func compactBubble() -> AnyView { AnyView(FocusBubble(module: self)) }
}

private struct FocusCompactLeading: View {
    @ObservedObject var module: FocusModule

    var body: some View {
        HStack(spacing: 6) {
            if let finished = module.justFinished, !module.isRunning {
                ZStack {
                    if module.isFlashing { SparkleBurst(tint: .green).frame(width: 40, height: 40) }
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, value: module.isFlashing)
                }
                .frame(width: 16, height: 16)
                Text(finished == .focus ? "Focus done · break time" : "Break over")
                    .foregroundStyle(.white)
            } else {
                Image(systemName: module.phase == .focus ? "brain.head.profile.fill" : "cup.and.saucer.fill")
                    .foregroundStyle(module.tint)
                Text(module.phase == .focus ? "Focus" : "Break")
                    .foregroundStyle(.white)
            }
        }
        .font(.system(size: 12, weight: .semibold))
    }
}

private struct FocusCompactTrailing: View {
    @ObservedObject var module: FocusModule

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 6) {
                Text(module.remaining(at: context.date).clock)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(module.isRunning ? .white : .white.opacity(0.5))
                ProgressRing(progress: module.progress(at: context.date), tint: module.tint, lineWidth: 2.5)
                    .frame(width: 13, height: 13)
            }
        }
    }
}

private struct FocusBubble: View {
    @ObservedObject var module: FocusModule
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ProgressRing(progress: module.progress(at: context.date), tint: module.tint, lineWidth: 2.5)
                .frame(width: 13, height: 13)
        }
    }
}

private struct FocusExpanded: View {
    @ObservedObject var module: FocusModule
    @State private var dragStart: Int?

    var body: some View {
        HStack(spacing: 22) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                ZStack {
                    ProgressRing(progress: module.progress(at: context.date), tint: module.tint, lineWidth: 6)
                    Text(module.remaining(at: context.date).clock)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 96, height: 96)
            .contentShape(Circle())
            // Drag up/down on the ring to set the length (when stopped).
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        guard !module.isRunning else { return }
                        if dragStart == nil { dragStart = module.currentLengthMinutes }
                        module.setCurrentLength(minutes: (dragStart ?? 25) - Int((value.translation.height / 6).rounded()))
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .help(module.isRunning ? "" : "Drag up or down to set the length")

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(module.phase == .focus ? "Focus session" : "Break")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(module.isRunning ? "\(module.sessions) done today · \(module.focusMinutes)/\(module.restMinutes) min" : "\(module.sessions) done today · drag the ring to set time")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    IslandButton(icon: module.isRunning ? "pause.fill" : "play.fill", size: 14, prominent: true) {
                        module.startPause()
                    }
                    IslandButton(icon: "arrow.counterclockwise", size: 12) { module.reset() }
                    IslandButton(icon: "forward.end.fill", size: 12) { module.skip() }
                }
            }
            Spacer(minLength: 0)

            VStack(spacing: 6) {
                ForEach([15, 25, 50], id: \.self) { minutes in
                    let selected = module.focusMinutes == minutes
                    Button { module.setFocusMinutes(minutes) } label: {
                        Text("\(minutes)m")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(selected ? .black : .white.opacity(0.7))
                            .frame(width: 42, height: 22)
                            .background(Capsule().fill(selected ? AnyShapeStyle(module.tint) : AnyShapeStyle(.white.opacity(0.08))))
                    }
                    .buttonStyle(.plain)
                    .disabled(module.isRunning)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }
}

struct ProgressRing: View {
    let progress: Double
    let tint: Color
    var lineWidth: CGFloat = 4

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.12), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.5), value: progress)
        }
    }
}
