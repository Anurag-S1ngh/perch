import AppKit
import Darwin
import Network

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var cpu: Double?
    @Published private(set) var memory: Double?
    @Published private(set) var download: Double?
    @Published private(set) var upload: Double?
    @Published private(set) var diskFree: Int64?

    private var isActive = false
    private var timer: Timer?
    private var lastCPU: (busy: UInt64, total: UInt64)?
    private var lastNet: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var lastNetDate: Date?

    private let path = NWPathMonitor()
    private var isOnline: Bool?
    private var offlineTask: Task<Void, Never>?
    private var announcedOffline = false
    private var quietUntil = Date().addingTimeInterval(8)

    func start() {
        sample()
        schedule()
        path.pathUpdateHandler = { [weak self] update in
            let online = update.status == .satisfied
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.pathChanged(online: online) } }
        }
        path.start(queue: .global(qos: .utility))
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.quietUntil = Date().addingTimeInterval(15) }
        }
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active { sample() }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        let wantsStats = Prefs.showsHomeStats
        guard wantsStats else { timer = nil; return }
        let timer = Timer(timeInterval: isActive ? 1 : 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = isActive ? 0.1 : 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func sample() {
        let d = UserDefaults.standard
        if d.bool(forKey: Prefs.homeCPU), let ticks = Self.cpuTicks() {
            if let last = lastCPU, ticks.total > last.total {
                let value = Double(ticks.busy &- last.busy) / Double(ticks.total - last.total)
                setIfChanged(\.cpu, min(1, max(0, value)))
            }
            lastCPU = ticks
        }
        if d.bool(forKey: Prefs.homeMemory), let used = Self.memoryUsed() {
            setIfChanged(\.memory, min(1, used / Double(ProcessInfo.processInfo.physicalMemory)))
        }
        if d.bool(forKey: Prefs.homeDiskSpace), let free = Self.diskFree(),
           diskFree.map({ abs($0 - free) >= 50_000_000 }) ?? true {
            diskFree = free
        }
        guard d.bool(forKey: Prefs.homeNetworkSpeed) else {
            lastNetDate = nil
            return
        }
        let now = Date()
        let counters = Self.networkCounters()
        if let lastDate = lastNetDate, now.timeIntervalSince(lastDate) > 0.2 {
            var rx: UInt64 = 0, tx: UInt64 = 0
            for (name, value) in counters {
                guard let previous = lastNet[name] else { continue }
                rx += UInt64(value.rx &- previous.rx)
                tx += UInt64(value.tx &- previous.tx)
            }
            let seconds = now.timeIntervalSince(lastDate)
            setIfChanged(\.download, Double(rx) / seconds)
            setIfChanged(\.upload, Double(tx) / seconds)
        }
        lastNet = counters
        lastNetDate = now
    }

    private func setIfChanged(_ keyPath: ReferenceWritableKeyPath<SystemMonitor, Double?>, _ value: Double) {
        if let old = self[keyPath: keyPath], abs(old - value) < 0.0005 { return }
        self[keyPath: keyPath] = value
    }

    private func pathChanged(online: Bool) {
        let previous = isOnline
        isOnline = online
        guard let previous, previous != online else { return }
        if !online {
            offlineTask?.cancel()
            offlineTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self, !Task.isCancelled, self.isOnline == false else { return }
                guard Date() > self.quietUntil, UserDefaults.standard.bool(forKey: Prefs.notifyNetwork) else { return }
                self.announcedOffline = true
                ToastModule.post(Toast(icon: "wifi.slash", tint: .orange, title: "You're offline",
                                       subtitle: "No internet connection"))
            }
        } else {
            offlineTask?.cancel()
            if announcedOffline {
                announcedOffline = false
                ToastModule.post(Toast(icon: "wifi", tint: .green, title: "Back online"))
            }
        }
    }

    static func openActivityMonitor() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let value = bytesPerSecond else { return "–" }
        if value >= 1_000_000_000 { return String(format: "%.1f GB/s", value / 1_000_000_000) }
        if value >= 10_000_000 { return String(format: "%.0f MB/s", value / 1_000_000) }
        if value >= 1_000_000 { return String(format: "%.1f MB/s", value / 1_000_000) }
        return String(format: "%.0f KB/s", value / 1_000)
    }

    static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "–" }
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1000 { return String(format: "%.1f TB", gb / 1000) }
        if gb >= 100 { return String(format: "%.0f GB", gb) }
        return String(format: "%.1f GB", gb)
    }

    private static func diskFree() -> Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    private static let host = mach_host_self()

    private static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        return (user + system + nice, user + system + idle + nice)
    }

    private static func memoryUsed() -> Double? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = Double(vm_kernel_page_size)
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        let pages = max(0, app) + Double(stats.wire_count) + Double(stats.compressor_page_count)
        return pages * page
    }

    private static func networkCounters() -> [String: (rx: UInt32, tx: UInt32)] {
        var result: [String: (rx: UInt32, tx: UInt32)] = [:]
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return result }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.ifa_data,
                  entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            result[name] = (counters.ifi_ibytes, counters.ifi_obytes)
        }
        return result
    }
}
