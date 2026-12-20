#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import KoeBridge

struct AVistaProcessTreeTests {
    private typealias Tree = AVistaProcessTree
    private func row(_ pid: pid_t, parent: pid_t, micros: UInt64 = 1) -> Tree.Row {
        .init(id: .init(pid: pid, seconds: 10, micros: micros), parent: parent, group: 20)
    }

    @Test func recursionReparentingAndReusedPID() throws {
        let root = row(20, parent: 2), child = row(21, parent: 20), leaf = row(22, parent: 21)
        var tree = Tree(root: root.id)
        var rows = [20: root, 21: child, 22: leaf, 23: row(23, parent: 99)]
        try tree.refresh(lookup: { rows[Int($0)] }, children: { pid in
            pid == 20 ? [23, 21, 21] : pid == 21 ? [22] : []
        })
        #expect(tree.descendants == [child.id, leaf.id])
        rows = [20: row(20, parent: 2, micros: 2), 21: row(21, parent: 1),
                22: row(22, parent: 21, micros: 3), 24: row(24, parent: 20)]
        try tree.refresh(lookup: { rows[Int($0)] }, children: { $0 == 20 ? [24] : [] })
        #expect(tree.descendants == [child.id])
        #expect(!tree.settled(directRunning: false, groupEmpty: true))
        try tree.refresh(lookup: { _ in nil }, children: { _ in [] })
        #expect(!tree.settled(directRunning: true, groupEmpty: true))
        #expect(!tree.settled(directRunning: false, groupEmpty: nil))
        #expect(!tree.settled(directRunning: false, groupEmpty: false))
        #expect(tree.settled(directRunning: false, groupEmpty: true))
    }

    @Test func parentReplacedDuringEnumerationCannotAuthorizeChild() throws {
        let root = row(20, parent: 2)
        var tree = Tree(root: root.id)
        var replaced = false
        try tree.refresh(lookup: { pid in
            if pid == 21 { return row(21, parent: 20) }
            return replaced ? row(20, parent: 2, micros: 2) : root
        }, children: { _ in replaced = true; return [21] })
        #expect(tree.descendants.isEmpty)
    }

    @Test func unreadableIsNotGone() throws {
        let root = row(20, parent: 2), child = row(21, parent: 20)
        var tree = Tree(root: root.id)
        try tree.refresh(lookup: { $0 == 20 ? root : child }, children: { $0 == 20 ? [21] : [] })
        #expect(throws: AVistaFault.teardown) {
            try tree.refresh(lookup: { pid in
                if pid == 21 { throw AVistaFault.teardown }
                return nil
            }, children: { _ in [] })
        }
        #expect(tree.descendants == [child.id])
    }

    @Test func staleSweepWaitsForTheGroupAfterLeaderDeath() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let dir = try AVistaFiles(base: base).dir
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "/bin/sleep 1 & exit 0"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        let leader = task.processIdentifier
        try AVistaFiles.recordPID(leader, in: dir)
        task.waitUntilExit()
        #expect(Tree.groupEmpty(leader) == false)
        try AVistaFiles.sweep(in: base)
        #expect(fm.fileExists(atPath: dir.path))
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while Tree.groupEmpty(leader) != true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try AVistaFiles.sweep(in: base)
        #expect(!fm.fileExists(atPath: dir.path))
    }

    @MainActor @Test func cancelledStopStillReapsTermIgnoringOrphan() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let files = try AVistaFiles(base: base)
        let exe = base.appendingPathComponent("fixture")
        // The shell exits cleanly on shutdown. Its child ignores TERM and
        // outlives the shell, but self-expires even if the test aborts.
        let script = #"""
        #!/bin/sh
        trap '' TERM
        /bin/sleep 12 &
        echo $! > child
        read req
        id=$(printf '%s' "$req" | /usr/bin/sed -E 's/.*"request_id":"([^"]+)".*/\1/')
        printf '{"protocol":1,"request_id":"%s","type":"result","model_id":"\#(AVistaSpec.model)","model_revision":"\#(AVistaSpec.revision)","model_sha256":"\#(AVistaSpec.weights)","devices":{"cpu":true,"mps":false},"offline":true,"sidecar_version":"1.0.0","max_duration_ms":60000}\n' "$id"
        read stop
        exit 0
        """#
        try Data(script.utf8).write(to: exe)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
        let runner = AVistaProcess(root: files.dir)
        _ = try await runner.start(executable: exe, manifest: exe)
        let record = files.dir.appendingPathComponent("child")
        let raw = try String(contentsOf: record, encoding: .utf8)
        let pid = try #require(pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)))
        try fm.removeItem(at: record)
        let child = try #require(try Tree.read(pid))
        let stale = Tree.Identity(pid: pid, seconds: child.id.seconds, micros: child.id.micros + 1)
        #expect(!Tree.signal(stale, 0))
        #expect(Tree.signal(child.id, 0))
        try files.clear()
        #expect(fm.fileExists(atPath: files.dir.appendingPathComponent(AVistaFiles.pidName).path))
        let stopping = Task { try await runner.stop() }
        try await Task.sleep(for: .milliseconds(100))
        stopping.cancel()
        try await runner.stop()
        try await stopping.value
        #expect(try Tree.read(pid) == nil)
        #expect(Tree.groupEmpty(child.group) == true)
        try files.removeStoppedPID()
        #expect(!fm.fileExists(atPath: files.dir.appendingPathComponent(AVistaFiles.pidName).path))
        try files.dispose()
        #expect(!fm.fileExists(atPath: files.dir.path))
    }
}
#endif
