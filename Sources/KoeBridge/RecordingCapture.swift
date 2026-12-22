#if os(macOS)
import AVFoundation

final class RecordingCapture: NSObject, RecordingSource, AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "RecordingMode.capture")
    private var session: AVCaptureSession?
    private var anchor: RecordTime?
    private var frames = [RecordFrame]()
    private var pcm = Data()
    private var audioNS: Int64?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var failed = false

    private var generation = UUID()
    func open() async throws -> RecordDevices {
        let token = queue.sync { generation }
        for type in [AVMediaType.video, .audio] {
            try Task.checkCancellation()
            guard await AVCaptureDevice.requestAccess(for: type) else { throw RecordFailure.capture }
        }
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard token == generation else { continuation.resume(throwing: CancellationError()); return }
                do { continuation.resume(returning: try configure()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func configure() throws -> RecordDevices {
        guard let camera = AVCaptureDevice.default(for: .video), let mic = AVCaptureDevice.default(for: .audio)
        else { throw RecordFailure.capture }
        let s = AVCaptureSession()
        let video = AVCaptureVideoDataOutput()
        let audio = AVCaptureAudioDataOutput()
        for device in [camera, mic] {
            let i = try AVCaptureDeviceInput(device: device)
            guard s.canAddInput(i) else { throw RecordFailure.capture }
            s.addInput(i)
        }
        if s.canSetSessionPreset(.hd1280x720) { s.sessionPreset = .hd1280x720 }
        audio.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false]
        video.setSampleBufferDelegate(self, queue: queue)
        audio.setSampleBufferDelegate(self, queue: queue)
        for output in [video as AVCaptureOutput, audio] {
            guard s.canAddOutput(output) else { throw RecordFailure.capture }
            s.addOutput(output)
        }
        s.startRunning()
        guard s.isRunning else { throw RecordFailure.capture }
        session = s
        return .init(camera: camera.localizedName, cameraID: camera.uniqueID, microphone: mic.localizedName)
    }

    func begin(_ anchor: RecordTime, movie: URL) throws {
        try queue.sync {
            guard session?.isRunning == true else { throw RecordFailure.capture }
            let w = try AVAssetWriter(outputURL: movie, fileType: .mp4)
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspect])
            i.expectsMediaDataInRealTime = true
            guard w.canAdd(i) else { throw RecordFailure.capture }
            w.add(i)
            guard w.startWriting() else { throw RecordFailure.storage }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: movie.path)
            writer = w
            input = i
            self.anchor = anchor
            failed = false
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        receive(sampleBuffer, video: output is AVCaptureVideoDataOutput, drop: false)
    }
    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        receive(sampleBuffer, video: true, drop: true)
    }

    private func receive(_ buffer: CMSampleBuffer, video: Bool, drop: Bool) {
        guard let anchor, !failed else { return }
        guard let clock = session?.synchronizationClock else { failed = true; return }
        let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
        let host = clock.convertTime(pts, to: CMClockGetHostTimeClock())
        guard host.isNumeric else { failed = true; return }
        let ns = host.convertScale(1_000_000_000, method: .default).value
        guard ns >= anchor.mono_ns else { return }
        if video {
            guard let input, let writer else { failed = true; return }
            let dropped = drop || !input.isReadyForMoreMediaData
            if !dropped {
                if !frames.contains(where: { !$0.dropped }) { writer.startSession(atSourceTime: pts) }
                guard input.append(buffer) else { failed = true; return }
            }
            do { frames.append(try anchor.frame(frames.count, pts: ns, dropped: dropped)) }
            catch { failed = true }
        } else {
            guard let desc = CMSampleBufferGetFormatDescription(buffer),
                  let format = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
                  format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate == 16000,
                  format.mChannelsPerFrame == 1, format.mBitsPerChannel == 16,
                  let block = CMSampleBufferGetDataBuffer(buffer) else { failed = true; return }
            let count = CMBlockBufferGetDataLength(block)
            guard count > 0, count == CMSampleBufferGetNumSamples(buffer)*2 else { failed = true; return }
            var data = Data(count: count)
            let status = data.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: p.baseAddress!)
            }
            guard status == noErr else { failed = true; return }
            if audioNS == nil { audioNS = ns }
            pcm.append(data)
        }
    }

    func finish() async throws -> RecordMedia {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                anchor = nil
                guard !failed, let writer, let audioNS, !pcm.isEmpty, frames.contains(where: { !$0.dropped })
                else { continuation.resume(throwing: RecordFailure.capture); return }
                input?.markAsFinished()
                let samples = pcm, rows = frames
                clear()
                writer.finishWriting {
                    do {
                        guard writer.status == .completed else { throw RecordFailure.storage }
                        let video = try Data(contentsOf: writer.outputURL, options: .mappedIfSafe)
                        continuation.resume(returning: RecordMedia(frames: rows, video: video, pcm: samples, audioNS: audioNS))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }
    }
    private func clear() {
        anchor = nil
        writer = nil
        input = nil
        audioNS = nil
        pcm = Data()
        frames = []
    }
    func close() {
        queue.sync {
            anchor = nil
            generation = UUID()
            session?.stopRunning()
            session = nil
            writer?.cancelWriting()
            clear()
        }
    }
}
#endif
