#if os(macOS)
import Foundation
import Darwin

/// One directory per sidecar. Hold an exclusive fd so a new window cannot reap a live take.
final class AVistaFiles {
    static let prefix = "dev.koebridge.avista-"
    static let pidName = "sidecar.pid"
    let dir: URL
    var audio: URL { dir.appendingPathComponent("audio.wav") }
    var video: URL { dir.appendingPathComponent(AVistaSpec.videoName) }
    private var lease: Int32 = -1
    private static func owned(_ path: URL, directory: Bool) -> Bool {
        var s = stat()
        guard lstat(path.path, &s) == 0, s.st_uid == geteuid() else { return false }
        return directory ? (s.st_mode & S_IFMT) == S_IFDIR && (s.st_mode & 0o7777) == 0o700 :
            (s.st_mode & S_IFMT) == S_IFREG && s.st_nlink == 1
    }
    private static func lock(_ dir: URL) -> Int32 {
        open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | O_EXLOCK)
    }
    private static func pidRecord(in root: URL) -> String? {
        let file = root.appendingPathComponent(pidName)
        var st = stat()
        guard lstat(file.path, &st) == 0 else { return errno == ENOENT ? nil : "" }
        guard owned(file, directory: false), let data = try? Data(contentsOf: file),
              data.count <= 32, let record = String(data: data, encoding: .utf8) else { return "" }
        return record
    }
    static func mayErase(pidRecord: String?, liveness: (pid_t) -> Bool?) -> Bool {
        guard let pidRecord else { return true }
        guard pidRecord.last == "\n", !pidRecord.dropLast().isEmpty,
              pidRecord.dropLast().allSatisfy(\.isNumber),
              let pid = pid_t(pidRecord.dropLast()), pid > 0 else { return false }
        return liveness(pid) == false
    }
    static func recordPID(_ pid: pid_t, in root: URL) throws {
        guard pid > 0 else { throw AVistaFault.cleanup }
        let file = root.appendingPathComponent(pidName)
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AVistaFault.cleanup }
        defer { close(fd) }
        let data = Data("\(pid)\n".utf8)
        let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard count == data.count else {
            _ = unlink(file.path)
            throw AVistaFault.cleanup
        }
    }
    static func sweep(in base: URL = FileManager.default.temporaryDirectory,
                      liveness: @escaping (pid_t) -> Bool? = { pid in
                          if kill(pid, 0) == 0 { return true }
                          guard errno == ESRCH else { return nil }
                          // The leader can exit before a reparented engine.
                          return AVistaProcessTree.groupEmpty(pid) == true ? false : nil
                      }) throws {
        let parent = base.resolvingSymlinksInPath()
        do {
            let all = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            for url in all where url.lastPathComponent.hasPrefix(prefix) {
                let tail = String(url.lastPathComponent.dropFirst(prefix.count))
                guard UUID(uuidString: tail) != nil, owned(url, directory: true) else { continue }
                let fd = lock(url)
                if fd < 0 {
                    if errno == EWOULDBLOCK || errno == ENOENT { continue }
                    throw AVistaFault.cleanup
                }
                defer { close(fd) }
                guard mayErase(pidRecord: pidRecord(in: url), liveness: liveness) else { continue }
                try eraseMedia(in: url)
                guard rmdir(url.path) == 0 else { throw AVistaFault.cleanup }
            }
        } catch { throw AVistaFault.cleanup }
    }
    init(base: URL = FileManager.default.temporaryDirectory) throws {
        let parent = base.resolvingSymlinksInPath()
        try Self.sweep(in: parent)
        dir = parent.appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: true)
        guard mkdir(dir.path, 0o700) == 0 else { throw AVistaFault.disk }
        lease = Self.lock(dir)
        guard lease >= 0, Self.owned(dir, directory: true) else {
            if lease >= 0 { close(lease); lease = -1 }
            guard rmdir(dir.path) == 0 else { throw AVistaFault.cleanup }
            throw AVistaFault.disk
        }
    }
    deinit { if lease >= 0 { close(lease) } }
    private static func eraseMedia(in root: URL, keepPID: Bool = false) throws {
        guard owned(root, directory: true) else { throw AVistaFault.cleanup }
        var failed = false
        for leaf in [AVistaSpec.videoName, "video.mov", "audio.wav", pidName] where !keepPID || leaf != pidName {
            let file = root.appendingPathComponent(leaf)
            var st = stat()
            if lstat(file.path, &st) != 0 {
                if errno != ENOENT { failed = true }
            } else if !owned(file, directory: false) || unlink(file.path) != 0 {
                failed = true
            }
        }
        guard !failed, let remaining = try? FileManager.default.contentsOfDirectory(atPath: root.path),
              remaining.isEmpty || (keepPID && remaining == [pidName] &&
                  owned(root.appendingPathComponent(pidName), directory: false))
        else { throw AVistaFault.cleanup }
    }
    /// Only after the previous child has confirmed shutdown. A new hello
    /// needs its own exclusive PID record, while both media files stay put.
    func removeStoppedPID() throws {
        let file = dir.appendingPathComponent(Self.pidName)
        guard lease >= 0, Self.owned(dir, directory: true) else { throw AVistaFault.cleanup }
        if Self.pidRecord(in: dir) == nil { return } // launch failed before PID registration
        guard Self.owned(file, directory: false), unlink(file.path) == 0
        else { throw AVistaFault.cleanup }
    }
    func clear() throws { try Self.eraseMedia(in: dir, keepPID: true) }
    func dispose() throws {
        guard lease >= 0 else { return }
        try Self.eraseMedia(in: dir)
        guard rmdir(dir.path) == 0 else { throw AVistaFault.cleanup }
        close(lease)
        lease = -1
    }
    func reserveSpace() throws {
        guard let stat = try? FileManager.default.attributesOfFileSystem(forPath: dir.path),
              let free = stat[.systemFreeSize] as? NSNumber,
              free.int64Value > Int64(AVistaSpec.videoLimit + AVistaSpec.audioLimit)
        else { throw AVistaFault.disk }
    }
    static func protect(_ file: URL) throws {
        guard owned(file, directory: false) else { throw AVistaFault.badFile }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw AVistaFault.disk }
        defer { close(fd) }
        guard fchmod(fd, 0o600) == 0 else { throw AVistaFault.disk }
    }
    func validate() throws {
        guard Self.owned(dir, directory: true) else { throw AVistaFault.badFile }
        for (file, cap) in [(audio, AVistaSpec.audioLimit), (video, AVistaSpec.videoLimit)] {
            var s = stat()
            guard Self.owned(file, directory: false), lstat(file.path, &s) == 0,
                  (s.st_mode & 0o7777) == 0o600, s.st_size > 0, s.st_size <= Int64(cap),
                  file.path == file.resolvingSymlinksInPath().path else { throw AVistaFault.badFile }
        }
    }
    static func wav(_ pcm: Data) throws -> Data {
        guard !pcm.isEmpty, pcm.count % 2 == 0,
              pcm.count <= AVistaSpec.hz * 2 * (AVistaSpec.maxMS / 1000) else { throw AVistaFault.capture }
        var data = Data("RIFF".utf8)
        func add<T: FixedWidthInteger>(_ n: T) {
            withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) }
        }
        add(UInt32(36 + pcm.count))
        data.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
        add(UInt32(AVistaSpec.hz)); add(UInt32(AVistaSpec.hz * 2))
        add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: "data".utf8)
        add(UInt32(pcm.count)); data.append(pcm)
        return data
    }
    func writeWAV(_ pcm: Data) throws {
        let bytes = try Self.wav(pcm)
        let fd = open(audio.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AVistaFault.disk }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: bytes)
            try handle.close()
        } catch { throw AVistaFault.disk }
    }
}
#endif
