#if os(macOS)
import Foundation
import Darwin

/// The main actor owns the request slot. Pipe reads/writes are bounded and nonblocking.
@MainActor
final class AVistaProcess {
    private let task = Process(), input = Pipe(), output = Pipe()
    private let root: URL
    let launchDevice: String
    private var stopping = false, outstanding = false, launched = false, forced = false
    private var tree: AVistaProcessTree?
    private var cleanup: Task<Void, Error>?
    private var mediaHandedOff = false
    var onExit: (() -> Void)?
    init(root: URL, device: String = "auto") {
        self.root = root
        launchDevice = device
    }

    var isRunning: Bool { task.isRunning && !stopping }

    private static func regular(_ file: URL) -> Bool {
        var st = stat()
        return file.isFileURL && file.path.hasPrefix("/") &&
            lstat(file.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }
    func start(executable: URL, manifest: URL, helloMS: Int = AVistaSpec.helloMS,
               beforeFirstRead: (@MainActor (Process) async -> Void)? = nil) async throws -> AVistaHello {
        guard Self.regular(executable), Self.regular(manifest),
              FileManager.default.isExecutableFile(atPath: executable.path),
              FileManager.default.isReadableFile(atPath: manifest.path) else { throw AVistaFault.badFile }
        task.executableURL = executable
        task.arguments = AVistaSpec.args(root: root, manifest: manifest)
        task.environment = AVistaSpec.environment(device: launchDevice)
        task.currentDirectoryURL = root
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        let readFD = output.fileHandleForReading.fileDescriptor, writeFD = input.fileHandleForWriting.fileDescriptor
        guard fcntl(readFD, F_SETFL, O_NONBLOCK) != -1,
              fcntl(writeFD, F_SETFL, O_NONBLOCK) != -1,
              fcntl(writeFD, F_SETNOSIGPIPE, 1) != -1 else { throw AVistaFault.processDied }
        task.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.stopping, !self.outstanding else { return }
                self.onExit?()
            }
        }
        do {
            try task.run()
            launched = true
            if let beforeFirstRead { await beforeFirstRead(task) }
            guard let row = try AVistaProcessTree.read(task.processIdentifier),
                  row.parent == getpid(), task.isRunning else { throw AVistaFault.processDied }
            tree = AVistaProcessTree(root: row)
            // Foundation does not guarantee a private group. Require a leader
            // before giving out media so we can detect even an unseen orphan.
            guard row.group == row.id.pid else { throw AVistaFault.teardown }
            try AVistaFiles.recordPID(task.processIdentifier, in: root)
        } catch {
            forceStop()
            throw (error as? AVistaFault)?.at(.connect) ?? AVistaFault.processDied
        }
        let id = UUID()
        let data = try await exchange(AVistaWire.request("hello", id: id, dir: root), stage: .connect, ms: helloMS)
        return try AVistaWire.requireLive(AVistaWire.hello(data, id: id), alive: task.isRunning)
    }
    func transcribe(_ clip: AVistaClip, hello: AVistaHello, device: String) async throws -> AVistaResult {
        do {
            guard hello.devices.accepts(device) else { throw AVistaFault.remote("device_unavailable") }
            let id = UUID()
            let line = try AVistaWire.request("transcribe", id: id, dir: root, clip: clip, device: device)
            mediaHandedOff = true
            let data = try await exchange(line, stage: .transcribe, ms: clip.deadlineMS)
            return try AVistaWire.requireLive(
                AVistaWire.result(data, id: id, hello: hello, selected: device), alive: task.isRunning)
        } catch let fault as AVistaFault {
            throw fault.at(.transcribe)
        }
    }
    private func send(_ data: Data) throws {
        guard task.isRunning else { throw AVistaFault.processDied }
        let fd = input.fileHandleForWriting.fileDescriptor
        let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard count == data.count else { throw AVistaFault.processDied }
    }
    private func exchange(_ data: Data, stage: AVistaStage, ms: Int) async throws -> Data {
        guard !outstanding, !stopping else { throw AVistaFault(.cancelled, at: stage) }
        outstanding = true
        defer { outstanding = false }
        let due = ContinuousClock.now.advanced(by: .milliseconds(ms))
        try send(data)
        let fd = output.fileHandleForReading.fileDescriptor
        var bytes = [UInt8](repeating: 0, count: 8192)
        var line = AVistaLine()
        var nextScan = ContinuousClock.now
        while !stopping {
            if ContinuousClock.now >= nextScan {
                try? tree?.refresh()
                nextScan = .now.advanced(by: .milliseconds(100))
            }
            if ContinuousClock.now >= due {
                // Caller immediately enters stop(), which gives the sidecar its bounded cleanup grace.
                throw AVistaFault(.timeout, at: stage)
            }
            let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                if let reply = try line.push(Data(bytes.prefix(n))) {
                    try? tree?.refresh()
                    return reply
                }
            } else if n == 0 || !task.isRunning {
                throw line.buffer.isEmpty ? AVistaFault.processDied : AVistaFault.malformed
            } else if errno != EAGAIN && errno != EINTR {
                throw AVistaFault.processDied
            } else {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        throw AVistaFault(.cancelled, at: stage)
    }
    // Also used for setup failures before PID registration. The owner
    // still awaits stop() before releasing the directory lease.
    private func forceStop() {
        guard task.isRunning else { return }
        try? tree?.refresh()
        if tree?.signalRoot(SIGKILL) == true { forced = true }
    }
    /// Approved A2 exit protocol: successful native-child settlement, not merely parent death.
    static func confirmedExit(launched: Bool, forced: Bool, wasSignal: Bool, code: Int32) -> Bool {
        !launched || (!forced && !wasSignal && [0, 124, 143, 129].contains(code))
    }
    func stop() async throws {
        if let cleanup { return try await cleanup.value }
        stopping = true
        task.terminationHandler = nil
        // Caller cancellation must not collapse the grace periods into a kill.
        let work = Task { try await finishStop() }
        cleanup = work
        defer { cleanup = nil }
        try await work.value
    }

    private func waitForRoot(ticks: Int) async {
        for _ in 0..<ticks {
            try? tree?.refresh()
            if !task.isRunning { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private func stopDescendants() async -> Bool {
        // If the child exited before identification, its group is unknown.
        guard var tree else { return false }
        defer { self.tree = tree }
        for (number, ticks) in [(SIGTERM, 48), (SIGKILL, 40)] {
            var sent = Set<AVistaProcessTree.Identity>()
            for _ in 0..<ticks {
                // A failed scan may still have found verified children. Retain
                // and stop those, but require a successful scan to confirm.
                let complete = (try? tree.refresh()) != nil
                if complete, tree.settled(directRunning: task.isRunning) { return true }
                for child in tree.descendants where !sent.contains(child) {
                    if AVistaProcessTree.signal(child, number) { sent.insert(child) }
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        return (try? tree.refresh()) != nil && tree.settled(directRunning: task.isRunning)
    }

    private func finishStop() async throws {
        defer { try? output.fileHandleForReading.close() }
        guard launched else {
            try? input.fileHandleForWriting.close()
            return
        }
        if tree == nil, task.isRunning, let row = try? AVistaProcessTree.read(task.processIdentifier),
           row.parent == getpid(), task.isRunning {
            tree = AVistaProcessTree(root: row)
        }
        try? tree?.refresh()
        if !outstanding {
            if task.isRunning, let line = try? AVistaWire.request("shutdown", id: UUID(), dir: root) {
                try? send(line)
            }
            try? input.fileHandleForWriting.close()
            await waitForRoot(ticks: 12)
        }
        if task.isRunning, tree != nil {
            tree?.signalRoot(SIGTERM)
            await waitForRoot(ticks: 48)
            if task.isRunning {
                forceStop()
                await waitForRoot(ticks: 40)
            }
        }
        let settled = await stopDescendants()
        try? input.fileHandleForWriting.close()
        guard !task.isRunning else { throw AVistaFault(.processDied, at: .stop) }
        // If we had to kill A outright (or it crashed by signal), an exited PID alone
        // does not prove descendants no longer hold media. Preserve files and fail closed.
        guard settled else { throw AVistaFault.teardown }
        if mediaHandedOff {
            guard Self.confirmedExit(launched: true, forced: forced,
                                     wasSignal: task.terminationReason != .exit, code: task.terminationStatus)
            else { throw AVistaFault.teardown }
        }
    }
}
#endif
