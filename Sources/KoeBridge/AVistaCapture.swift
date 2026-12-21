#if os(macOS)
import AVFoundation
import Foundation
import CoreMedia

struct AVistaCamera: Identifiable, Equatable {
    let id: String
    let name: String
    let isContinuity: Bool

    static func devices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices.filter(\.isConnected)
    }

    static func discover() -> [Self] {
        devices().map {
            // Without the device-type opt-in, a Continuity Camera can report as built-in.
            Self(id: $0.uniqueID, name: $0.localizedName,
                 isContinuity: $0.isContinuityCamera || $0.deviceType == .continuityCamera)
        }
    }
}

enum AVistaFrameRateMode: String {
    case fixed = "fixed"
    case unsupported = "measured_unsupported"
    case automatic = "measured_auto"

    static func decide(automatic: Bool, ranges: [(min: Double, max: Double)]) -> Self {
        let target = Double(AVistaSpec.fps)
        guard ranges.contains(where: { $0.min <= target && target <= $0.max }) else { return .unsupported }
        return automatic ? .automatic : .fixed
    }

    private static func mode(for camera: AVCaptureDevice) -> Self {
        decide(automatic: camera.isAutoVideoFrameRateEnabled,
               ranges: camera.activeFormat.videoSupportedFrameRateRanges.map { ($0.minFrameRate, $0.maxFrameRate) })
    }

    static func configure(_ camera: AVCaptureDevice) throws -> Self {
        let initial = mode(for: camera)
        guard initial == .fixed else { return initial }
        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        let locked = mode(for: camera)
        guard locked == .fixed else { return locked }
        let step = CMTime(value: 1, timescale: Int32(AVistaSpec.fps))
        camera.activeVideoMinFrameDuration = step
        camera.activeVideoMaxFrameDuration = step
        return .fixed
    }

    var compression: [String: Any] {
        var settings = [AVVideoAverageBitRateKey: 3_000_000]
        // On an unsupported/automatic format the rate is unknown until we have actual PTS.
        if self == .fixed { settings[AVVideoExpectedSourceFrameRateKey] = AVistaSpec.fps }
        return settings
    }

    var diagnostic: String {
        "avista target_fps=\(AVistaSpec.fps) frame_duration_fixed=\(self == .fixed) rate_mode=\(rawValue)"
    }
}

extension AVistaCadence {
    /// Preserve the median gap test and the sidecar's 12 ms ceiling. Also reject drift
    /// past half a measured frame, even when that happens to be less than 12 ms.
    func captureClip(pcmBytes: Int, audioOffset: Int, videoOffset: Int) throws -> AVistaClip {
        let rate = try checkedFrameRate()
        let halfFrame = 0.5 / rate
        guard let first = timestamps.first, timestamps.enumerated().allSatisfy({ index, time in
            abs((time - first) - Double(index) / rate) <= halfFrame + 1e-9
        }) else { throw AVistaFault.cadence }
        let durationMS = Double(pcmBytes) * 500 / Double(AVistaSpec.hz)
        let clip = AVistaClip(duration: Int(durationMS.rounded()), audioOffset: audioOffset,
                             videoOffset: videoOffset, fps: rate)
        try clip.validate()
        guard abs(Double(clip.duration) - 1000 * Double(timestamps.count) / rate) <= 120 + 1e-9
        else { throw AVistaFault.sync }
        try validateAudioOverlap(milliseconds: durationMS, offsetMS: videoOffset - audioOffset, rate: rate)
        return clip
    }
}

