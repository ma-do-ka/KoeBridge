#if os(macOS)
import Darwin

/// Never use a process name, a persisted PID or group membership as authority to signal.
struct AVistaProcessTree {
    struct Identity: Hashable {
        let pid: pid_t
        let seconds: UInt64
        let micros: UInt64
    }

    struct Row {
        let id: Identity
        let parent: pid_t
        let group: pid_t
    }

    let root: Identity
    private var rootGroups: Set<pid_t>
    private(set) var descendants: Set<Identity> = []

    init(root: Row) {
        self.root = root.id
        // The child may have left its launch group before the first read.
        // Both groups can hold unseen orphans, even after a rejected start.
        rootGroups = [root.id.pid, root.group]
    }

    private mutating func stillPresent(_ id: Identity, lookup: (pid_t) throws -> Row?) throws -> Bool {
        guard let row = try lookup(id.pid), row.id == id else { return false }
        if id == root { rootGroups.insert(row.group) }
        return true
    }

    /// Discover while the parent still exists. Keep previously verified children as
    /// independent roots across reparenting. A read failure is not proof of death.
    mutating func refresh(
        lookup: (pid_t) throws -> Row? = Self.read,
        children: (pid_t) throws -> [pid_t] = Self.children
    ) throws {
        var pending = Array(descendants) + [root]
        var visited = Set<Identity>()
        while let parent = pending.popLast() {
            guard visited.insert(parent).inserted else { continue }
            guard try stillPresent(parent, lookup: lookup) else {
                descendants.remove(parent)
                continue
            }
            for pid in try children(parent.pid) {
                guard pid > 1, pid != root.pid,
                      let child = try lookup(pid), child.parent == parent.pid else { continue }
                // A PID may have changed hands during the two libproc calls.
                guard try stillPresent(parent, lookup: lookup) else { break }
                descendants.insert(child.id)
                pending.append(child.id)
            }
        }
    }

    func settled(directRunning: Bool, groupEmpty: (pid_t) -> Bool? = Self.groupEmpty) -> Bool {
        !directRunning && descendants.isEmpty && rootGroups.allSatisfy { groupEmpty($0) == true }
    }

    static func read(_ pid: pid_t) throws -> Row? {
        guard pid > 1, pid != getpid() else { throw AVistaFault.teardown }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        let bytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        if bytes <= 0, errno == ESRCH { return nil }
        guard bytes == size, info.pbi_pid == pid, info.pbi_uid == geteuid(),
              info.pbi_start_tvsec > 0 else { throw AVistaFault.teardown }
        return Row(id: Identity(pid: pid, seconds: info.pbi_start_tvsec, micros: info.pbi_start_tvusec),
                   parent: pid_t(info.pbi_ppid), group: pid_t(info.pbi_pgid))
    }

    private static func children(_ pid: pid_t) throws -> [pid_t] {
        var ids = [pid_t](repeating: 0, count: 16)
        while ids.count <= 65536 {
            let bytes = Int32(ids.count * MemoryLayout<pid_t>.stride)
            errno = 0
            let count = proc_listchildpids(pid, &ids, bytes)
            guard count >= 0, count != 0 || errno == 0 else { throw AVistaFault.teardown }
            if count < ids.count { return Array(ids.prefix(Int(count))) }
            ids += repeatElement(0, count: ids.count)
        }
        throw AVistaFault.teardown
    }

    /// An orphan born between snapshots can still veto cleanup. The group is
    /// checked for emptiness only, never signalled, even if its ID is recycled.
    static func groupEmpty(_ group: pid_t) -> Bool? {
        guard group > 1 else { return nil }
        var member: pid_t = 0
        errno = 0
        let count = proc_listpgrppids(group, &member, Int32(MemoryLayout<pid_t>.stride))
        guard count >= 0, count != 0 || errno == 0 else { return nil }
        return count == 0
    }

    @discardableResult
    mutating func signalRoot(_ number: Int32) -> Bool {
        Self.signal(root, number) { rootGroups.insert($0) }
    }

    @discardableResult
    static func signal(_ id: Identity, _ number: Int32, observedGroup: (pid_t) -> Void = { _ in }) -> Bool {
        guard let current = try? read(id.pid), current.id == id else { return false }
        let sent = Darwin.kill(id.pid, number) == 0
        observedGroup(current.group)
        return sent
    }
}
#endif
