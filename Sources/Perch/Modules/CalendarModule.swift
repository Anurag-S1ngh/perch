import SwiftUI
import EventKit

/// Today's remaining events; goes live 10 minutes before a meeting starts.
@MainActor
final class CalendarModule: IslandModule {
    private let store = EKEventStore()
    @Published private(set) var events: [EKEvent] = []
    /// nil = not asked yet
    @Published private(set) var authorized: Bool?
    @Published private(set) var tick = Date()
    private var timer: Timer?

    // Month view state
    /// Day picked in the month grid (start of day).
    @Published private(set) var selectedDate = Calendar.current.startOfDay(for: Date())
    /// First day of the month shown in the grid.
    @Published private(set) var displayedMonth = CalendarModule.startOfMonth(Date())
    /// All of the selected day's events, including all-day and past ones.
    @Published private(set) var selectedDayEvents: [EKEvent] = []
    /// Day-of-month numbers in the displayed month that have events (for dots).
    @Published private(set) var busyDays: Set<Int> = []

    init() { super.init(id: "calendar", name: "Calendar", icon: "calendar", basePriority: 75) }

    override var expandedHeight: CGFloat { 178 }

    override func tabVisibilityChanged() {
        guard isTabVisible else { return }
        // Access may have been granted in System Settings since launch.
        if authorized != true { checkAccess() }
        // Opening the tab always starts on today.
        select(Date())
    }

    func select(_ date: Date) {
        let day = Calendar.current.startOfDay(for: date)
        selectedDate = day
        let month = Self.startOfMonth(day)
        if month != displayedMonth {
            displayedMonth = month
            loadMonth()
        }
        loadSelectedDay()
    }

    func showMonth(offset: Int) {
        guard let month = Calendar.current.date(byAdding: .month, value: offset, to: displayedMonth) else { return }
        displayedMonth = month
        loadMonth()
    }

    static func startOfMonth(_ date: Date) -> Date {
        Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: date)) ?? date
    }

    private func loadSelectedDay() {
        guard authorized == true,
              let end = Calendar.current.date(byAdding: .day, value: 1, to: selectedDate) else {
            selectedDayEvents = []
            return
        }
        let predicate = store.predicateForEvents(withStart: selectedDate, end: end, calendars: nil)
        selectedDayEvents = store.events(matching: predicate)
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
    }

    private func loadMonth() {
        guard authorized == true,
              let end = Calendar.current.date(byAdding: .month, value: 1, to: displayedMonth) else {
            busyDays = []
            return
        }
        let predicate = store.predicateForEvents(withStart: displayedMonth, end: end, calendars: nil)
        var days = Set<Int>()
        for event in store.events(matching: predicate) {
            // Multi-day events mark every day they cover within the month.
            var day = max(Calendar.current.startOfDay(for: event.startDate), displayedMonth)
            while day < event.endDate, day < end {
                days.insert(Calendar.current.component(.day, from: day))
                guard let next = Calendar.current.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        busyDays = days
    }
    override var isLive: Bool { isFlashing || soonEvent != nil }

    var currentEvent: EKEvent? { events.first { $0.startDate <= tick && $0.endDate > tick } }
    var upcomingEvent: EKEvent? { events.first { $0.startDate > tick } }

    /// Event starting within 10 minutes, or one that started in the last 2.
    var soonEvent: EKEvent? {
        events.first {
            let delta = $0.startDate.timeIntervalSince(tick)
            return delta <= 10 * 60 && delta > -2 * 60
        }
    }

    override func start() {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick = Date()
                self?.reload()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        checkAccess()
    }

    func checkAccess() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            authorized = true
            reload()
        case .notDetermined:
            authorized = nil // the tab offers an "Allow" button; no surprise prompt at launch
        default:
            authorized = false
        }
    }

    func requestAccess() async {
        do {
            authorized = try await store.requestFullAccessToEvents()
        } catch {
            authorized = false
        }
        reload()
    }

    func reload() {
        guard authorized == true else { return }
        let now = Date()
        let startOfDay = Calendar.current.startOfDay(for: now)
        guard let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: startOfDay) else { return }
        let predicate = store.predicateForEvents(withStart: startOfDay, end: endOfDay, calendars: nil)
        events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }
        tick = now
        loadSelectedDay()
        loadMonth()
    }

    static func relative(_ date: Date, now: Date) -> String {
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "now" }
        if minutes < 60 { return "in \(minutes)m" }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Video-call link from the event URL, location or notes.
    static func meetingLink(for event: EKEvent) -> URL? {
        if let url = event.url, url.scheme?.hasPrefix("http") == true { return url }
        let haystack = [event.location, event.notes].compactMap { $0 }.joined(separator: " ")
        let pattern = #"https://[^\s<>"]*(meet\.google\.com|zoom\.us|teams\.microsoft\.com|teams\.live\.com|webex\.com|whereby\.com)[^\s<>"]*"#
        guard let range = haystack.range(of: pattern, options: .regularExpression) else { return nil }
        return URL(string: String(haystack[range]))
    }

    override func compactLeading() -> AnyView {
        AnyView(CalendarCompact(module: self, leading: true))
    }

    override func compactTrailing() -> AnyView {
        AnyView(CalendarCompact(module: self, leading: false))
    }

    override func expanded() -> AnyView {
        AnyView(CalendarExpanded(module: self))
    }

    override func compactBubble() -> AnyView {
        AnyView(Image(systemName: "calendar").font(.system(size: 11, weight: .semibold))
            .foregroundStyle(soonEvent.map { Color(cgColor: $0.calendar.cgColor) } ?? .red))
    }
}