/// No derived data outside a single take. Session, delegates and teardown share one serial queue.
final class AVistaCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "AVista.Capture", qos: .userInitiated)
    private let video = AVCaptureVideoDataOutput(), audio = AVCaptureAudioDataOutput()
    private let files: AVistaFiles
    private let fault: (AVistaFault) -> Void
    private let autoEnd: () -> Void
    private let cameraID: String
    private var camera: AVCaptureDevice?
    // Written once on the capture queue, before record() resumes its caller.
    private(set) var frameRateMode: AVistaFrameRateMode?
    private var observers = [NSObjectProtocol]()
    private var recording = false, closed = false, finishing = false
    private var captureError: AVistaFault?
    private var timer: DispatchWorkItem?
    private var pcm = Data()
    private var start: Double = 0
    private var firstAudio: Double?, firstVideo: Double?
    private var cadence = AVistaCadence()
    private var writer: AVAssetWriter?, track: AVAssetWriterInput?

    init(files: AVistaFiles, cameraID: String, fault: @escaping (AVistaFault) -> Void, autoEnd: @escaping () -> Void) {
        self.files = files
        self.cameraID = cameraID
        self.fault = fault
        self.autoEnd = autoEnd
    }
    private func observe(_ name: Notification.Name, _ object: AnyObject) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) {
            [weak self] _ in self?.queue.async { [weak self] in self?.fail(.detached) }
        })
    }
    private func attach(_ device: AVCaptureDevice) throws {
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw AVistaFault.capture }
        session.addInput(input)
        observe(AVCaptureDevice.wasDisconnectedNotification, device)
    }
    func preview() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    guard !closed else { throw AVistaFault.cancelled }
                    // Never open a different camera if the selected one disappeared during authorization.
                    guard let selected = AVistaCamera.devices().first(where: { $0.uniqueID == self.cameraID })
                    else { throw AVistaFault.noCamera }
                    try attach(selected)
                    camera = selected
                    if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
                    else if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
                    else { throw AVistaFault.noCamera }
                    guard session.canAddOutput(video) else { throw AVistaFault.capture }
                    video.alwaysDiscardsLateVideoFrames = true
                    video.setSampleBufferDelegate(self, queue: queue)
                    session.addOutput(video)
                    observe(AVCaptureSession.runtimeErrorNotification, session)
                    observe(AVCaptureSession.wasInterruptedNotification, session)
                    session.startRunning()
                    guard session.isRunning else { throw AVistaFault.detached }
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }
    private func attachAudio() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard let mic = AVCaptureDevice.default(for: .audio), mic.isConnected else { throw AVistaFault.noMic }
        try attach(mic)
        guard session.canAddOutput(audio) else { throw AVistaFault.noMic }
        audio.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AVistaSpec.hz,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        audio.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(audio)
    }
    private func prepareRecordingInputs() throws {
        guard session.isRunning else { throw AVistaFault.detached }
        try files.reserveSpace()
        try attachAudio()
        guard let camera, camera.isConnected else { throw AVistaFault.detached }
        frameRateMode = try AVistaFrameRateMode.configure(camera)
    }
    func record() async throws {
        try await record(prepareInputs: prepareRecordingInputs)
    }
    func record(prepareInputs: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    guard !closed, !recording else { throw AVistaFault.detached }
                    try prepareInputs()
                    start = CMClockGetTime(CMClockGetHostTimeClock()).seconds
                    recording = true
                    let stop = DispatchWorkItem { [weak self] in self?.limitReached() }
                    timer = stop
                    queue.asyncAfter(deadline: .now() + .milliseconds(AVistaSpec.maxMS), execute: stop)
                    c.resume()
                } catch { c.resume(throwing: error) }
            }
        }
    }
    private func limitReached() {
        guard recording else { return }
        recording = false
        endInputs()
        autoEnd()
    }
    private func fail(_ error: AVistaFault) {
        guard !closed, captureError == nil else { return }
        captureError = error
        endInputs()
        fault(error)
    }
    private func endInputs() {
        recording = false
        timer?.cancel()
        timer = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        if session.isRunning { session.stopRunning() }
        video.setSampleBufferDelegate(nil, queue: nil)
        audio.setSampleBufferDelegate(nil, queue: nil)
    }
    static func validateFrameTimestamp(presentation: Double, host: Double) throws {
        guard presentation.isFinite, host.isFinite else { throw AVistaFault.cadence }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard recording else { return }
        do {
            guard let sourceClock = session.synchronizationClock else { throw AVistaFault.sync }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.seconds.isFinite else { throw AVistaFault.cadence }
            let host = sourceClock.convertTime(pts, to: CMClockGetHostTimeClock()).seconds
            try Self.validateFrameTimestamp(presentation: pts.seconds, host: host)
            guard start.isFinite else { throw AVistaFault.sync }
            if host < start { return } // pre-roll
            if host - start >= Double(AVistaSpec.maxMS) / 1000 { limitReached(); return }
            if output === video { try appendVideo(sampleBuffer, pts: pts, host: host) }
            if output === audio { try appendAudio(sampleBuffer, host: host) }
        } catch let error as AVistaFault { fail(error) }
        catch { fail(.capture) }
    }
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output === video, recording { fail(.cadence) }
    }
    private func appendVideo(_ buffer: CMSampleBuffer, pts: CMTime, host: Double) throws {
        try cadence.append(pts.seconds)
        if writer == nil {
            guard let frameRateMode, let pixel = CMSampleBufferGetImageBuffer(buffer) else { throw AVistaFault.capture }
            let w = CVPixelBufferGetWidth(pixel), h = CVPixelBufferGetHeight(pixel)
            guard (1...AVistaSpec.captureWidth).contains(w), (1...AVistaSpec.captureHeight).contains(h) else {
                throw AVistaFault.capture
            }
            let movie = try AVAssetWriter(outputURL: files.video, fileType: .mp4)
            let stream = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: AVistaSpec.width, AVVideoHeightKey: AVistaSpec.height,
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
                AVVideoCompressionPropertiesKey: frameRateMode.compression
            ])
            stream.expectsMediaDataInRealTime = true
            writer = movie
            track = stream
            guard movie.canAdd(stream) else { throw AVistaFault.capture }
            movie.add(stream)
            guard movie.startWriting() else { throw AVistaFault.disk }
            movie.startSession(atSourceTime: pts)
            try AVistaFiles.protect(files.video) // before the first frame
        }
        guard let track, let writer, writer.status == .writing else { throw AVistaFault.disk }
        guard track.isReadyForMoreMediaData else { throw AVistaFault.cadence }
        guard track.append(buffer) else { throw AVistaFault.disk }
        if firstVideo == nil { firstVideo = host }
    }
    private func appendAudio(_ buffer: CMSampleBuffer, host: Double) throws {
        guard let desc = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mChannelsPerFrame == 1,
              asbd.mSampleRate == Double(AVistaSpec.hz), asbd.mBitsPerChannel == 16,
              asbd.mBytesPerFrame == 2, asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0,
              asbd.mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsBigEndian) == 0,
              let block = CMSampleBufferGetDataBuffer(buffer) else { throw AVistaFault.capture }
        let count = CMBlockBufferGetDataLength(block)
        guard count > 0, count == CMSampleBufferGetNumSamples(buffer) * 2 else { throw AVistaFault.capture }
        if firstAudio == nil { firstAudio = host }
        let max = AVistaSpec.hz * 2 * (AVistaSpec.maxMS / 1000)
        let size = min(count, max - pcm.count)
        var packet = Data(count: size)
        let status = packet.withUnsafeMutableBytes { (ptr: UnsafeMutableRawBufferPointer) -> OSStatus in
            guard let destination = ptr.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: destination)
        }
        guard status == noErr else { throw AVistaFault.capture }
        pcm.append(packet)
        if pcm.count >= max { limitReached() }
    }
    func finish() async throws -> AVistaClip {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<AVistaClip, Error>) in
            queue.async { [self] in
                endInputs()
                do {
                    if let captureError { throw captureError }
                    guard !closed, !finishing, let writer, let track, writer.status == .writing,
                          let a = firstAudio, let v = firstVideo else { throw AVistaFault.capture }
                    let clip = try cadence.captureClip(pcmBytes: pcm.count,
                                                       audioOffset: Int(((a - start) * 1000).rounded()),
                                                       videoOffset: Int(((v - start) * 1000).rounded()))
                    try files.writeWAV(pcm)
                    pcm = Data()
                    track.markAsFinished()
                    finishing = true
                    // This queue serializes completion and the watchdog. Resume exactly once.
                    queue.asyncAfter(deadline: .now() + .milliseconds(AVistaSpec.graceMS)) { [self] in
                        guard finishing else { return }
                        finishing = false
                        c.resume(throwing: AVistaFault.timeout)
                    }
                    writer.finishWriting { [self] in
                        queue.async { [self] in
                            guard finishing else { return }
                            finishing = false
                            do {
                                guard !closed else { throw AVistaFault.cancelled }
                                guard writer.status == .completed else { throw AVistaFault.disk }
                                try AVistaFiles.protect(files.video)
                                try files.validate()
                                c.resume(returning: clip)
                            } catch { c.resume(throwing: error) }
                        }
                    }
                } catch { c.resume(throwing: error) }
            }
        }
    }
    /// A timeout means UNKNOWN, never permission to dispose files or admit another take.
    /// The queued cancellation can still finish later; a retry rechecks actual terminal state.
    func cancel() async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let reply = AVistaCancelReply(c)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(AVistaSpec.graceMS)) {
                reply.send(false)
            }
            queue.async { [self] in
                closed = true
                endInputs()
                pcm = Data()
                if writer?.status == .writing { writer?.cancelWriting() }
                reply.send(!session.isRunning && writer?.status != .writing)
            }
        }
    }
}

final class AVistaCancelReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
    func send(_ confirmed: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: confirmed)
    }
}
#endif
