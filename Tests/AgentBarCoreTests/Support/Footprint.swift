import Darwin

/// This process's physical footprint, the figure `top` reports as MEM.
struct Footprint {
    let current: UInt64
    let lifetimePeak: UInt64

    static func read() -> Footprint {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        precondition(status == 0, "proc_pid_rusage failed: \(errno)")
        return Footprint(current: info.ri_phys_footprint, lifetimePeak: info.ri_lifetime_max_phys_footprint)
    }
}
