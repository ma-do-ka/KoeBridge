#if os(macOS)
import Foundation
import Darwin

/// The main actor owns the request slot. Pipe reads/writes are bounded and nonblocking.
@MainActor
final class AVistaProcess {
    private let task = Process(), input = Pipe(), output = Pipe()
    private let root: URL
    private var stopping = false, outstanding = false, launched = false, forced = false
    private var mediaHandedOff = false
    var onExit: (() -> Void)?
    init(root: URL) { self.root = root }

    private static func regular(_ file: URL) -> Bool {
        var st = stat()
        return file.isFileURL && file.path.hasPrefix("/") &&
            lstat(file.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }
    func start(executable: URL, manifest: URL, helloMS: Int = AVistaSpec.helloMS) async throws -> AVistaHello {
        guard Self.regular(executable), Self.regular(manifest),
              FileManager.default.isExecutableFile(atPath: executable.path),
              FileManager.default.isReadableFile(atPath: manifest.path) else { throw AVistaFault.badFile }
        task.executableURL = executable
        task.arguments = AVistaSpec.args(root: root, manifest: manifest)
        task.environment = AVistaSpec.offline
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
            let data = try await exchange(line, stage: .transcribe, ms: AVistaSpec.deadlineMS)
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
        while !stopping {
            if ContinuousClock.now >= due {
                // Caller immediately enters stop(), which gives the sidecar its bounded cleanup grace.
                throw AVistaFault(.timeout, at: stage)
            }
            let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                if let reply = try line.push(Data(bytes.prefix(n))) { return reply }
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
    private func forceStop() {
        if task.isRunning {
            forced = true
            _ = Darwin.kill(task.processIdentifier, SIGKILL)
        }
    }
    /// Approved A2 exit protocol: successful native-child settlement, not merely parent death.
    static func confirmedExit(launched: Bool, forced: Bool, wasSignal: Bool, code: Int32) -> Bool {
        !launched || (!forced && !wasSignal && [0, 124, 143, 129].contains(code))
    }
    func stop() async throws {
        stopping = true
        task.terminationHandler = nil
        if task.isRunning && !outstanding {
            if let line = try? AVistaWire.request("shutdown", id: UUID(), dir: root) { try? send(line) }
            try? input.fileHandleForWriting.close()
            for _ in 0..<12 where task.isRunning { try? await Task.sleep(for: .milliseconds(25)) }
        }
        if task.isRunning {
            // A's SIGTERM path can first reap its owned native children. No group kill:
            // Foundation.Process does not promise a private group.
            _ = Darwin.kill(task.processIdentifier, SIGTERM)
            for _ in 0..<48 where task.isRunning { try? await Task.sleep(for: .milliseconds(25)) }
        }
        forceStop()
        for _ in 0..<40 where task.isRunning { try? await Task.sleep(for: .milliseconds(25)) }
        try? output.fileHandleForReading.close()
        try? input.fileHandleForWriting.close()
        guard !task.isRunning else { throw AVistaFault(.processDied, at: .stop) }
        // If we had to kill A outright (or it crashed by signal), an exited PID alone
        // does not prove descendants no longer hold media. Preserve files and fail closed.
        if launched, mediaHandedOff {
            guard Self.confirmedExit(launched: true, forced: forced,
                                     wasSignal: task.terminationReason != .exit, code: task.terminationStatus)
            else { throw AVistaFault.teardown }
        }
    }
}
#endif
