#if os(macOS)
import AppKit
import SwiftUI
import Foundation
import AVFoundation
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
    @Test func stageMessagesCoverEveryFaultAndPinTimeoutAdvice() {
        let timeouts: [(AVistaStage, String)] = [
            (.connect, "【接続確認（hello）】応答が制限時間内に届きませんでした。停止後に再接続してください。"),
            (.preview, "【プレビュー】制限時間を超えました。カメラの接続と許可を確認してください。"),
            (.record, "【録画】制限時間を超えました。カメラとマイクを確認してください。"),
            (.finish, "【録画終了処理】制限時間内に録画を確定できませんでした。空き容量と機器を確認してください。"),
            (.transcribe, "【認識】制限時間を超えました。停止後に短く録り直してください。"),
            (.stop, "【停止処理】制限時間を超えました。もう一度停止してください。")
        ]
        for (stage, expected) in timeouts {
            #expect(AVistaSession.Phase.failure(AVistaFault(.timeout, at: stage)).label == expected)
        }
        #expect(AVistaFault.timeout.stage == .finish)
        for kind in AVistaFault.Kind.allCases {
            for stage in AVistaStage.allCases {
                let label = AVistaSession.Phase.failure(AVistaFault(kind, at: stage)).label
                #expect(label.hasPrefix("【\(stage.label)】"))
                if stage != .transcribe { #expect(!label.contains("録り直")) }
            }
        }
        let mismatch = AVistaFault.remote("model_hash_mismatch")
        #expect(mismatch.message.contains("接続できません（model_hash_mismatch）"))
        #expect(!AVistaFault.remote("private-path").message.contains("private-path"))
    }

    @Test func unconfirmedStopRetainsTheEarlierFault() {
        let first = AVistaFault(.timeout, at: .transcribe)
        let label = AVistaSession.Phase.failure(.teardown, preceding: first).label
        #expect(label == first.message + "\n" + AVistaFault.teardown.message)
    }

    @Test func wireRejectionsKeepTheRequestStage() throws {
        for code in AVistaWire.codes {
            let fields: [String: Any] = ["type": "error", "code": code, "safe_message": "private", "retryable": true]
            let kind: AVistaFault.Kind = code == "timeout" ? .timeout : code == "cancelled" ? .cancelled : .remote
            #expect(throws: AVistaFault(kind, at: .connect, code: code)) { _ = try hello(fields) }
            #expect(throws: AVistaFault(kind, at: .transcribe, code: code)) { _ = try result(fields) }
        }
    }

    @Test func permissionStatesAndPrivacyPanes() {
        let states: [(AVAuthorizationStatus, AVistaInput.Permission)] = [
            (.notDetermined, .undecided), (.authorized, .allowed), (.denied, .denied), (.restricted, .denied)
        ]
        for (status, expected) in states { #expect(AVistaInput.Permission(status) == expected) }
        #expect(AVistaInput.camera.mediaType == .video)
        #expect(AVistaInput.microphone.mediaType == .audio)
        #expect(AVistaInput.camera.settingsURL.absoluteString.hasSuffix("?Privacy_Camera"))
        #expect(AVistaInput.microphone.settingsURL.absoluteString.hasSuffix("?Privacy_Microphone"))
        #expect(throws: AVistaFault.micKey) {
            try AVistaSession.authorize(camera: false, hasInfo: false, granted: true)
        }
    }

    @MainActor @Test func permissionsRefreshBeforeEnableWithoutLaunchingOrRequestingAccess() throws {
        try isolated { root in
            let lab = AVistaLab(sidecarRoot: root, temporaryDirectory: root, unlocked: { true },
                                record: { _ in Issue.record("No stage should have started") })
            lab.appeared()
            for input in AVistaInput.allCases {
                let actual = AVCaptureDevice.authorizationStatus(for: input.mediaType)
                #expect(lab.permissions[input] == AVistaInput.Permission(actual))
            }
            #expect(lab.phase == .off && !lab.requestingAccess && lab.session == nil)
            let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(contents.isEmpty)
        }
    }

    @MainActor @Test func stageLogIsBoundedAndDropsPayloadsAndRevokedEvents() throws {
        try isolated { root in
            let store = DiagnosticFileStore(fileURL: root.appendingPathComponent("main"),
                                            maximumFileBytes: 120, maximumGenerations: 2)
            let mirror = DiagnosticFileStore(fileURL: root.appendingPathComponent("mirror"))
            let writer = DiagnosticWriter(main: store, microphone: mirror)
            var enabled = true
            var trace = AVistaStageTrace { entry in
                DiagnosticLog.record({ entry }, enabled: { enabled }, writer: writer)
            }
            let start = ContinuousClock.now
            trace.enter(.connect, now: start)
            trace.enter(.ready, now: start.advanced(by: .milliseconds(17)))
            trace.enter(.transcribe, now: start.advanced(by: .milliseconds(40)))
            let privateResult = try result(["text": "private-transcript"])
            let fault = trace.failed(.remote("/private/fixture.wav\n" + privateResult.text),
                                     now: start.advanced(by: .milliseconds(113)))
            #expect(fault.stage == .transcribe)
            enabled = false
            trace.enter(.stop)
            _ = trace.failed(.teardown)
            writer.flush()
            #expect(writer.failedBatchCount == 0)
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(names.sorted() == ["main", "main.1"])
            func event(_ url: URL) throws -> String {
                let bytes = try Data(contentsOf: url)
                #expect(bytes.count <= 120)
                let row = try #require(String(data: bytes, encoding: .utf8))
                return String(row.drop(while: { $0 != " " }).dropFirst())
            }
            #expect(try event(store.rotatedURL) == "avista from=ready stage=transcribe elapsed_ms=23\n")
            #expect(try event(store.fileURL) == "avista stage=transcribe fault=remote elapsed_ms=73\n")
        }
    }

    // Exercise Process, the nonblocking pipe, AVistaWire, stop/cleanup and the real log store.
    // Only the protocol peer is synthetic. Its file names and error payload must never be logged.
    @MainActor @Test func failedHelloAndCancellationNeverReachCapture() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("private-\(UUID().uuidString)")
        let sidecar = root.appendingPathComponent("sidecar")
        try fm.createDirectory(at: sidecar, withIntermediateDirectories: true)
        var canRemoveRoot = true
        defer { if canRemoveRoot { try? fm.removeItem(at: root) } }
        let executable = sidecar.appendingPathComponent("avista_v1")
        let manifest = sidecar.appendingPathComponent("MODEL_MANIFEST.json")
        try Data().write(to: manifest)
        let store = DiagnosticFileStore(fileURL: root.appendingPathComponent("main"))
        let writer = DiagnosticWriter(main: store, microphone: store)
        let lab = AVistaLab(sidecarRoot: root, temporaryDirectory: root, unlocked: { true }) { entry in
            DiagnosticLog.record({ entry }, enabled: { true }, writer: writer)
        }
        func install(_ script: String) throws {
            try Data(("#!/bin/sh\nIFS= read -r line\n" + script + "\nIFS= read -r shutdown\n").utf8)
                .write(to: executable, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        func waitFor(_ condition: () -> Bool) async throws {
            // Allow for main-actor scheduling and teardown after the 5 s hello deadline.
            let deadline = ContinuousClock.now.advanced(by: .seconds(20))
            do {
                while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
                try #require(condition())
            } catch {
                // Removing the fixture during stop makes sweep fail and opens a modal alert.
                // Give cleanup its own cancellation-independent wait, then rethrow the test failure.
                lab.stop()
                canRemoveRoot = await Task { @MainActor in
                    let limit = ContinuousClock.now.advanced(by: .seconds(20))
                    while lab.phase == .stopping && ContinuousClock.now < limit {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    return lab.phase != .stopping
                }.value
                writer.flush()
                #expect(canRemoveRoot)
                throw error
            }
        }

        try install(#"""
        id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"request_id" *: *"([^"]+)".*/\1/')
        printf '{"protocol":1,"request_id":"%s","type":"error","code":"timeout","safe_message":"private-transcript.wav","retryable":true}\n' "$id"
        """#)
        lab.enable()
        lab.connect()
        try await waitFor { lab.phase == .failure(AVistaFault(.timeout, at: .connect)) }
        #expect(lab.phase.label.contains("再接続"))
        lab.refreshPermissions()
        #expect(lab.permissions.count == 2)
        lab.stop()
        try await waitFor { lab.phase == .off }

        lab.enable()
        try fm.removeItem(at: manifest)
        lab.connect()
        try await waitFor { lab.phase == .failure(.badFile) }
        lab.stop()
        try await waitFor { lab.phase == .off }
        try Data().write(to: manifest)

        try install(#": > "$7.waiting""#)
        lab.enable()
        lab.connect()
        try await waitFor { fm.fileExists(atPath: manifest.path + ".waiting") }
        lab.stop(.cancelled)
        try await waitFor { lab.phase == .failure(AVistaFault(.cancelled, at: .connect)) }
        #expect(lab.session == nil && lab.hello == nil)
        let files = try fm.contentsOfDirectory(atPath: root.path)
        #expect(!files.contains { $0.hasPrefix(AVistaFiles.prefix) })
        writer.flush()
        #expect(writer.failedBatchCount == 0)
        let log = try String(contentsOf: store.fileURL, encoding: .utf8)
        let failures = log.split(separator: "\n").filter { $0.contains(" fault=") }
        #expect(failures.count == 3)
        #expect(failures.first?.contains("stage=connect fault=timeout elapsed_ms=") == true)
        #expect(failures.dropFirst().first?.contains("stage=connect fault=badFile elapsed_ms=") == true)
        #expect(failures.last?.contains("stage=connect fault=cancelled elapsed_ms=") == true)
        for forbidden in ["private-", "avista_v1", "MODEL_MANIFEST", ".wav", "stage=ready", "stage=preview",
                          "stage=record", "stage=finish", "stage=transcribe", "stage=measurement"] {
            #expect(!log.contains(forbidden))
        }

        let space = try AVistaFiles(base: root)
        let process = AVistaProcess(root: space.dir)
        do {
            _ = try await process.start(executable: executable, manifest: manifest, helloMS: 50)
            Issue.record("A silent peer must time out")
        } catch let fault as AVistaFault {
            #expect(fault == AVistaFault(.timeout, at: .connect))
        }
        try await process.stop()
        try space.dispose()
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
    @Test func cameraPreferenceSurvivesReorderingAndTemporaryDisconnects() {
        let phone = AVistaCamera(id: "a", name: "Camera", isContinuity: true)
        let usb = AVistaCamera(id: "b", name: "Camera", isContinuity: false)
        let builtIn = AVistaCamera(id: "c", name: "Built-in", isContinuity: false)
        var selection = AVistaCameraSelection()
        #expect(selection.selected == nil)
        selection.refresh([phone])
        #expect(selection.selected == phone)
        selection.refresh([phone, builtIn])
        #expect(selection.selected == builtIn)
        for devices in [[phone, usb, builtIn], [builtIn, usb, phone]] {
            selection.refresh(devices)
            #expect(selection.choices == [usb, builtIn, phone])
            #expect(selection.selected == usb)
        }
        selection.select(phone.id)
        selection.refresh([usb, phone])
        #expect(selection.selected == phone)
        selection.refresh([usb])
        #expect(selection.selected == usb)
        selection.refresh([])
        #expect(selection.selected == nil)
        selection.refresh([usb, phone])
        #expect(selection.selected == phone)
        selection.select(usb.id)
        selection.select("stale")
        #expect(selection.selected == usb)
    }

    @Test func missingSelectedCameraCannotStartAnotherDeviceOrRecordAMode() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try AVistaFiles(base: root)
        let capture = AVistaCapture(files: files, cameraID: UUID().uuidString,
                                    fault: { _ in Issue.record("Unexpected device fault") },
                                    autoEnd: { Issue.record("Unexpected recording") })
        await #expect(throws: AVistaFault.noCamera) { try await capture.preview() }
        #expect(!capture.session.isRunning && capture.session.inputs.isEmpty)
        await #expect(throws: AVistaFault.detached) { try await capture.record() }
        #expect(capture.frameRateMode == nil)
        #expect(await capture.cancel())
        try files.dispose()
    }

    @Test func onlyAnExplicitlySupportedFixedRateGetsAnEncoderHint() {
        #expect(AVistaSpec.fps == 25)
        let discrete = AVistaFrameRateMode.decide(automatic: false, ranges: [(24, 24), (30, 30)])
        #expect(discrete == .unsupported)
        #expect(AVistaFrameRateMode.decide(automatic: false, ranges: []) == .unsupported)
        #expect(AVistaFrameRateMode.decide(automatic: false, ranges: [(24, 25)]) == .fixed)
        let automatic = AVistaFrameRateMode.decide(automatic: true, ranges: [(15, 30)])
        #expect(automatic == .automatic)
        for mode in [discrete, automatic] {
            #expect(mode.compression[AVVideoExpectedSourceFrameRateKey] == nil)
            #expect(mode.compression[AVVideoAverageBitRateKey] as? Int == 3_000_000)
        }
        let exact = AVistaFrameRateMode.decide(automatic: false, ranges: [(25, 25)])
        #expect(exact == .fixed)
        #expect(exact.compression[AVVideoExpectedSourceFrameRateKey] as? Int == 25)
    }

    @MainActor @Test func skippedFrameDurationIsDiagnosedOnlyWithConsent() throws {
        try isolated { root in
            let log = root.appendingPathComponent("main")
            let mirror = root.appendingPathComponent("mirror")
            let writer = DiagnosticWriter(main: DiagnosticFileStore(fileURL: log),
                                          microphone: DiagnosticFileStore(fileURL: mirror))
            DiagnosticLog.record({ AVistaFrameRateMode.unsupported.diagnostic }, enabled: { true }, writer: writer)
            DiagnosticLog.record({ AVistaFrameRateMode.automatic.diagnostic }, enabled: { false }, writer: writer)
            writer.flush()
            let contents = try String(contentsOf: log, encoding: .utf8)
            #expect(contents.contains("avista target_fps=25 frame_duration_fixed=false rate_mode=measured_unsupported"))
            #expect(!contents.contains("measured_auto"))
            #expect(!FileManager.default.fileExists(atPath: mirror.path))
        }
    }

    @Test func fullLengthUSBVideoKeepsMeasuredRateThroughTranscribeRequest() throws {
        for rate in [25.0, 29.97, 30.0] {
            var timing = AVistaCadence()
            let count = Int((60 * rate).rounded())
            for i in 0..<count { try timing.append(10 + Double(i) / rate) }
            let take = try timing.captureClip(pcmBytes: 1_920_000, audioOffset: 0, videoOffset: 0)
            #expect(abs(take.fps - rate) < 1e-6)
            let request = try AVistaWire.request("transcribe", id: id, dir: dir, clip: take)
            let obj = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
            let sent = try #require(obj["video_fps"] as? Double)
            #expect(abs(sent - rate) < 1e-6)
            #expect(obj.count == 15)
        }
    }

    @Test func measuredGridAcceptsUSBJitterButRejectsDriftOrMissingFrames() throws {
        func take(_ fps: Int, jitter: Double = 0, drop: Int? = nil) throws -> AVistaClip {
            var timing = AVistaCadence()
            for i in 0..<fps where i != drop {
                // Two steps keep both adjacent gaps within the median band even at 60 fps.
                let offset = i == 10 ? jitter : (i == 9 || i == 11 ? jitter / 2 : 0)
                try timing.append(Double(i) / Double(fps) + offset)
            }
            return try timing.captureClip(pcmBytes: 32_000, audioOffset: 0, videoOffset: 0)
        }
        for rate in [25, 30] {
            #expect(abs(try take(rate, jitter: 0.012).fps - Double(rate)) < 1e-6)
            #expect(throws: AVistaFault.cadence) { _ = try take(rate, jitter: 0.01201) }
        }
        #expect(throws: AVistaFault.cadence) { _ = try take(30, drop: 15) }
        #expect(abs(try take(60, jitter: 0.008).fps - 60) < 1e-6)
        #expect(throws: AVistaFault.cadence) { _ = try take(60, jitter: 0.009) }
        #expect(throws: AVistaFault.cadence) { _ = try AVistaCadence().captureClip(
            pcmBytes: 32_000, audioOffset: 0, videoOffset: 0) }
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
    @Test func manualSelectionWinsAndDiscoveryOnlyFillsMissingSlots() {
        let binary = dir.appendingPathComponent("manual")
        let model = dir.appendingPathComponent("manual.json")
        let fallback = (executable: dir.appendingPathComponent("default"),
                        manifest: dir.appendingPathComponent("default.json"))
        let both = AVistaSelection.resolve(executable: binary, manifest: model) {
            Issue.record("A complete manual selection must skip discovery")
            return fallback
        }
        #expect(both.executable == binary)
        #expect(both.manifest == model)
        #expect(!both.isDefault)
        let first = AVistaSelection.resolve(executable: binary, manifest: nil) { fallback }
        #expect(first.executable == binary)
        #expect(first.manifest == fallback.manifest)
        #expect(!first.isDefault)
        let second = AVistaSelection.resolve(executable: nil, manifest: model) { fallback }
        #expect(second.executable == fallback.executable)
        #expect(second.manifest == model)
        #expect(!second.isDefault)
        let neither = AVistaSelection.resolve(executable: nil, manifest: nil) { fallback }
        #expect(neither.isDefault)
        #expect(neither.executable == fallback.executable)
        #expect(neither.manifest == fallback.manifest)
    }

    @MainActor private func withIsolatedLab(
        operations: AVistaLab.CaptureOperations = .init(),
        _ run: @MainActor (AVistaLab, UserDefaults, URL) async throws -> Void
    ) async throws {
        let suite = "AVistaLabTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        DeveloperToolsUnlockStore.setUnlocked(true, defaults: defaults)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = AVistaLab(defaults: defaults, sidecarRoot: root, temporaryDirectory: root, operations: operations)
        do {
            try await run(lab, defaults, root)
        } catch {
            lab.stopIfActive()
            try await waitForStop(lab)
            throw error
        }
        lab.stopIfActive()
        try await waitForStop(lab)
    }

    @MainActor private func waitForStop(_ lab: AVistaLab) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while lab.phase != .off && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(lab.phase == .off)
    }

    @MainActor @Test func stopClearsSessionButKeepsOnlyManualPathsForNextEnable() async throws {
        try await withIsolatedLab { lab, defaults, root in
            let fm = FileManager.default
            let folder = root.appendingPathComponent("sidecar", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            let binary = root.appendingPathComponent("custom")
            let model = root.appendingPathComponent("custom.json")
            for url in [binary, folder.appendingPathComponent("avista_v1")] {
                try Data().write(to: url)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
            try Data().write(to: model)
            try Data().write(to: folder.appendingPathComponent("MODEL_MANIFEST.json"))
            lab.enable()
            #expect(lab.sidecarIsDefault)
            #expect(defaults.object(forKey: "avista.manualExecutablePath") == nil)
            #expect(defaults.object(forKey: "avista.manualManifestPath") == nil)
            lab.select(binary, binary: true)
            lab.select(model, binary: false)
            lab.stop()
            #expect(lab.executable == nil)
            #expect(lab.manifest == nil)
            try await waitForStop(lab)
            #expect(defaults.string(forKey: "avista.manualExecutablePath") == binary.path)
            #expect(defaults.string(forKey: "avista.manualManifestPath") == model.path)
            lab.enable()
            #expect(lab.phase == .setup)
            #expect(lab.executable == binary)
            #expect(lab.manifest == model)
            #expect(!lab.sidecarIsDefault)
            try fm.removeItem(at: model)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: binary.path)
            let reopened = AVistaLab(defaults: defaults, sidecarRoot: root, temporaryDirectory: root)
            reopened.enable()
            #expect(reopened.sidecarIsDefault)
            #expect(reopened.executable == folder.appendingPathComponent("avista_v1").resolvingSymlinksInPath())
            #expect(reopened.manifest == folder.appendingPathComponent("MODEL_MANIFEST.json").resolvingSymlinksInPath())
            reopened.stop()
            try await waitForStop(reopened)
        }
    }

    @MainActor @Test func restoredAliasesRecheckTypeAndNeverBypassLeafSymlinkCheck() async throws {
        try await withIsolatedLab { lab, defaults, root in
            let fm = FileManager.default
            let real = root.appendingPathComponent("real", isDirectory: true)
            let alias = root.appendingPathComponent("alias", isDirectory: true)
            try fm.createDirectory(at: real, withIntermediateDirectories: false)
            try fm.createSymbolicLink(at: alias, withDestinationURL: real)
            let binary = alias.appendingPathComponent("binary")
            let model = alias.appendingPathComponent("model")
            try Data().write(to: binary)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            try Data().write(to: model)
            AVistaSelection.remember(binary, binary: true, in: defaults)
            AVistaSelection.remember(model, binary: false, in: defaults)
            lab.enable()
            #expect(lab.executable == binary)
            #expect(lab.manifest == model)
            lab.stop()
            try await waitForStop(lab)
            let target = root.appendingPathComponent("target")
            try fm.moveItem(at: binary, to: target)
            try fm.createSymbolicLink(at: binary, withDestinationURL: target)
            try fm.removeItem(at: model)
            try fm.createDirectory(at: model, withIntermediateDirectories: false)
            lab.enable()
            #expect(lab.executable == nil)
            #expect(lab.manifest == nil)
            #expect(!lab.sidecarIsDefault)
        }
    }

    @Test func closeConfirmationTracksTakeAndCancellationPreservesSession() {
        var state = AVistaSession()
        for phase in [AVistaSession.Phase.startingRecording, .recording, .finishing, .recognizing] {
            let token = state.enter(phase)
            #expect(!state.phase.allowsWindowClose { false })
            #expect(state.current(token))
            #expect(state.phase == phase)
            #expect(state.phase.allowsWindowClose { true })
        }
        for phase in [AVistaSession.Phase.off, .setup, .connecting, .ready, .authorizing(.camera),
                      .preview, .result, .stopping, .failure(.cancelled)] {
            _ = state.enter(phase)
            #expect(state.phase.allowsWindowClose { false })
        }
    }

    @MainActor private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    /// Host the settings window's actual receiver, with observable history and focus.
    @MainActor private final class DestinationProbe {
        // Parallel test windows must not receive each other's destinations.
        private let center = NotificationCenter()
        private var navigation = SettingsNavigation()
        private(set) var checkedModal = false

        init(window: NSWindow) {
            navigation.select(.avista)
            let binding = Binding(get: { self.navigation }, set: { self.navigation = $0 })
            window.contentView = NSHostingView(rootView: Color.clear.modifier(
                SettingsDestinationRequests(navigation: binding, developerToolsUnlocked: true, center: center)))
            window.orderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
        }

        private func requestVoice() {
            let previous = SettingsDestination.pending
            defer { SettingsDestination.pending = previous }
            SettingsDestination.pending = "microphone-device"
            center.post(name: .settingsDestinationRequested, object: "microphone-device")
            #expect(SettingsDestination.pending == nil) // Prove the receiver actually ran.
        }

        func cancelAfterRequest(when ready: @escaping @MainActor () -> Bool = { true }) -> Timer {
            // DispatchQueue.main may be suspended inside AppKit's nested loop.
            let timer = Timer(timeInterval: 0.02, repeats: true) { timer in
                MainActor.assumeIsolated {
                    guard NSApp.modalWindow != nil, ready() else { return }
                    timer.invalidate()
                    let before = self.navigation
                    self.requestVoice()
                    #expect(self.navigation == before)
                    #expect(self.navigation.selected == .avista)
                    self.checkedModal = true
                    NSApp.stopModal(withCode: .alertFirstButtonReturn)
                }
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            return timer
        }

        func verifyAfterDismissal() {
            #expect(checkedModal)
            #expect(navigation.selected == .avista)
            requestVoice()
            #expect(navigation.selected == .voice)
            #expect(navigation.focusRequest?.id == "microphone-device")
        }
    }

    @MainActor @Test func windowCloseWhileCaptureHasStartedButRecordIsPending() async throws {
        for closeDuringStart in [false, true] {
            // Hold the return to the lab after the real serial queue has started the take.
            let gate = AsyncStream<Void>.makeStream()
            var started = false
            let operations = AVistaLab.CaptureOperations(authorize: { _ in }, preview: { _ in }, record: { capture in
                try await capture.record(prepareInputs: {})
                started = true
                for await _ in gate.stream {}
            })
            try await withIsolatedLab(operations: operations) { lab, defaults, root in
                defer { gate.continuation.finish() }
                // Exercise AVistaProcess, including its hello request ID and shutdown pipe.
                let executable = root.appendingPathComponent("sidecar")
                let manifest = root.appendingPathComponent("manifest.json")
                let script = #"""
                #!/bin/sh
                IFS= read -r hello || exit 1
                id=$(printf '%s\n' "$hello" | /usr/bin/grep -Eo '[0-9a-f-]{36}') || exit 1
                printf '{"protocol":1,"type":"result","request_id":"%s","model_id":"\#(AVistaSpec.model)","model_revision":"\#(AVistaSpec.revision)","model_sha256":"\#(AVistaSpec.weights)","sidecar_version":"0.1.0","devices":{"cpu":true,"mps":false},"offline":true,"max_duration_ms":60000}\n' "$id"
                IFS= read -r shutdown
                """#
                try Data(script.utf8).write(to: executable)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
                try Data("{}".utf8).write(to: manifest)
                _ = NSApplication.shared
                let controller = VoiceController(storageDirectory: root, settingsDefaults: defaults)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
                                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                var warnings = 0
                let monitor = AVistaWindowObserver.Monitor(lab: lab) { alert in
                    #expect(alert.alertStyle == .warning)
                    warnings += 1
                    if warnings == 2 && !closeDuringStart { return alert.runModal() }
                    return warnings == 1 ? .alertFirstButtonReturn : .alertSecondButtonReturn
                }
                monitor.attach(to: window)
                defer { withExtendedLifetime(monitor) {} }
                lab.enable()
                lab.select(executable, binary: true)
                lab.select(manifest, binary: false)
                lab.connect()
                try await waitUntil { lab.phase == .ready }
                lab.preview(controller)
                try await waitUntil { lab.phase == .preview }
                #expect(window.delegate?.windowShouldClose?(window) == true)
                #expect(warnings == 0)
                lab.record(controller)
                try await waitUntil { started }
                #expect(lab.phase == .startingRecording)
                let token = lab.state.token
                window.performClose(nil)
                #expect(warnings == 1)
                #expect(lab.state.current(token))
                #expect(controller.benchRecordingActive)
                if !closeDuringStart {
                    gate.continuation.finish()
                    try await waitUntil { lab.phase == .recording }
                    let probe = DestinationProbe(window: window)
                    let timer = probe.cancelAfterRequest()
                    defer { timer.invalidate() }
                    window.performClose(nil)
                    probe.verifyAfterDismissal()
                    #expect(lab.phase == .recording)
                    #expect(controller.benchRecordingActive)
                }
                window.performClose(nil)
                #expect(warnings == (closeDuringStart ? 2 : 3))
                #expect(lab.phase == .stopping)
                gate.continuation.finish()
                try await waitForStop(lab)
                #expect(!controller.benchRecordingActive)
            }
        }
    }

    @MainActor @Test func unconfirmedStopBlocksDestinationsOnlyWhileAlertIsVisible() async throws {
        try await withIsolatedLab { lab, _, root in
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let monitor = AVistaWindowObserver.Monitor(lab: lab)
            monitor.attach(to: window)
            let probe = DestinationProbe(window: window)
            defer { withExtendedLifetime(monitor) { window.close() } }
            lab.enable()
            // A foreign file prevents the real sweep from confirming cleanup.
            let dir = root.appendingPathComponent(AVistaFiles.prefix + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            try Data([1]).write(to: dir.appendingPathComponent("unexpected"))
            let timer = probe.cancelAfterRequest {
                guard case .failure = lab.phase else { return false }
                #expect(window.delegate?.windowShouldClose?(window) == false)
                return true
            }
            defer { timer.invalidate() }
            lab.stop()
            try await waitUntil { probe.checkedModal && !AVistaModal.isPresented }
            #expect(lab.phase == .failure(.cleanup))
            #expect(window.delegate?.windowShouldClose?(window) == true)
            probe.verifyAfterDismissal()
        }
    }

    @MainActor @Test func detachedPageKeepsSessionUntilWindowEventOrRelock() async throws {
        try await withIsolatedLab { lab, defaults, _ in
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
                                  styleMask: [.titled, .closable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let monitor = AVistaWindowObserver.Monitor(lab: lab)
            let marker = AVistaWindowObserver.Marker()
            marker.monitor = monitor
            let content = try #require(window.contentView)
            content.addSubview(marker)
            lab.enable()
            let token = lab.state.token
            marker.removeFromSuperview()
            #expect(window.delegate === monitor)
            #expect(lab.state.current(token))
            #expect(lab.phase == .setup)
            NotificationCenter.default.post(name: NSWindow.willMiniaturizeNotification, object: window)
            try await waitForStop(lab)
            lab.enable()
            DeveloperToolsUnlockStore.setUnlocked(false, defaults: defaults)
            try await waitForStop(lab)
            lab.enable()
            #expect(lab.phase == .off)
            DeveloperToolsUnlockStore.setUnlocked(true, defaults: defaults)
            lab.enable()
            #expect(lab.phase == .setup)
            window.close()
            try await waitForStop(lab)
            withExtendedLifetime(monitor) {}
        }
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
        let previous = state.enter(.authorizing(.camera))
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
        #expect(throws: AVistaFault(.malformed, at: .transcribe)) { _ = try result(["peak_rss_bytes": 0]) }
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
        #expect(obj["deadline_ms"] as? Int == 61000)
        #expect(encoded.last == 10)
    }
    @Test func transcribeDeadlineMatchesWireForShortAndLongTakes() throws {
        for (duration, expected) in [(1, 60_001), (5_000, 65_000), (30_000, 90_000),
                                     (58_000, 118_000), (60_000, 120_000)] {
            let take = AVistaClip(duration: duration, audioOffset: 0, videoOffset: 0, fps: 25)
            let line = try AVistaWire.request("transcribe", id: id, dir: dir, clip: take)
            let fields = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
            #expect(take.deadlineMS == expected)
            #expect(fields["deadline_ms"] as? Int == take.deadlineMS)
            #expect(fields.count == 15)
        }
        for invalid in [0, 60_001, Int.max] {
            let take = AVistaClip(duration: invalid, audioOffset: 0, videoOffset: 0, fps: 25)
            #expect(throws: AVistaFault.sync) {
                _ = try AVistaWire.request("transcribe", id: id, dir: dir, clip: take)
            }
        }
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
        #expect(throws: AVistaFault(.timeout, at: .connect)) {
            _ = try hello(["type": "error","code": "timeout","retryable":true,"safe_message":""])
        }
        #expect(AVistaSpec.helloMS == 30_000)
        #expect(AVistaSpec.helloMS + AVistaSpec.graceMS == 35_000)
        #expect(AVistaSpec.deadlineMS + AVistaSpec.graceMS == 125000)
    }
    @Test func connectingShowsWholeSecondsOnlyForTheCurrentAttempt() {
        let start = ContinuousClock.now
        var state = AVistaSession()
        _ = state.enter(.connecting, at: start)
        for (ms, expected) in [(0, "接続を確認中（0秒）"), (999, "接続を確認中（0秒）"),
                               (1_000, "接続を確認中（1秒）"), (5_000, "接続を確認中（5秒）"),
                               (29_999, "接続を確認中（29秒）"), (30_000, "接続を確認中（30秒）")] {
            #expect(state.statusLabel(at: start.advanced(by: .milliseconds(ms))) == expected)
        }
        let retry = start.advanced(by: .seconds(32))
        _ = state.enter(.stopping, at: retry)
        #expect(state.statusLabel(at: retry) == "停止・一時ファイル削除中")
        _ = state.enter(.connecting, at: retry)
        #expect(state.statusLabel(at: retry) == "接続を確認中（0秒）")
        _ = state.enter(.ready, at: retry)
        #expect(state.statusLabel(at: retry) == "接続済み・カメラ停止中")
    }
    @Test func timeoutPrecedesChildExit() {
        #expect(throws: AVistaFault(.timeout, at: .connect)) {
            _ = try AVistaWire.requireLive(
                hello(["type":"error","code":"timeout","retryable":true,"safe_message":""]), alive: false)
        }
    }
    @Test func deadChildCannotBecomeReady() {
        #expect(throws: AVistaFault.processDied) { _ = try AVistaWire.requireLive(hello(), alive: false) }
    }
    @Test func cancelIsClassified() {
        #expect(throws: AVistaFault(.cancelled, at: .connect)) {
            _ = try hello(["type": "error","code": "cancelled","retryable":true,"safe_message":""])
        }
    }
    @Test func mockResult() throws {
        let r = try result()
        #expect(r.mouthPercent == 80 && r.peak_rss_bytes == nil && r.timings_ms.total == 16)
    }
    @Test func switchedModelRejected() {
        #expect(throws: AVistaFault(.malformed, at: .transcribe)) { _ = try result(["model_revision":String(repeating:"b", count:40)]) }
    }
    @Test func falseMPSRejected() {
        #expect(throws: AVistaFault(.malformed, at: .transcribe)) { _ = try result(["device":"mps"]) }
    }
    @Test func impossibleMouthCount() {
        #expect(throws: AVistaFault(.malformed, at: .transcribe)) { _ = try result(["frames_mouth_detected":26]) }
    }
    @Test func invalidOffsetResult() {
        #expect(throws: AVistaFault(.sync, at: .transcribe)) { _ = try result(["sync_offset_ms":121]) }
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

// Only hardware capture and the inference peer are synthetic. Use real process
// pipes, PID files, leased media, JSON export, main-actor transitions and stop.
@Suite(.serialized)
@MainActor
struct AVistaRetainedTakeTests {
    private let fm = FileManager.default
    private let pcm = Data(repeating: 0, count: 32_000)
    private let movie = Data([0, 0, 0, 8, 102, 116, 121, 112])

    private func waitFor(sourceLocation: SourceLocation = #_sourceLocation,
                         _ condition: () -> Bool) async throws {
        // Parallel suites share MainActor. Bound the test wait separately from the wire deadlines.
        let end = ContinuousClock.now.advanced(by: .seconds(30))
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    private func withPeer(measuring: Bool = true, retryStarvedSetup: Bool = true,
                          _ body: (AVistaLab, URL, URL, URL) async throws -> Void) async throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let sidecar = root.appendingPathComponent("sidecar")
        let executable = sidecar.appendingPathComponent("avista_v1")
        let manifest = sidecar.appendingPathComponent("MODEL_MANIFEST.json")
        let export = root.appendingPathComponent("measurements")
        try fm.createDirectory(at: sidecar, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: export, withIntermediateDirectories: false)
        try Data().write(to: manifest)
        let script = #"""
        #!/bin/sh
        trap 'exit 143' TERM
        while IFS= read -r line; do
            id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"request_id" *: *"([^"]+)".*/\1/')
            case "$line" in
                *'"hello"'*)
                    printf 'H' >> "$7.calls"
                    printf '{"protocol":1,"request_id":"%s","type":"result","sidecar_version":"1.0.0","model_id":"\#(AVistaSpec.model)","model_revision":"\#(AVistaSpec.revision)","model_sha256":"\#(AVistaSpec.weights)","offline":true,"max_duration_ms":60000,"devices":{"cpu":true,"mps":false}}\n' "$id"
                    ;;
                *'"shutdown"'*) exit 0 ;;
                *'"transcribe"'*)
                    printf 'T' >> "$7.calls"
                    [ -s "$5/audio.wav" ] && [ -s "$5/video.mp4" ] || exit 1
                    case "$line" in *'"deadline_ms":61000'*) ;; *) exit 1 ;; esac
                    IFS= read -r mode < "$7"
                    case "$mode" in
                        success)
                            printf '{"protocol":1,"request_id":"%s","type":"result","text":"","device":"cpu","model_revision":"\#(AVistaSpec.revision)","frames_total":25,"frames_mouth_detected":20,"sync_offset_ms":0,"timings_ms":{"load":1,"mouth":2,"preprocess":3,"inference":4,"total":10},"peak_rss_bytes":null,"warnings":[]}\n' "$id"
                            ;;
                        wait)
                            : > "$7.waiting"
                            n=0
                            while [ "$n" -lt 500 ]; do /bin/sleep 0.02; n=$((n+1)); done
                            exit 124
                            ;;
                        *)
                            printf '{"protocol":1,"request_id":"%s","type":"error","code":"%s","safe_message":"do-not-export","retryable":true}\n' "$id" "$mode"
                            if [ "$mode" = timeout ]; then exit 124; fi
                            ;;
                    esac
                    ;;
            esac
        done
        """#
        try Data(script.utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let lab = AVistaLab(sidecarRoot: root, temporaryDirectory: root, unlocked: { true },
                            measurementFolder: { export })
        lab.enable()
        lab.measurementMode = measuring
        lab.connect()
        do {
            var lastPoll = ContinuousClock.now
            var longestGap = Duration.zero
            try await waitFor {
                let now = ContinuousClock.now
                longestGap = max(longestGap, now - lastPoll)
                lastPoll = now
                if case .failure = lab.phase { return true }
                return lab.phase == .ready
            }
            // A delayed MainActor can miss the entire hello window even with a reply in the pipe.
            // Recreate only that fixture once, before any take. Never replay the test body.
            if retryStarvedSetup, longestGap >= .milliseconds(AVistaSpec.helloMS), lab.phase == .failure(.timeout) {
                let calls = try String(contentsOf: manifest.appendingPathExtension("calls"), encoding: .utf8)
                try #require(calls == "H")
                lab.stop()
                try await waitFor { lab.phase == .off }
                print("AVista test setup: MainActor poll gap \(longestGap), restarting peer once")
                return try await withPeer(measuring: measuring, retryStarvedSetup: false, body)
            }
            try #require(lab.phase == .ready)
            let dirs = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(AVistaFiles.prefix) }
            let dir = try #require(dirs.first)
            try await body(lab, dir, manifest, export)
            lab.stop()
            try await waitFor { lab.phase == .off }
            #expect(!fm.fileExists(atPath: dir.path))
        } catch where lab.phase != .off {
            lab.stop()
            try? await waitFor { lab.phase == .off }
            throw error
        }
    }

    private func finish(_ lab: AVistaLab, _ manifest: URL, _ mode: String) throws {
        try Data((mode + "\n").utf8).write(to: manifest)
        lab.finishTake { files in
            try files.writeWAV(pcm)
            try movie.write(to: files.video)
            try AVistaFiles.protect(files.video)
            return AVistaClip(duration: 1_000, audioOffset: 0, videoOffset: 0, fps: 25)
        }
    }

    @Test(arguments: ["face_not_found", "timeout"])
    func failedSilentTakeThenSuccess(_ code: String) async throws {
        try await withPeer { lab, dir, manifest, export in
            try finish(lab, manifest, code)
            try await waitFor { if case .retained = lab.phase { return true }; return false }
            #expect(lab.phase == .retained(code == "timeout" ? AVistaFault(.timeout, at: .transcribe) : AVistaFault(.remote, at: .transcribe, code: code)))
            #expect(lab.clip?.duration == 1_000)
            #expect(lab.result == nil && !lab.didRecognize && !lab.measurementFailed)
            let wav = try AVistaFiles.wav(pcm)
            try AVistaFiles.sweep(in: dir.deletingLastPathComponent())
            #expect(try Data(contentsOf: dir.appendingPathComponent("audio.wav")) == wav)
            #expect(try Data(contentsOf: dir.appendingPathComponent("video.mp4")) == movie)
            let pair = try fm.contentsOfDirectory(at: export, includingPropertiesForKeys: nil)
            #expect(pair.count == 2)
            let json = try #require(pair.first { $0.pathExtension == "json" })
            let bytes = try Data(contentsOf: json)
            let meta = try JSONDecoder().decode(AVistaTakeMetadata.self, from: bytes)
            #expect(json.lastPathComponent == "take-\(meta.take_id).json")
            #expect(meta.error_code == code && meta.duration_ms == 1_000)
            let fields = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            #expect(Set(fields.keys) == ["take_id", "exported_at", "duration_ms", "audio_offset_ms",
                                         "video_offset_ms", "fps", "error_code"])
            #expect(try Data(contentsOf: json.deletingPathExtension().appendingPathExtension("wav")) == wav)

            try Data("success\n".utf8).write(to: manifest)
            lab.retryRecognition()
            #expect(lab.phase == .recognizing)
            lab.retryRecognition()
            try await waitFor { lab.phase == .result }
            #expect(lab.result != nil && lab.didRecognize && !lab.measurementFailed)
            #expect(try fm.contentsOfDirectory(atPath: dir.path) == [AVistaFiles.pidName])
            #expect(try fm.contentsOfDirectory(atPath: export.path).count == 2)
            #expect(try Data(contentsOf: json) == bytes)
            let calls = try String(contentsOf: manifest.appendingPathExtension("calls"), encoding: .utf8)
            #expect(calls == (code == "timeout" ? "HTHT" : "HTT"))
        }
    }

    @Test func exportFailureDoesNotHideSuccessOrSkipDeletion() async throws {
        try await withPeer { lab, dir, manifest, export in
            try fm.removeItem(at: export)
            try Data().write(to: export) // ENOTDIR from the real export path
            try finish(lab, manifest, "success")
            try await waitFor { lab.phase == .result }
            #expect(lab.measurementFailed && lab.result != nil && lab.didRecognize)
            #expect(try fm.contentsOfDirectory(atPath: dir.path) == [AVistaFiles.pidName])
        }
    }

    @Test func retryRestoresFailedExportWithoutReplacingInitialError() async throws {
        try await withPeer { lab, dir, manifest, export in
            try fm.removeItem(at: export)
            try finish(lab, manifest, "face_not_found")
            try await waitFor { lab.phase == .retained(AVistaFault(.remote, at: .transcribe, code: "face_not_found")) }
            #expect(lab.measurementFailed && lab.result == nil)
            try fm.createDirectory(at: export, withIntermediateDirectories: false)
            try Data("success\n".utf8).write(to: manifest)
            lab.retryRecognition()
            try await waitFor { lab.phase == .result }
            #expect(!lab.measurementFailed && lab.result != nil)
            let pair = try fm.contentsOfDirectory(at: export, includingPropertiesForKeys: nil)
            #expect(pair.count == 2)
            let json = try #require(pair.first { $0.pathExtension == "json" })
            let meta = try JSONDecoder().decode(AVistaTakeMetadata.self, from: Data(contentsOf: json))
            #expect(meta.error_code == "face_not_found" && meta.timing_total_ms == nil)
            #expect(try fm.contentsOfDirectory(atPath: dir.path) == [AVistaFiles.pidName])
        }
    }

    @Test func discardAndStopRemoveRetainedTakesWithoutMeasurement() async throws {
        try await withPeer(measuring: false) { lab, dir, manifest, export in
            for discard in [true, false] {
                try finish(lab, manifest, "face_not_found")
                try await waitFor { lab.phase == .retained(AVistaFault(.remote, at: .transcribe, code: "face_not_found")) }
                if discard {
                    lab.discardTake()
                    #expect(lab.phase == .ready)
                    #expect(try fm.contentsOfDirectory(atPath: dir.path) == [AVistaFiles.pidName])
                } else {
                    lab.stop()
                    try await waitFor { lab.phase == .off }
                    #expect(!fm.fileExists(atPath: dir.path))
                }
                lab.retryRecognition()
                #expect(lab.clip == nil && lab.phase != .recognizing)
            }
            #expect(try fm.contentsOfDirectory(atPath: export.path).isEmpty)
        }
    }

    @Test func missingVideoCannotReachPeerOnRetry() async throws {
        try await withPeer { lab, dir, manifest, export in
            try finish(lab, manifest, "face_not_found")
            try await waitFor { lab.phase == .retained(AVistaFault(.remote, at: .transcribe, code: "face_not_found")) }
            try fm.removeItem(at: dir.appendingPathComponent("video.mp4"))
            lab.retryRecognition()
            try await waitFor { lab.phase == .retained(.badFile) }
            #expect(try String(contentsOf: manifest.appendingPathExtension("calls"), encoding: .utf8) == "HT")
            #expect(try fm.contentsOfDirectory(atPath: export.path).count == 2)
            lab.discardTake()
            try await waitFor { lab.phase == .off }
            #expect(!fm.fileExists(atPath: dir.path))
        }
    }

    @Test func leaveWhileWaitingCancelsWithoutExport() async throws {
        try await withPeer { lab, dir, manifest, export in
            try finish(lab, manifest, "wait")
            try await waitFor { fm.fileExists(atPath: manifest.path + ".waiting") }
            lab.stopIfActive()
            try await waitFor { lab.phase == .off }
            #expect(!fm.fileExists(atPath: dir.path))
            #expect(lab.result == nil && lab.clip == nil)
            #expect(try fm.contentsOfDirectory(atPath: export.path).isEmpty)
        }
    }
}
#endif