private struct CalendarCompact: View {
    @ObservedObject var module: CalendarModule
    let leading: Bool

    var body: some View {
        if let event = module.soonEvent {
            if leading {
                HStack(spacing: 6) {
                    Circle().fill(Color(cgColor: event.calendar.cgColor)).frame(width: 7, height: 7)
                    Text(event.title ?? "Event")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .frame(maxWidth: 170, alignment: .leading)
                }
            } else {
                Text(CalendarModule.relative(event.startDate, now: module.tick))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.orange)
            }
        }
    }
}

/// Day + agenda on the left, month grid on the right. Click a day to see its events.
private struct CalendarExpanded: View {
    @ObservedObject var module: CalendarModule

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            DayAgenda(module: module)
                .frame(maxWidth: .infinity, alignment: .leading)
            MonthGrid(module: module)
                .fixedSize()
        }
        .padding(.top, 2)
    }
}

private let calendarRed = Color(red: 1.0, green: 0.27, blue: 0.33)

private struct DayAgenda: View {
    @ObservedObject var module: CalendarModule

    var body: some View {
        let date = module.selectedDate
        VStack(alignment: .leading, spacing: 0) {
            Text(date.formatted(.dateTime.weekday(.wide)).uppercased())
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(calendarRed)
            Text(date.formatted(.dateTime.day()))
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
                .padding(.bottom, 6)

            switch module.authorized {
            case .some(true):
                if module.selectedDayEvents.isEmpty {
                    Text("No events")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                    Text(Calendar.current.isDateInToday(date) ? "Today is clear" : "This day is clear")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.25))
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(module.selectedDayEvents, id: \.calendarItemIdentifier) { event in
                                AgendaRow(event: event, now: module.tick)
                            }
                        }
                    }
                }
            case .some(false):
                Text("Calendar access is off")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                Button("Open Privacy Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                }
                .controlSize(.small)
                .padding(.top, 4)
            case .none:
                Text("See your events here")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                Button("Allow Calendar Access") { Task { await module.requestAccess() } }
                    .controlSize(.small)
                    .padding(.top, 4)
            }
        }
        .animation(.easeOut(duration: 0.18), value: module.selectedDate)
    }
}

private struct AgendaRow: View {
    let event: EKEvent
    let now: Date

