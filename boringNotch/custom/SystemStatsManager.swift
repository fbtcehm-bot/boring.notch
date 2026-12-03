//
//  SystemStatsManager.swift
//  boringNotch
//
//  Samples CPU, memory, disk and network usage while the System tab is visible.
//  Uses only public Mach / BSD APIs that work inside the app sandbox.
//

import AppKit
import Combine
import Darwin
import Foundation

struct AppUsage: Identifiable, Equatable {
    let name: String
    let path: String
    let cpu: Double      // percent of one core
    let memory: UInt64   // bytes
    var id: String { path }
}

@MainActor
final class SystemStatsManager: ObservableObject {
    static let shared = SystemStatsManager()

    /// How many samples the CPU history graph keeps.
    nonisolated static let historyLength = 40

    @Published private(set) var cpuUsage: Double = 0          // 0...1
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var memoryUsed: UInt64 = 0         // bytes
    @Published private(set) var memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    @Published private(set) var diskUsed: Int64 = 0            // bytes
    @Published private(set) var diskTotal: Int64 = 0
    @Published private(set) var downloadRate: Double = 0       // bytes per second
    @Published private(set) var uploadRate: Double = 0
    @Published private(set) var topApps: [AppUsage] = []
    @Published private(set) var appIcons: [String: NSImage] = [:]

    var memoryUsage: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }
    var diskUsage: Double { diskTotal > 0 ? Double(diskUsed) / Double(diskTotal) : 0 }

    private var timer: Timer?
    private var viewers = 0
    private var lastCPUTicks: (used: UInt64, total: UInt64)?
    private var lastNetwork: (received: UInt64, sent: UInt64, time: Date)?

    private init() {}

    /// Call from onAppear; sampling runs only while at least one view is visible.
    func start() {
        viewers += 1
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    func stop() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        timer?.invalidate()
        timer = nil
        lastNetwork = nil
    }

    private func sample() {
        sampleCPU()
        sampleMemory()
        sampleDisk()
        sampleNetwork()
        sampleTopApps()
    }

    // MARK: - Top apps (via the unsandboxed XPC helper)

    private var topAppsInFlight = false

    private func sampleTopApps() {
        guard !topAppsInFlight else { return }
        topAppsInFlight = true
        Task {
            let data = await XPCHelperClient.shared.topApps(limit: 5)
            var apps: [AppUsage] = []
            if let data,
               let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                apps = list.compactMap { entry in
                    guard let name = entry["name"] as? String, let path = entry["path"] as? String else { return nil }
                    let cpu = (entry["cpu"] as? NSNumber)?.doubleValue ?? 0
                    let memory = (entry["memory"] as? NSNumber)?.uint64Value ?? 0
                    return AppUsage(name: name, path: path, cpu: cpu, memory: memory)
                }
            }
            await MainActor.run {
                self.topAppsInFlight = false
                self.topApps = apps
                for app in apps where self.appIcons[app.path] == nil {
                    self.appIcons[app.path] = NSWorkspace.shared.icon(forFile: app.path)
                }
            }
        }
    }

    /// Kills every process of the app. Returns false if the helper refused or failed.
    func forceQuit(_ app: AppUsage) async -> Bool {
        let ok = await XPCHelperClient.shared.forceQuitApp(bundlePath: app.path)
        topApps.removeAll { $0.path == app.path && ok }
        return ok
    }

    func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: - CPU

    private func sampleCPU() {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let used = user + system + nice
        let total = used + idle

        if let last = lastCPUTicks, total > last.total {
            let usage = Double(used - last.used) / Double(total - last.total)
            cpuUsage = min(max(usage, 0), 1)
            cpuHistory.append(cpuUsage)
            if cpuHistory.count > Self.historyLength {
                cpuHistory.removeFirst(cpuHistory.count - Self.historyLength)
            }
        }
        lastCPUTicks = (used, total)
    }

    // MARK: - Memory

    /// Matches Activity Monitor's "Memory Used": app memory + wired + compressed.
    private func sampleMemory() {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize)

        let appPages = UInt64(stats.internal_page_count) - min(UInt64(stats.purgeable_count), UInt64(stats.internal_page_count))
        let usedPages = appPages + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        memoryUsed = min(usedPages * page, memoryTotal)
    }

    // MARK: - Disk

    private func sampleDisk() {
        let root = URL(fileURLWithPath: "/")
        guard let values = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = values.volumeTotalCapacity,
              let available = values.volumeAvailableCapacityForImportantUsage else { return }
        diskTotal = Int64(total)
        diskUsed = max(0, Int64(total) - available)
    }

    // MARK: - Network

    private func sampleNetwork() {
        var received: UInt64 = 0
        var sent: UInt64 = 0
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return }
        defer { freeifaddrs(addresses) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let interface = current.pointee
            let name = String(cString: interface.ifa_name)
            let isLink = interface.ifa_addr != nil && interface.ifa_addr.pointee.sa_family == UInt8(AF_LINK)
            if isLink, name.hasPrefix("en") || name.hasPrefix("pdp_ip") || name.hasPrefix("utun"),
               let data = interface.ifa_data?.assumingMemoryBound(to: if_data.self) {
                received += UInt64(data.pointee.ifi_ibytes)
                sent += UInt64(data.pointee.ifi_obytes)
            }
            pointer = interface.ifa_next
        }

        let now = Date()
        if let last = lastNetwork {
            let elapsed = now.timeIntervalSince(last.time)
            if elapsed > 0 {
                // Counters are 32-bit per interface and can wrap; ignore negative jumps.
                downloadRate = received >= last.received ? Double(received - last.received) / elapsed : 0
                uploadRate = sent >= last.sent ? Double(sent - last.sent) / elapsed : 0
            }
        }
        lastNetwork = (received, sent, now)
    }
}
