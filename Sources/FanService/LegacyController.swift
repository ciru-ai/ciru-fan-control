import Darwin
import Foundation

enum LegacyController {
    static func check() throws {
        // The reference daemon predates the writer lock. A configured job can
        // start between a process scan and the next SMC write, including at boot.
        let label = "ai.ciru.fan-ctrl"
        if FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/\(label).plist") {
            throw PassiveOwner("The legacy fan LaunchDaemon is installed. This helper is read-only.")
        }
        let query = Process()
        query.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        query.arguments = ["print", "system/\(label)"]
        query.standardOutput = FileHandle.nullDevice
        query.standardError = FileHandle.nullDevice
        try query.run()
        query.waitUntilExit()
        guard query.terminationReason == .exit, query.terminationStatus == 113 else {
            if query.terminationStatus == 0 {
                throw PassiveOwner("The legacy fan LaunchDaemon is loaded. This helper is read-only.")
            }
            throw ServiceError("Cannot establish ownership of the system fan service.")
        }
        try checkRunningDaemons()
    }

    private static func checkRunningDaemons() throws {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var bytes = 0
        guard sysctl(&mib, 3, nil, &bytes, nil, 0) == 0 else {
            throw ServiceError("Cannot inspect running controllers.")
        }
        let stride = MemoryLayout<kinfo_proc>.stride
        var processes = Array(repeating: kinfo_proc(), count: bytes / stride + 64)
        bytes = processes.count * stride
        let result = processes.withUnsafeMutableBytes {
            sysctl(&mib, 3, $0.baseAddress, &bytes, nil, 0)
        }
        guard result == 0 else { throw ServiceError("Cannot inspect running controllers.") }
        for var process in processes.prefix(bytes / stride) {
            let pid = process.kp_proc.p_pid
            guard pid != getpid() else { continue }
            let name = withUnsafeBytes(of: &process.kp_proc.p_comm) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard name == "ciru-fan-ctrl" else { continue }
            if try daemonArguments(pid: pid).contains("--daemon") {
                throw PassiveOwner("Another headless fan daemon is running. It retains control of the fans.")
            }
        }
    }

    private static func daemonArguments(pid: pid_t) throws -> [String] {
        var maxBytes: Int32 = 0
        var size = MemoryLayout.size(ofValue: maxBytes)
        guard sysctlbyname("kern.argmax", &maxBytes, &size, nil, 0) == 0, maxBytes > 0 else {
            throw ServiceError("Cannot inspect a possible fan daemon.")
        }
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var buffer = [UInt8](repeating: 0, count: Int(maxBytes))
        size = buffer.count
        let result = buffer.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        if result < 0, errno == ESRCH { return [] }
        guard result == 0, size > 4 else { throw ServiceError("Cannot identify a possible fan daemon.") }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        let data = buffer[4..<size]
        guard argc > 0, let end = data.firstIndex(of: 0) else {
            throw ServiceError("Cannot identify a possible fan daemon.")
        }
        let arguments = data[end...].drop(while: { $0 == 0 }).split(
            separator: 0, maxSplits: argc, omittingEmptySubsequences: false)
        return arguments.prefix(argc).map { String(decoding: $0, as: UTF8.self) }
    }
}
