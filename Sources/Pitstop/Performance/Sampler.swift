import AppKit
import Darwin
import IOKit

struct Proc: Identifiable {
    let pid: Int32, ppid: Int32, uid: uid_t
    let path: String, args: String
    let age: Double, cpuTime: Double
    /// Istante di avvio (0 se non leggibile): con il PID identifica il processo senza ambiguità.
    let start: UInt64
    var memory: UInt64
    var cpu: Double = 0
    var gpu: Double = 0
    var id: Int32 { pid }
    var name: String { path.isEmpty ? String(args.prefix(40)) : (path as NSString).lastPathComponent }
    var bundlePath: String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }
    var isMine: Bool { uid == getuid() }
    var isSystem: Bool {
        !isMine || path.isEmpty
            || ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }
}

struct Battery {
    var percent = 0, cycles = 0, health = 0
    var onAC = true
    var minutes: Int?
    /// Potenza erogata dalla batteria; 0 quando è in carica.
    var dischargeWatts = 0.0
}

struct Snapshot {
    var date = Date()
    var procs: [Proc] = []
    var cpu = 0.0, gpu = 0.0
    var memUsed: UInt64 = 0, memTotal = ProcessInfo.processInfo.physicalMemory, swap: UInt64 = 0
    var pressure = 1
    var battery: Battery?
    var thermal = ProcessInfo.ThermalState.nominal
    var lowPower = false
    var uptime: Double = 0
    var diskFree: Int64 = 0, diskTotal: Int64 = 0
}

func runTool(_ path: String, _ args: [String], timeout: Double = 5) -> String? {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.environment = ["LC_ALL": "C", "HOME": NSHomeDirectory(), "PATH": "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"]
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    killer.cancel()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
}

func startTime(_ pid: Int32) -> UInt64 {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
    return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
}

func workingDirectory(_ pid: Int32) -> String? {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
    return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// "[gg-][hh:]mm:ss[.cc]" in secondi.
func parseDuration(_ s: Substring) -> Double {
    var days = 0.0, rest = s
    if let dash = s.firstIndex(of: "-") {
        days = Double(s[..<dash]) ?? 0
        rest = s[s.index(after: dash)...]
    }
    return days * 86400 + rest.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
}

/// Contatori di tempo CPU di tutto il Mac (user, sys, idle, nice): una chiamata sola, costa pochissimo.
func cpuTicks() -> [UInt64]? {
    var info = host_cpu_load_info()
    var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &n) }
    }
    guard kr == KERN_SUCCESS else { return nil }
    return [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3].map(UInt64.init)
}

/// Percentuale di CPU occupata tra due letture di `cpuTicks()`.
func cpuBusy(from l: [UInt64], to t: [UInt64]) -> Double {
    let d = zip(t, l).map { $0 >= $1 ? Double($0 - $1) : 0 }
    let sum = d.reduce(0, +)
    return sum > 0 ? (sum - d[2]) / sum * 100 : 0
}

/// Misura lo stato del Mac. Usato sempre da una sola coda, quella di Monitor.
final class Sampler {
    private var lastDate: Date?
    private var lastCPU: [Int32: (time: Double, start: UInt64, smooth: Double)] = [:]
    private var lastGPU: [Int32: UInt64] = [:]
    private var lastTicks: [UInt64]?

