#if os(macOS)
import Foundation
import Darwin
import Testing
import KoeBridgeCore
@testable import KoeBridge

struct AVistaLabTests {
    private let id = UUID()
    private let dir = URL(fileURLWithPath: "/synthetic")
    private let rev = AVistaSpec.revision
    private var clip: AVistaClip { AVistaClip(duration: 1000, audioOffset: 3, videoOffset: 8, fps: 29.97) }

    private func data(_ fields: [String: Any]) throws -> Data {
        var obj: [String: Any] = ["protocol": 1, "type": "result", "request_id": id.uuidString.lowercased()]
        obj.merge(fields) { _, new in new }
        return try JSONSerialization.data(withJSONObject: obj)
    }
    private func hello(_ overrides: [String: Any] = [:]) throws -> AVistaHello {
        var fields: [String: Any] = [
            "model_id": AVistaSpec.model, "model_revision": rev, "sidecar_version": "0.1.0-mock",
            "model_sha256": AVistaSpec.weights,
            "devices": ["cpu": true, "mps": false], "offline": true, "max_duration_ms": 60000
        ]
        fields.merge(overrides) { _, new in new }
        return try AVistaWire.hello(data(fields), id: id)
    }
    private func result(_ overrides: [String: Any] = [:]) throws -> AVistaResult {
        var fields: [String: Any] = [
            "text": "", "device": "cpu", "model_revision": rev, "frames_total": 25, "frames_mouth_detected": 20,
            "sync_offset_ms": 5, "timings_ms": ["load": 2,"mouth": 3,"preprocess": 4,"inference": 5,"total": 16],
            "peak_rss_bytes": NSNull(), "warnings": [String]()
        ]
        fields.merge(overrides) { _, new in new }
        return try AVistaWire.result(data(fields), id: id, hello: hello(), selected: "auto")
    }
    @Test func measurementMetadataOmitsRecognitionText() throws {
        let answer = try result([
            "text": "this must not be exported",
            "peak_rss_bytes": 12345
        ])
        let take = UUID()
        let metadata = AVistaTakeMetadata.make(takeID: take, clip: clip, result: answer,
                                               exportedAt: "2026-01-02T03:04:05Z")
        let data = try JSONEncoder().encode(metadata)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["text"] == nil)
        #expect(metadata.take_id == take.uuidString.lowercased())
        #expect(metadata.exported_at == "2026-01-02T03:04:05Z")
        #expect(metadata.duration_ms == clip.duration)
        #expect(metadata.audio_offset_ms == clip.audioOffset)
        #expect(metadata.video_offset_ms == clip.videoOffset)
        #expect(metadata.fps == clip.fps)
        #expect(metadata.frames_total == answer.frames_total)
        #expect(metadata.frames_mouth_detected == answer.frames_mouth_detected)
        #expect(metadata.sync_offset_ms == answer.sync_offset_ms)
        #expect(metadata.device == answer.device)
        #expect(metadata.model_revision == answer.model_revision)
        #expect(metadata.timing_total_ms == answer.timings_ms.total)
        #expect(metadata.peak_rss_bytes == 12345)
    }
    @Test func measurementExportWritesPrivateMatchingFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("koebridge-measurement-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("audio.wav")
        let wav = try AVistaFiles.wav(Data([0, 0, 1, 0]))
        try wav.write(to: audio)
        let metadata = AVistaTakeMetadata.make(takeID: UUID(), clip: clip, result: try result(),
                                               exportedAt: "2026-01-02T03:04:05Z")

        try AVistaMeasurement.export(audio: audio, metadata: metadata, folder: root)

        let exportedAudio = root.appendingPathComponent("take-\(metadata.take_id).wav")
        let exportedMetadata = root.appendingPathComponent("take-\(metadata.take_id).json")
        var audioStat = stat()
        var metadataStat = stat()
        #expect(lstat(exportedAudio.path, &audioStat) == 0)
        #expect(lstat(exportedMetadata.path, &metadataStat) == 0)
        #expect((audioStat.st_mode & 0o7777) == 0o600)
        #expect((metadataStat.st_mode & 0o7777) == 0o600)
        #expect(try Data(contentsOf: exportedAudio) == wav)
        #expect(try JSONDecoder().decode(AVistaTakeMetadata.self,
                                        from: Data(contentsOf: exportedMetadata)) == metadata)
    }
    @Test func measurementExportFailureLeavesNoPartialFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("koebridge-measurement-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let metadata = AVistaTakeMetadata.make(takeID: UUID(), clip: clip, result: try result(),
                                               exportedAt: "2026-01-02T03:04:05Z")

        #expect(throws: AVistaFault.measurement) {
            try AVistaMeasurement.export(audio: root.appendingPathComponent("missing.wav"),
                                         metadata: metadata, folder: root)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
    @Test func uniform25FPSAdmitted() throws {
        var timing = AVistaCadence()
        for i in 0..<125 { try timing.append(Double(i) / 25) }
        #expect(abs(try timing.checkedFrameRate() - 25) < 1e-6)
    }
    @Test func midpointDropRejectedDespitePlausibleAverageFPS() throws {
        var timing = AVistaCadence()
        for i in 0..<125 where i != 62 { try timing.append(Double(i) / 25) }
        #expect(throws: AVistaFault.cadence) { _ = try timing.checkedFrameRate() }
    }
    @Test func exactTwelveMillisecondsAccepted() throws {
        var timing = AVistaCadence()
        for t in [0, 0.040, 0.092, 0.120, 0.160] { try timing.append(t) }
        #expect(abs(try timing.checkedFrameRate() - 25) < 1e-6)
    }
    @Test func jitterBeyondTwelveMillisecondsRejected() throws {
        var timing = AVistaCadence()
        for t in [0, 0.040, 0.09201, 0.120, 0.160] { try timing.append(t) }
        #expect(throws: AVistaFault.cadence) { _ = try timing.checkedFrameRate() }
    }
    @Test func sixtyFPSMiddleDropRejected() throws {
        var timing = AVistaCadence()
        for i in 0...60 where i != 30 { try timing.append(Double(i) / 60) }
        #expect(throws: AVistaFault.cadence) { _ = try timing.checkedFrameRate() }
    }
    @Test func nonFiniteAndDuplicateSamplesRejected() throws {
        var timing = AVistaCadence()
        try timing.append(0.040)
        #expect(throws: AVistaFault.cadence) { try timing.append(.nan) }
        #expect(throws: AVistaFault.cadence) { try timing.append(0.040) }
    }
    @Test func nonFiniteCaptureTimestampIsCadence() {
        #expect(throws: AVistaFault.cadence) {
            try AVistaCapture.validateFrameTimestamp(presentation: .nan, host: 1)
        }
        #expect(throws: AVistaFault.cadence) {
            try AVistaCapture.validateFrameTimestamp(presentation: 1, host: .infinity)
        }
    }
    @Test func lateFirstCaptureCannotAffectSecond() {
        var epoch = AVistaCaptureEpoch()
        let first = epoch.begin()
        #expect(epoch.allows(first))
        epoch.invalidate()
        #expect(!epoch.allows(first))
        let second = epoch.begin()
        #expect(!epoch.allows(first) && epoch.allows(second))
    }
    @Test func teardownTimeoutCannotBeRewrittenByLateCallback() async {
        let confirmed = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let reply = AVistaCancelReply(c)
            reply.send(false)
            reply.send(true)
        }
        #expect(!confirmed)
    }
    @Test func mp4WirePathMatchesCandidate() throws {
        let encoded = try AVistaWire.request("transcribe", id: id, dir: dir, clip: clip)
        let obj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(obj["video_path"] as? String == "\(dir.path)/video.mp4")
    }
    @Test func individuallyLegalStartsAndDurationsCanFailCommonWindow() throws {
        var timing = AVistaCadence()
        for i in 0..<25 { try timing.append(Double(i) / 25) }
        try timing.validateAudioOverlap(milliseconds: 1_019, offsetMS: -100, rate: 25)
        #expect(throws: AVistaFault.sync) {
            try timing.validateAudioOverlap(milliseconds: 900, offsetMS: 100, rate: 25)
        }
    }
    @MainActor @Test func directSidecarExitMustProveChildSettlement() {
        for code in [Int32(0), 124, 143, 129] {
            #expect(AVistaProcess.confirmedExit(launched: true, forced: false, wasSignal: false, code: code))
        }
        for code in [Int32(1), 2, 125, 137] {
            #expect(!AVistaProcess.confirmedExit(launched: true, forced: false, wasSignal: false, code: code))
        }
        #expect(!AVistaProcess.confirmedExit(launched: true, forced: false, wasSignal: true, code: 15))
        #expect(!AVistaProcess.confirmedExit(launched: true, forced: true, wasSignal: false, code: 0))
    }
    @Test func defaultsOff() { #expect(AVistaSession().phase == .off) }
    @Test func locked() { #expect(!SettingsSection.avista.isAvailable(developerToolsUnlocked: false)) }
    @Test func unlocked() { #expect(SettingsSection.avista.isAvailable(developerToolsUnlocked: true)) }
    @Test func developerGroup() { #expect(SettingsSection.avista.group == "開発ツール") }
    @Test func noSearchEvenWhenUnlocked() {
        #expect(!SettingsSearchCatalog.entries.contains { $0.section == .avista })
        for q in ["AVista", "βラボ", "カメラ", "録画"] {
            #expect(!SettingsSearchCatalog.find(q, developerToolsUnlocked: true).contains { $0.section == .avista })
        }
    }
    @Test func relockPrunesNavigation() {
        var nav = SettingsNavigation()
        nav.select(.avista)
        nav.pruneUnavailable({ $0.isAvailable(developerToolsUnlocked: false) }, fallback: .voice)
        #expect(!nav.pages.contains(.avista))
    }
    @Test func staleAuthorizationAfterCancel() {
        var state = AVistaSession()
        let previous = state.enter(.authorizing)
        _ = state.enter(.stopping)
        #expect(!state.current(previous))
    }
    @Test func staleReplyAfterTeardown() {
        var state = AVistaSession()
        let previous = state.enter(.recognizing)
        _ = state.enter(.off)
        _ = state.enter(.recognizing)
        #expect(!state.current(previous))
    }
    @Test func busyDeniesRecord() { #expect(!AVistaSession.canRecord(.preview, unlocked: true, busy: true)) }
    @Test func injectMockOnlyInTest() throws {
        let mock = AVistaWire.Identity(revision: String(repeating: "a", count: 40),
                                       weights: String(repeating: "b", count: 64))
        let bytes = try data([
            "model_id": AVistaSpec.model, "sidecar_version": "0.1.0-mock",
            "model_revision": mock.revision, "model_sha256": mock.weights,
            "devices": ["cpu": true, "mps": false], "offline": true, "max_duration_ms": 60000
        ])
        #expect(throws: AVistaFault.remote("model_hash_mismatch")) { _ = try AVistaWire.hello(bytes, id: id) }
        let accepted = try AVistaWire.hello(bytes, id: id, pinned: mock)
        #expect(accepted.model_revision == mock.revision)
    }
    @Test func noImplicitRecord() { #expect(!AVistaSession.canRecord(.ready, unlocked: true, busy: false)) }
    @Test func previewCanRecord() { #expect(AVistaSession.canRecord(.preview, unlocked: true, busy: false)) }
    @Test func relockedNoRecord() { #expect(!AVistaSession.canRecord(.preview, unlocked: false, busy: false)) }
    @Test func cameraWithoutKey() {
        #expect(throws: AVistaFault.cameraKey) { try AVistaSession.authorize(camera: true, hasInfo: false, granted: false) }
    }
    @Test func cameraDenied() {
        #expect(throws: AVistaFault.deniedCamera) { try AVistaSession.authorize(camera: true, hasInfo: true, granted: false) }
    }
    @Test func micDenied() {
        #expect(throws: AVistaFault.deniedMic) { try AVistaSession.authorize(camera: false, hasInfo: true, granted: false) }
    }
    @Test func fixedArguments() {
        let manifest = URL(fileURLWithPath: "/mock config.json")
        #expect(AVistaSpec.args(root: dir, manifest: manifest) ==
            ["serve","--protocol","1","--allowed-root",dir.path,"--model-manifest",manifest.path])
    }
    @Test func noNetworkDefaults() {
        #expect(AVistaSpec.offline["HF_HUB_OFFLINE"] == "1")
        #expect(AVistaSpec.offline["TRANSFORMERS_OFFLINE"] == "1")
    }
    @Test func launchEnvironmentIsAnExactAllowlistPerDevice() {
        let offline = [
            "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "HF_DATASETS_OFFLINE": "1",
            "PYTHONDONTWRITEBYTECODE": "1", "PYTHONUNBUFFERED": "1", "PYTHONNOUSERSITE": "1",
            "LANG": "en_US.UTF-8"
        ]
        var mps = offline
        mps["AVISTA_MPS_FALLBACK"] = "1"
        #expect(AVistaSpec.offline == offline)
        #expect(AVistaSpec.environment(device: "mps") == mps)
        for device in ["auto", "cpu", "MPS", "mps ", ""] {
            #expect(AVistaSpec.environment(device: device) == offline)
        }
    }
    @Test func processingChoicesFollowEachHello() throws {
        let both = try hello(["devices": ["cpu": true, "mps": true]])
        let cpuOnly = try hello()
        let mpsOnly = try hello(["devices": ["cpu": false, "mps": true]])
        #expect(both.devices.choices == ["auto", "cpu", "mps"])
        #expect(cpuOnly.devices.choices == ["auto", "cpu"])
        #expect(mpsOnly.devices.choices == ["mps"])
        #expect(throws: AVistaFault.malformed) {
            _ = try hello(["devices": ["cpu": true]])
        }
        #expect(throws: AVistaFault.malformed) {
            _ = try hello(["devices": ["cpu": false, "mps": false]])
        }
    }
    // Keep the real five-second hello deadline. Parallel suites can occupy the
    // test runner's MainActor beyond it, so give each handshake test its own
    // process. Throwing requirements propagate any failure to the parent.
    @Test func sidecarReceivesFallbackOnlyForMPS() async throws {
        #if compiler(>=6.2)
        try await #require(processExitsWith: .success) {
            try await AVistaLabTests.verifyChildEnvironment()
        }
        #else
        try await Self.verifyChildEnvironment()
        #endif
    }
    @MainActor private static func verifyChildEnvironment() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let executable = root.appendingPathComponent("peer")
        let manifest = root.appendingPathComponent("manifest")
        try Data().write(to: manifest)
        // The real child reports just the opt-in, never its full environment.
        let script = #"""
        #!/bin/sh
        IFS= read -r line
        id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"request_id" *: *"([^"]+)".*/\1/')
        printf '%s' "${AVISTA_MPS_FALLBACK-unset}" > "$7.observed"
        printf '{"protocol":1,"request_id":"%s","type":"result","sidecar_version":"1.0.0","model_id":"\#(AVistaSpec.model)","model_revision":"\#(AVistaSpec.revision)","model_sha256":"\#(AVistaSpec.weights)","offline":true,"max_duration_ms":60000,"devices":{"cpu":true,"mps":true}}\n' "$id"
        IFS= read -r shutdown
        """#
        try Data(script.utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        for device in ["auto", "mps", "cpu"] {
            let files = try AVistaFiles(base: root)
            let process = AVistaProcess(root: files.dir, device: device)
            do {
                _ = try await process.start(executable: executable, manifest: manifest)
                let observed = try String(contentsOf: manifest.appendingPathExtension("observed"), encoding: .utf8)
                try #require(observed == (device == "mps" ? "1" : "unset"))
                try fm.removeItem(at: manifest.appendingPathExtension("observed"))
            } catch {
                try await process.stop()
                throw error
            }
            try await process.stop()
            try files.dispose()
        }
    }
    @Test func automaticConnectionRelaunchesForMPSOnlyAndRespectsExplicitDevices() async throws {
        #if compiler(>=6.2)
        try await #require(processExitsWith: .success) {
            try await AVistaLabTests.verifyDeviceConnections()
        }
        #else
        try await Self.verifyDeviceConnections()
        #endif
    }
    @MainActor private static func verifyDeviceConnections() async throws {
        let fm = FileManager.default
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        DeveloperToolsUnlockStore.setUnlocked(true, defaults: defaults)
        let root = fm.temporaryDirectory.appendingPathComponent(suite)
        let sidecar = root.appendingPathComponent("sidecar")
        try fm.createDirectory(at: sidecar, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let executable = sidecar.appendingPathComponent("avista_v1")
        let manifest = sidecar.appendingPathComponent("MODEL_MANIFEST.json")
        let observed = manifest.appendingPathExtension("observed")
        // Report the launch opt-in in the version so a stale first hello cannot pass.
        let script = #"""
        #!/bin/sh
        IFS= read -r line
        id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"request_id" *: *"([^"]+)".*/\1/')
        read -r cpu mps < "$7"
        printf '%s\n' "${AVISTA_MPS_FALLBACK-unset}" >> "$7.observed"
        printf '{"protocol":1,"request_id":"%s","type":"result","sidecar_version":"1.0.%s","model_id":"\#(AVistaSpec.model)","model_revision":"\#(AVistaSpec.revision)","model_sha256":"\#(AVistaSpec.weights)","offline":true,"max_duration_ms":60000,"devices":{"cpu":%s,"mps":%s}}\n' "$id" "${AVISTA_MPS_FALLBACK-0}" "$cpu" "$mps"
        IFS= read -r shutdown
        """#
        try Data(script.utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let lab = AVistaLab(defaults: defaults, sidecarRoot: root, temporaryDirectory: root)
        func waitForConnectionOrStop() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(20))
            while lab.phase == .connecting || lab.phase == .stopping {
                guard ContinuousClock.now < deadline else { throw AVistaFault.timeout }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        for (devices, expected) in [("false true", "mps"), ("true false", "auto"), ("true true", "auto")] {
            try Data("\(devices)\n".utf8).write(to: manifest)
            lab.enable()
            try #require(lab.checkedDevices == nil)
            lab.connect()
            try await waitForConnectionOrStop()
            let phase = lab.phase, device = lab.device, version = lab.hello?.sidecar_version
            lab.stop()
            try await waitForConnectionOrStop()
            try #require(phase == .ready)
            try #require(device == expected)
            try #require(version == (expected == "mps" ? "1.0.1" : "1.0.0"))
            try #require(lab.phase == .off)
            let launches = try String(contentsOf: observed, encoding: .utf8)
            try #require(launches == (expected == "mps" ? "unset\n1\n" : "unset\n"))
            try fm.removeItem(at: observed)
        }
        // An explicit selection cannot switch to the other device if availability changes.
        for (choice, remaining) in [("cpu", "false true"), ("mps", "true false")] {
            try Data("true true\n".utf8).write(to: manifest)
            lab.enable()
            lab.connect(checkDevicesOnly: true)
            try await waitForConnectionOrStop()
            try #require(lab.phase == .setup)
            lab.selectDevice(choice)
            try #require(lab.device == choice)
            try Data("\(remaining)\n".utf8).write(to: manifest)
            lab.connect()
            try await waitForConnectionOrStop()
            let phase = lab.phase, hello = lab.hello
            lab.stop()
            try await waitForConnectionOrStop()
            try #require(phase == .failure(.remote("device_unavailable")))
            try #require(hello == nil)
        }
    }
    @Test func helloAcceptsExtraField() throws {
        let h = try hello(["future": 1])
        #expect(h.offline && h.devices.cpu && !h.devices.mps)
    }
    @Test func onlineRejected() {
        #expect(throws: AVistaFault.malformed) { _ = try hello(["offline": false]) }
    }
    @Test func badRevision() {
        #expect(throws: AVistaFault.malformed) { _ = try hello(["model_revision": "8b72430"]) }
    }
    @Test func badDigest() {
        #expect(throws: AVistaFault.malformed) { _ = try hello(["model_sha256": "missing"]) }
    }
    @Test func sameShortRevisionDifferentSuffix() {
        let other = "8b72430" + String(repeating: "0", count: 33)
        #expect(throws: AVistaFault.remote("model_hash_mismatch")) {
            _ = try hello(["model_revision": other])
        }
    }
    @Test func differentFullDigest() {
        #expect(throws: AVistaFault.remote("model_hash_mismatch")) {
            _ = try hello(["model_sha256": String(repeating: "c", count: 64)])
        }
    }
    @Test func unknownRSSIsNotZero() {
        #expect(throws: AVistaFault.malformed) { _ = try result(["peak_rss_bytes": 0]) }
    }
    @Test func tooHighFPSRejected() {
        #expect(throws: AVistaFault.sync) {
            try AVistaClip(duration: 1000, audioOffset: 0, videoOffset: 0, fps: 61).validate()
        }
    }
    @Test func protocolMismatch() {
        #expect(throws: AVistaFault.malformed) { _ = try hello(["protocol": 2]) }
    }
    @Test func unknownType() {
        #expect(throws: AVistaFault.malformed) { _ = try hello(["type": "other"]) }
    }
    @Test func wrongRequestID() {
        #expect(throws: AVistaFault.malformed) { _ = try hello(["request_id": UUID().uuidString]) }
    }
    @Test func badJSON() {
        #expect(throws: AVistaFault.malformed) { _ = try AVistaWire.hello(Data([123]), id: id) }
    }
    @Test func partialReply() throws {
        var line = AVistaLine()
        let a = try line.push(Data([123]))
        let b = try line.push(Data([125,10]))
        #expect(a == nil && b == Data([123,125]))
    }
    @Test func exactLineLimit() throws {
        var line = AVistaLine()
        var full = Data(repeating: 65, count: 65535)
        full.append(10)
        let accepted = try line.push(full)
        #expect(accepted?.count == 65535)
    }
    @Test func noNewlineAtCap() {
        var line = AVistaLine()
        #expect(throws: AVistaFault.oversized) { _ = try line.push(Data(repeating: 65, count: 65536)) }
    }
    @Test func doubledLines() {
        var line = AVistaLine()
        #expect(throws: AVistaFault.malformed) { _ = try line.push(Data([65,10,65,10])) }
    }
    @Test func transcribeFields() throws {
        let encoded = try AVistaWire.request("transcribe", id: id, dir: dir, clip: clip, device: "cpu")
        let obj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(obj.count == 15)
        #expect(obj["num_beams"] as? Int == 5 && obj["max_new_tokens"] as? Int == 256)
        #expect(obj["audio_format"] as? String == "wav_pcm_s16le_16000_mono")
        #expect(obj["audio_start_offset_ms"] as? Int == 3 && obj["video_start_offset_ms"] as? Int == 8)
        #expect(obj["deadline_ms"] as? Int == 120000)
        #expect(encoded.last == 10)
    }
    @Test func limitDuration() throws {
        try AVistaClip(duration: 60000, audioOffset: 0, videoOffset: 120, fps: 30).validate()
    }
    @Test func durationExcess() {
        #expect(throws: AVistaFault.sync) { try AVistaClip(duration: 60001, audioOffset: 0, videoOffset: 0, fps: 30).validate() }
    }
    @Test func syncExcess() {
        #expect(throws: AVistaFault.sync) { try AVistaClip(duration: 60000, audioOffset: 121, videoOffset: 0, fps: 30).validate() }
    }
    @Test func unknownCodeIsNotDisplayed() {
        #expect(throws: AVistaFault.malformed) {
            _ = try hello(["type": "error","code": "anything","retryable":false,"safe_message":""])
        }
    }
    @Test func timeoutIsClassified() {
        #expect(throws: AVistaFault.timeout) {
            _ = try hello(["type": "error","code": "timeout","retryable":true,"safe_message":""])
        }
        #expect(AVistaSpec.helloMS + AVistaSpec.graceMS == 10000)
        #expect(AVistaSpec.deadlineMS + AVistaSpec.graceMS == 125000)
    }
    @Test func timeoutPrecedesChildExit() {
        #expect(throws: AVistaFault.timeout) {
            _ = try AVistaWire.requireLive(
                hello(["type":"error","code":"timeout","retryable":true,"safe_message":""]), alive: false)
        }
    }
    @Test func deadChildCannotBecomeReady() {
        #expect(throws: AVistaFault.processDied) { _ = try AVistaWire.requireLive(hello(), alive: false) }
    }
    @Test func cancelIsClassified() {
        #expect(throws: AVistaFault.cancelled) {
            _ = try hello(["type": "error","code": "cancelled","retryable":true,"safe_message":""])
        }
    }
    @Test func mockResult() throws {
        let r = try result()
        #expect(r.mouthPercent == 80 && r.peak_rss_bytes == nil && r.timings_ms.total == 16)
    }
    @Test func switchedModelRejected() {
        #expect(throws: AVistaFault.malformed) { _ = try result(["model_revision":String(repeating:"b", count:40)]) }
    }
    @Test func falseMPSRejected() {
        #expect(throws: AVistaFault.malformed) { _ = try result(["device":"mps"]) }
    }
    @Test func impossibleMouthCount() {
        #expect(throws: AVistaFault.malformed) { _ = try result(["frames_mouth_detected":26]) }
    }
    @Test func invalidOffsetResult() {
        #expect(throws: AVistaFault.sync) { _ = try result(["sync_offset_ms":121]) }
    }
    @Test func wavHeader() throws {
        let wav = try AVistaFiles.wav(Data(repeating: 0, count: 32000))
        #expect(wav.count == 32044 && wav.prefix(4) == Data("RIFF".utf8))
        #expect(wav.subdata(in: 24..<28) == Data([128,62,0,0]))
        #expect(wav.subdata(in: 40..<44) == Data([0,125,0,0]))
    }
    @Test func emptyPCM() {
        #expect(throws: AVistaFault.capture) { _ = try AVistaFiles.wav(Data()) }
    }
    private func isolated(_ run: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        try run(root)
    }
    @Test func successRemovesFiles() throws {
        try isolated { root in
            let files = try AVistaFiles(base: root)
            try files.writeWAV(Data([0,0]))
            try Data([1]).write(to: files.video)
            try AVistaFiles.protect(files.video)
            try files.validate()
            try files.clear()
            #expect(!FileManager.default.fileExists(atPath: files.video.path))
            #expect(!FileManager.default.fileExists(atPath: files.audio.path))
            try files.dispose()
            try files.dispose()
            #expect(!FileManager.default.fileExists(atPath: files.dir.path))
        }
    }
    @Test func staleCleanupAndActiveLease() throws {
        try isolated { root in
            let current = try AVistaFiles(base: root)
            try current.writeWAV(Data([0,0]))
            try AVistaFiles.sweep(in: root)
            #expect(FileManager.default.fileExists(atPath: current.audio.path))
            let abandoned = try AVistaFiles(base: root).dir
            try AVistaFiles.sweep(in: root)
            #expect(!FileManager.default.fileExists(atPath: abandoned.path))
            try current.dispose()
        }
    }
    @Test func livePIDDirectorySurvivesSweep() throws {
        try isolated { root in
            let dir = root.appendingPathComponent(AVistaFiles.prefix + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try AVistaFiles.recordPID(123, in: dir)
            try AVistaFiles.sweep(in: root, liveness: { _ in true })
            #expect(FileManager.default.fileExists(atPath: dir.path))
        }
    }
    @Test func deadPIDDirectoryIsSwept() throws {
        try isolated { root in
            let dir = root.appendingPathComponent(AVistaFiles.prefix + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try AVistaFiles.recordPID(123, in: dir)
            try AVistaFiles.sweep(in: root, liveness: { _ in false })
            #expect(!FileManager.default.fileExists(atPath: dir.path))
        }
    }
    @Test func malformedPIDRecordIsNotErased() throws {
        try isolated { root in
            let dir = root.appendingPathComponent(AVistaFiles.prefix + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try Data("bad\n".utf8).write(to: dir.appendingPathComponent(AVistaFiles.pidName))
            try AVistaFiles.sweep(in: root, liveness: { _ in false })
            #expect(FileManager.default.fileExists(atPath: dir.path))
        }
    }
    @Test func unknownFileIsNeverRemoved() throws {
        try isolated { root in
            let f = try AVistaFiles(base: root)
            let extra = f.dir.appendingPathComponent("unexpected")
            try Data([1]).write(to: extra)
            #expect(throws: AVistaFault.cleanup) { try f.dispose() }
            #expect(FileManager.default.fileExists(atPath: extra.path))
        }
    }
    @Test func symlinkIsNotFollowed() throws {
        try isolated { root in
            let f = try AVistaFiles(base: root)
            let target = root.appendingPathComponent("unrelated")
            try Data([2]).write(to: target)
            try FileManager.default.createSymbolicLink(at: f.audio, withDestinationURL: target)
            #expect(throws: AVistaFault.cleanup) { try f.dispose() }
            #expect(FileManager.default.fileExists(atPath: target.path))
        }
    }
    @MainActor @Test func unconfirmedStopAlertNamesFaultAndRetryLocation() {
        let alert = AVistaLab.unconfirmedStopAlert(.cleanup)
        #expect(alert.message.contains(AVistaFault.cleanup.message))
        #expect(alert.message.contains("AVistaラボページ"))
    }
    @MainActor @Test func discoverDefaultSidecarFindsExecutableAndManifest() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let sidecar = root.appendingPathComponent("sidecar", isDirectory: true)
        let executable = sidecar.appendingPathComponent("avista_v1")
        let manifest = sidecar.appendingPathComponent("MODEL_MANIFEST.json")
        try fileManager.createDirectory(at: sidecar, withIntermediateDirectories: true)
        try Data().write(to: executable)
        try Data().write(to: manifest)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o755)],
                                      ofItemAtPath: executable.path)
        let discovered = AVistaLab.discoverDefaultSidecar(in: root, fileManager: fileManager)
        #expect(discovered?.executable == executable.resolvingSymlinksInPath())
        #expect(discovered?.manifest == manifest.resolvingSymlinksInPath())
    }
    @MainActor @Test func discoverDefaultSidecarRejectsMissingManifestAndNonExecutable() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let sidecar = root.appendingPathComponent("sidecar", isDirectory: true)
        let executable = sidecar.appendingPathComponent("avista_v1")
        let manifest = sidecar.appendingPathComponent("MODEL_MANIFEST.json")
        try fileManager.createDirectory(at: sidecar, withIntermediateDirectories: true)
        try Data().write(to: executable)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o755)],
                                      ofItemAtPath: executable.path)
        #expect(AVistaLab.discoverDefaultSidecar(in: root, fileManager: fileManager) == nil)
        try Data().write(to: manifest)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o644)],
                                      ofItemAtPath: executable.path)
        #expect(AVistaLab.discoverDefaultSidecar(in: root, fileManager: fileManager) == nil)
    }
}
#endif
