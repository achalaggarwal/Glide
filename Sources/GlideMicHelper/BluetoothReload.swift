import Darwin
import Foundation
import Security

/// One opt-in hold pins one existing service instance. Never target a service
/// by name or numeric PID alone, including when cleaning up after a crash.
struct BluetoothReload {
    struct Identity: Equatable {
        let pid: pid_t
        let seconds: Int
        let microseconds: Int32
    }

    let original: Identity
    let current: () -> Identity?
    let request: () -> Bool

    func reload() -> Bool {
        guard current() == original else { return false }
        return request()
    }

    enum Refusal: Error { case service, state, recentStart, identity, unsupported }

    static func pin() throws -> BluetoothReload? {
        guard let send = sendToInstance else { throw Refusal.unsupported }
        guard let pid = servicePID() else { throw Refusal.service }
        let original = try inspect(pid)
        guard let token = auditToken(pid), isAppleService(token) else { throw Refusal.identity }
        guard try inspect(pid) == original else { throw Refusal.state }
        return BluetoothReload(original: original, current: { try? inspect(pid) }) {
            // The kernel checks the generation in the audit token even if
            // the PID was reused between inspection and the system call.
            var pinned = token
            return send(&pinned, SIGUSR1) == 0
        }
    }

    // Resolve lazily. Some Sonoma versions lack the generation-aware API.
    // A missing symbol disables this option, with no PID-only fallback.
    private typealias Send = @convention(c) (UnsafeMutablePointer<audit_token_t>, Int32) -> Int32
    private static let sendToInstance: Send? = {
        guard let library = dlopen("/usr/lib/system/libsystem_kernel.dylib", RTLD_NOW | RTLD_LOCAL | RTLD_NOLOAD),
              let symbol = dlsym(library, "proc_signal_with_audittoken") else { return nil }
        return unsafeBitCast(symbol, to: Send.self)
    }()

    private static func servicePID() -> pid_t? {
        var children = [pid_t](repeating: 0, count: 4096)
        let capacity = Int32(children.count * MemoryLayout<pid_t>.size)
        // Unlike proc_listpids, proc_listchildpids accepts bytes but returns
        // a count of PIDs. Reject a potentially truncated snapshot.
        let count = proc_listchildpids(1, &children, capacity)
        var path = [CChar](repeating: 0, count: 4096)
        return uniqueService(children, count: Int(count)) { pid in
            proc_pidpath(pid, &path, UInt32(path.count)) > 0 &&
                String(cString: path) == "/usr/sbin/bluetoothd"
        }
    }

    static func uniqueService(_ children: [pid_t], count: Int, matches: (pid_t) -> Bool) -> pid_t? {
        guard count > 0, count < children.count else { return nil }
        var match: pid_t?
        for pid in children.prefix(count) where pid > 1 && matches(pid) {
            guard match == nil else { return nil }
            match = pid
        }
        return match
    }

    private static func inspect(_ pid: pid_t) throws -> Identity {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard pid > 1, sysctl(&mib, 4, &info, &size, nil, 0) == 0,
              size == MemoryLayout<kinfo_proc>.size, info.kp_proc.p_pid == pid else { throw Refusal.state }
        var now = timeval()
        guard gettimeofday(&now, nil) == 0 else { throw Refusal.state }
        return try eligible(info, now: now.tv_sec, microseconds: now.tv_usec)
    }

    static func eligible(_ info: kinfo_proc, now: Int, microseconds: Int32 = 0) throws -> Identity {
        let proc = info.kp_proc
        let started = proc.p_un.__p_starttime
        // Dispatch signal sources conventionally use SIG_IGN. Refuse the
        // default disposition (termination), even for a long-running daemon.
        let mask: sigset_t = 1 << (SIGUSR1 - 1)
        guard proc.p_pid > 1, info.kp_eproc.e_ppid == 1, info.kp_eproc.e_ucred.cr_uid == 0,
              proc.p_stat == SRUN || proc.p_stat == SSLEEP,
              proc.p_flag & (P_TRACED | P_WEXIT) == 0,
              (proc.p_sigcatch | proc.p_sigignore) & mask != 0,
              started.tv_sec > 0, (0..<1_000_000).contains(started.tv_usec),
              started.tv_sec < now || (started.tv_sec == now && started.tv_usec <= microseconds)
        else { throw Refusal.state }
        guard started.tv_sec < now - 30 ||
                (started.tv_sec == now - 30 && started.tv_usec <= microseconds)
        else { throw Refusal.recentStart }
        return Identity(pid: proc.p_pid, seconds: started.tv_sec, microseconds: started.tv_usec)
    }

    private static func auditToken(_ pid: pid_t) -> audit_token_t? {
        // A task name permits identity queries only. Never request a task control port.
        var name = mach_port_name_t(MACH_PORT_NULL)
        guard task_name_for_pid(mach_task_self_, pid, &name) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, name) }
        var token = audit_token_t()
        let length = MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(length)
        let result = withUnsafeMutablePointer(to: &token) {
            $0.withMemoryRebound(to: integer_t.self, capacity: length) {
                task_info(name, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        return result == KERN_SUCCESS && count == length ? token : nil
    }

    private static func isAppleService(_ token: audit_token_t) -> Bool {
        let attributes = [kSecGuestAttributeAudit: withUnsafeBytes(of: token) { Data($0) }] as CFDictionary
        var code: SecCode?
        var rule: SecRequirement?
        let requirement = "anchor apple and identifier \"com.apple.bluetoothd\"" as CFString
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement, [], &rule) == errSecSuccess, let rule else { return false }
        return SecCodeCheckValidity(code, [], rule) == errSecSuccess
    }
}