    func sample() -> Snapshot {
        var s = Snapshot()
        let gpuNow = gpuTimes()
        s.procs = processes()
        s.date = Date()
        let dt = lastDate.map { s.date.timeIntervalSince($0) } ?? 0
        var nextCPU: [Int32: (time: Double, start: UInt64, smooth: Double)] = [:]
        for i in s.procs.indices {
            let p = s.procs[i]
            if dt > 0.2, let old = lastCPU[p.pid], old.start == p.start {
                let now = max(0, p.cpuTime - old.time) / dt * 100
                s.procs[i].cpu = old.smooth < 0 ? now : (now + old.smooth) / 2
                if let a = lastGPU[p.pid], let b = gpuNow.perPid[p.pid], b > a {
                    s.procs[i].gpu = min(100, Double(b - a) / 1e9 / dt * 100)
                }
                nextCPU[p.pid] = (p.cpuTime, p.start, s.procs[i].cpu)
            } else {
                nextCPU[p.pid] = (p.cpuTime, p.start, -1)
            }
        }
        lastCPU = nextCPU
        lastGPU = gpuNow.perPid
        lastDate = s.date
        s.gpu = gpuNow.total
        s.cpu = totalCPU()
        memory(&s)
        s.battery = battery()
        s.thermal = ProcessInfo.processInfo.thermalState
        s.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        var boot = timeval(), len = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &len, nil, 0) == 0 { s.uptime = Date().timeIntervalSince1970 - Double(boot.tv_sec) }
        if let d = DiskUsage.current() { s.diskFree = d.available; s.diskTotal = d.total }
        return s
    }

    private func processes() -> [Proc] {
        guard let out = runTool("/bin/ps", ["-Awwxo", "pid=,ppid=,uid=,rss=,time=,etime=,args="]) else { return [] }
        var buf = [CChar](repeating: 0, count: 4096)
        return out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: true)
            guard f.count == 7, let pid = Int32(f[0]), let ppid = Int32(f[1]), let uid = uid_t(f[2]) else { return nil }
            let path = proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
            var mem = (UInt64(f[3]) ?? 0) * 1024
            if uid == getuid() {
                var ru = rusage_info_v2()
                let ok = withUnsafeMutablePointer(to: &ru) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
                }
                if ok == 0 { mem = ru.ri_phys_footprint }
            }
            return Proc(pid: pid, ppid: ppid, uid: uid, path: path, args: f[6].trimmingCharacters(in: .whitespaces),
                        age: parseDuration(f[5]), cpuTime: parseDuration(f[4]), start: startTime(pid), memory: mem)
        }
    }

    private func gpuTimes() -> (total: Double, perPid: [Int32: UInt64]) {
        var total = 0.0, map: [Int32: UInt64] = [:]
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return (0, [:]) }
        defer { IOObjectRelease(it) }
        while case let acc = IOIteratorNext(it), acc != 0 {
            defer { IOObjectRelease(acc) }
            if let stats = property(acc, "PerformanceStatistics") as? [String: Any],
               let u = stats["Device Utilization %"] as? NSNumber { total = max(total, u.doubleValue) }
            var kids: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(acc, kIOServicePlane, &kids) == KERN_SUCCESS else { continue }
            while case let kid = IOIteratorNext(kids), kid != 0 {
                defer { IOObjectRelease(kid) }
                guard let creator = property(kid, "IOUserClientCreator") as? String,
                      let pid = creator.dropFirst(4).split(separator: ",").first.flatMap({ Int32($0) }),
                      let usage = property(kid, "AppUsage") as? [[String: Any]] else { continue }
                map[pid, default: 0] += usage.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
            }
            IOObjectRelease(kids)
        }
        return (total, map)
    }

    private func property(_ e: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(e, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func totalCPU() -> Double {
        guard let t = cpuTicks() else { return 0 }
        defer { lastTicks = t }
        return lastTicks.map { cpuBusy(from: $0, to: t) } ?? 0
    }

    private func memory(_ s: inout Snapshot) {
        var vm = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        if kr == KERN_SUCCESS {
            // Come Monitoraggio Attività: app + wired + compressa.
            let app = UInt64(vm.internal_page_count) - min(UInt64(vm.purgeable_count), UInt64(vm.internal_page_count))
            s.memUsed = (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * UInt64(getpagesize())
        }
        var sw = xsw_usage()
        var len = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &len, nil, 0) == 0 { s.swap = sw.xsu_used }
        var level: Int32 = 1
        len = 4
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &len, nil, 0) == 0 { s.pressure = Int(level) }
    }

    private func battery() -> Battery? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        func num(_ k: String) -> NSNumber? { property(svc, k) as? NSNumber }
        var b = Battery()
        b.percent = num("CurrentCapacity")?.intValue ?? 0
        b.cycles = num("CycleCount")?.intValue ?? 0
        b.onAC = num("ExternalConnected")?.boolValue ?? true
        if let d = num("DesignCapacity")?.doubleValue, let m = num("NominalChargeCapacity")?.doubleValue, d > 0 {
            b.health = Int((m / d * 100).rounded())
        }
        let amps = num("InstantAmperage")?.int64Value ?? 0 // con segno: negativo = si scarica
        b.dischargeWatts = amps < 0 ? Double(-amps) * (num("Voltage")?.doubleValue ?? 0) / 1e6 : 0
        if !b.onAC, let t = num("AvgTimeToEmpty")?.intValue, t > 0, t < 6000 { b.minutes = t }
        return b
    }
}