    var body: some View {
        let isNow = !event.isAllDay && event.startDate <= now && event.endDate > now
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color(cgColor: event.calendar.cgColor))
                .frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title ?? "Event")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(timeText)
                    .font(.system(size: 11))
                    .foregroundStyle(isNow ? .green : .white.opacity(0.5))
            }
            Spacer(minLength: 4)
            if let link = CalendarModule.meetingLink(for: event), event.endDate > now {
                Button("Join") { NSWorkspace.shared.open(link) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(.green)
            }
        }
        .opacity(event.endDate < now ? 0.45 : 1) // finished events fade back
    }

    private var timeText: String {
        if event.isAllDay { return "All day" }
        let start = event.startDate.formatted(date: .omitted, time: .shortened)
        let end = event.endDate.formatted(date: .omitted, time: .shortened)
        if event.startDate <= now, event.endDate > now { return "Now · until \(end)" }
        return "\(start) – \(end)"
    }
}

private struct MonthGrid: View {
    @ObservedObject var module: CalendarModule
    @State private var hoveredDay: Int?

    private let cell = CGSize(width: 25, height: 20)
    /// Monday-first, like the reference widget.
    private let weekdaySymbols = ["M", "T", "W", "T", "F", "S", "S"]

    var body: some View {
        let calendar = Calendar.current
        let month = module.displayedMonth
        let dayCount = calendar.range(of: .day, in: .month, for: month)?.count ?? 30
        let leading = (calendar.component(.weekday, from: month) + 5) % 7 // Mon = 0
        let rows = Int(ceil(Double(leading + dayCount) / 7))
        let today = calendar.startOfDay(for: module.tick)
        let isCurrentMonth = calendar.isDate(month, equalTo: today, toGranularity: .month)

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Button {
                    module.select(Date())
                } label: {
                    Text((isCurrentMonth ? month.formatted(.dateTime.month(.wide))
                                         : month.formatted(.dateTime.month(.wide).year())).uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(calendarRed)
                }
                .buttonStyle(.plain)
                .help("Back to today")
                Spacer()
                MonthArrow(icon: "chevron.left") { module.showMonth(offset: -1) }
                MonthArrow(icon: "chevron.right") { module.showMonth(offset: 1) }
            }
            .frame(width: cell.width * 7)
            .padding(.bottom, 2)

            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Text(weekdaySymbols[i])
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(i >= 5 ? .white.opacity(0.35) : .white)
                        .frame(width: cell.width, height: cell.height)
                }
            }

            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        let day = row * 7 + column - leading + 1
                        if day >= 1, day <= dayCount {
                            dayCell(day: day, column: column, month: month, today: today)
                        } else {
                            Color.clear.frame(width: cell.width, height: cell.height)
                        }
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: module.selectedDate)
    }

    @ViewBuilder
    private func dayCell(day: Int, column: Int, month: Date, today: Date) -> some View {
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .day, value: day - 1, to: month) ?? month
        let isSelected = calendar.isDate(date, inSameDayAs: module.selectedDate)
        let isToday = calendar.isDate(date, inSameDayAs: today)
        let isWeekend = column >= 5
        let color: Color = isSelected ? .black : isToday ? calendarRed : isWeekend ? .white.opacity(0.35) : .white

        Button {
            module.select(date)
        } label: {
            Text("\(day)")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
                .frame(width: 22, height: 20)
                .background {
                    if isSelected {
                        Circle().fill(.white).frame(width: 21, height: 21)
                    } else if hoveredDay == day {
                        Circle().fill(.white.opacity(0.14)).frame(width: 21, height: 21)
                    }
                }
                .overlay(alignment: .bottom) {
                    if module.busyDays.contains(day), !isSelected {
                        Circle().fill(.white.opacity(0.5)).frame(width: 3, height: 3).offset(y: 3)
                    }
                }
                .frame(width: cell.width, height: cell.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredDay = $0 ? day : (hoveredDay == day ? nil : hoveredDay) }
    }
}

private struct MonthArrow: View {
    let icon: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(hovering ? 0.9 : 0.4))
                .frame(width: 16, height: 16)
                .background(Circle().fill(.white.opacity(hovering ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct EmptyState: View {
    let icon: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
