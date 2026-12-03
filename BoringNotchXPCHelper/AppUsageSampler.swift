//
//  AppUsageSampler.swift
//  BoringNotchXPCHelper
//
//  Finds the apps using the most CPU and force-quits them on request.
//  Runs in the unsandboxed helper because the sandboxed app may not read
//  other processes' usage or signal them.
//

import Darwin
import Foundation

final class AppUsageSampler {
    static let shared = AppUsageSampler()

    private let queue = DispatchQueue(label: "boringnotch.appusage")
    private var lastCPUTime: [pid_t: UInt64] = [:]   // nanoseconds
    private var lastSample: UInt64 = 0                // nanoseconds (uptime)
    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// JSON array of {name, path, cpu, memory} for the `limit` busiest apps.
    /// `cpu` is percent of one core (Activity Monitor style), `memory` bytes.
    func topApps(limit: Int) -> Data? {
        queue.sync {
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let elapsed = lastSample > 0 ? Double(now - lastSample) : 0
            var currentCPU: [pid_t: UInt64] = [:]
            var groups: [String: (cpu: Double, memory: UInt64)] = [:]
            for pid in allPIDs() where pid > 0 && pid != getpid() {
                guard let path = executablePath(pid), let bundle = appBundle(for: path),
                      isQuittable(bundle) else { continue }

                var usage = rusage_info_v2()
                let ok = withUnsafeMutablePointer(to: &usage) { pointer in
                    pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                        proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) == 0
                    }
                }
                guard ok else { continue }

                let ticks = usage.ri_user_time + usage.ri_system_time
                let nanos = ticks * UInt64(timebase.numer) / UInt64(max(timebase.denom, 1))
                currentCPU[pid] = nanos

                var cpu = 0.0
                if elapsed > 0, let previous = lastCPUTime[pid], nanos >= previous {
                    cpu = Double(nanos - previous) / elapsed * 100
                }
                var entry = groups[bundle] ?? (0, 0)
                entry.cpu += cpu
                entry.memory += usage.ri_phys_footprint
                groups[bundle] = entry
            }

            lastCPUTime = currentCPU
            lastSample = now

            let sorted = groups
                // Sorted by memory (RAM footprint), Max's preference; CPU breaks ties.
                .sorted { $0.value.memory != $1.value.memory ? $0.value.memory > $1.value.memory : $0.value.cpu > $1.value.cpu }
                .prefix(limit)
                .map { item -> [String: Any] in
                    let name = (item.key as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
                    return ["name": name, "path": item.key, "cpu": item.value.cpu, "memory": item.value.memory]
                }
            return try? JSONSerialization.data(withJSONObject: Array(sorted))
        }
    }

    /// Sends SIGKILL to every process that lives inside the given .app bundle.
    func forceQuit(bundlePath: String) -> Bool {
        guard bundlePath.hasSuffix(".app"), isQuittable(bundlePath) else { return false }
        var killed = false
        for pid in allPIDs() where pid > 0 && pid != getpid() {
            guard let path = executablePath(pid), appBundle(for: path) == bundlePath else { continue }
            if kill(pid, SIGKILL) == 0 { killed = true }
        }
        return killed
    }

    // MARK: - Helpers

    /// Boring Notch's own bundle (the helper lives inside it).
    private lazy var ownBundle: String? = executablePath(getpid()).flatMap(appBundle(for:))

    /// Core macOS components (Finder, Dock, loginwindow…) are never listed or killed.
    private func isQuittable(_ bundle: String) -> Bool {
        !bundle.hasPrefix("/System/Library/") && bundle != ownBundle
    }

    private func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        return Array(pids.prefix(Int(max(filled, 0))))
    }

    private func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Outermost ".app" bundle that contains the executable, so helper
    /// processes (e.g. "Google Chrome Helper") count toward their app.
    private func appBundle(for executable: String) -> String? {
        guard let range = executable.range(of: ".app/") else { return nil }
        return String(executable[..<range.lowerBound]) + ".app"
    }
}
