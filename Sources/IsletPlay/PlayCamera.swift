import AVFoundation
import CoreMedia

/// The camera for “play with it” (DESIGN.md §28). It runs only between `start` and `stop`; every picture is searched for
/// points on this device and dropped at once. Nothing is recorded, stored or sent.
///
/// For little delay: the camera's fastest rate up to 60 pictures a second, small pictures, and a picture that arrives
/// while the last one is still being searched is thrown away instead of queued
public final class PlayCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public struct Choice: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        /// An iPhone lent as a camera (Continuity Camera)
        public let phone: Bool
    }

    public enum Failure: Error, Equatable, Sendable { case none, denied, busy, models }

    /// Milliseconds, averaged: recognition alone, and from the exposure until the points are ready
    public struct Timing: Equatable, Sendable {
        public var search: Double = 0
        public var total: Double = 0
        public var rate: Double = 0
        public init() {}
    }

    private let work = DispatchQueue(label: "islet.play.camera", qos: .userInteractive)
    private let session = AVCaptureSession()
    /// The models are only in memory while someone plays. Used on `work` alone
    private var reader: BodyReader?
    private var mirror = MirrorReader()
    private var report: (@Sendable (MirrorState, Timing) -> Void)?
    private var timing = Timing()
    private var lastFrame = 0.0
    private var film: Task<Void, Never>?

    /// Cameras to choose from, the computer's own first. Looking at the list switches nothing on, not even an iPhone
    public static func choices() -> [Choice] {
        #if os(macOS)
        let kinds: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera]
        #else
        let kinds: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera]
        #endif
        return AVCaptureDevice.DiscoverySession(deviceTypes: kinds, mediaType: .video, position: .unspecified).devices.map { d in
            #if os(macOS)
            let phone = d.deviceType == .continuityCamera
            #else
            let phone = false
            #endif
            return Choice(id: d.uniqueID, name: d.localizedName, phone: phone)
        }
    }

    /// Asks for permission if it was never asked. True = allowed
    public static func allowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    /// `id` nil = the computer's own camera (never an iPhone by itself). `report` is called on the camera's queue
    public func start(_ id: String?, report: @escaping @Sendable (MirrorState, Timing) -> Void) async throws {
        guard await Self.allowed() else { throw Failure.denied }
        let list = Self.choices()
        guard let pick = list.first(where: { $0.id == id }) ?? list.first(where: { !$0.phone }),
              let device = AVCaptureDevice(uniqueID: pick.id) else { throw Failure.none }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            work.async {
                do {
                    // Before the camera goes on: without the models it would see nobody
                    guard self.wake() else { throw Failure.models }
                    try self.open(device)
                    self.report = report
                    self.mirror = MirrorReader()
                    self.session.startRunning()
                    done.resume()
                } catch {
                    self.reader = nil
                    done.resume(throwing: error as? Failure ?? .busy)
                }
            }
        }
    }

    private func wake() -> Bool {
        if reader == nil { reader = BodyReader() }
        return reader!.ready
    }

    public func stop() {
        film?.cancel()
        film = nil
        work.async {
            self.report = nil
            self.reader = nil
            if self.session.isRunning { self.session.stopRunning() }
            // Without inputs the camera and its light are certainly released
            self.session.beginConfiguration()
            self.session.inputs.forEach(self.session.removeInput)
            self.session.outputs.forEach(self.session.removeOutput)
            self.session.commitConfiguration()
        }
    }

    private func open(_ device: AVCaptureDevice) throws {
        #if os(macOS)
        // Center Stage would keep the person in the middle: walking to the side could not be seen
        if device.activeFormat.isCenterStageSupported {
            AVCaptureDevice.centerStageControlMode = .cooperative
            AVCaptureDevice.isCenterStageEnabled = false
        }
        #endif
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        guard session.canAddInput(input) else { throw Failure.busy }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: work)
        guard session.canAddOutput(output) else { throw Failure.busy }
        session.addOutput(output)

        // The smallest format that is at least 960 wide, with the highest rate up to 60
        func size(_ f: AVCaptureDevice.Format) -> CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(f.formatDescription) }
        func rate(_ f: AVCaptureDevice.Format) -> Double { min(60, f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0) }
        let fit = device.formats.filter { size($0).width >= 960 && size($0).width <= 1920 }
        if let best = fit.max(by: { (rate($0), -Int(size($0).width)) < (rate($1), -Int(size($1).width)) }) {
            try device.lockForConfiguration()
            device.activeFormat = best
            if let r = best.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
                device.activeVideoMinFrameDuration = r.maxFrameRate > 60 ? CMTime(value: 1, timescale: 60) : r.minFrameDuration
            }
            device.unlockForConfiguration()
        }
        let d = size(device.activeFormat)
        var settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        #if os(macOS)
        // Smaller pictures are searched as well and cost less to move around
        if d.width > 960 {
            settings[kCVPixelBufferWidthKey as String] = 960
            settings[kCVPixelBufferHeightKey as String] = Int(960 * Double(d.height) / Double(d.width) / 2) * 2
        }
        #endif
        output.videoSettings = settings
    }

    public func captureOutput(_: AVCaptureOutput, didOutput sample: CMSampleBuffer, from _: AVCaptureConnection) {
        guard let image = CMSampleBufferGetImageBuffer(sample) else { return }
        // Picture times run on the same clock as CACurrentMediaTime
        var time = CMSampleBufferGetPresentationTimeStamp(sample)
        if let clock = session.synchronizationClock { time = clock.convertTime(time, to: CMClockGetHostTimeClock()) }
        handle(image, time: time.seconds)
    }

    private func handle(_ image: CVPixelBuffer, time: Double) {
        guard let reader else { return }
        let begin = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let state = mirror.read(reader.read(image, time: time))
        let end = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        func mix(_ a: inout Double, _ b: Double) { a = a == 0 ? b : a + (b - a) * 0.1 }
        mix(&timing.search, (end - begin) * 1000)
        mix(&timing.total, (end - time) * 1000)
        if lastFrame > 0, time > lastFrame { mix(&timing.rate, 1 / (time - lastFrame)) }
        lastFrame = time
        report?(state, timing)
    }

    /// Tests: a film instead of the camera, at its own speed, through the same path. The camera stays off
    public func play(film url: URL, loop: Bool = false, failed: @escaping @Sendable () -> Void = {},
                     report: @escaping @Sendable (MirrorState, Timing) -> Void) {
        work.async { self.report = report; self.mirror = MirrorReader() }
        film = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self, self.work.sync(execute: { self.wake() }) else { return failed() }
            // Kept here: a track only points at its asset weakly
            let asset = AVURLAsset(url: url)
            repeat {
                guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                      let size = try? await track.load(.naturalSize),
                      let film = try? AVAssetReader(asset: asset) else { return failed() }
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                    kCVPixelBufferWidthKey as String: 960, kCVPixelBufferHeightKey as String: Int(480 * size.height / size.width) * 2,
                ])
                film.add(out)
                film.startReading()
                let begin = CMClockGetTime(CMClockGetHostTimeClock()).seconds
                while !Task.isCancelled, let sample = out.copyNextSampleBuffer(), let image = CMSampleBufferGetImageBuffer(sample) {
                    let due = begin + CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    let wait = due - CMClockGetTime(CMClockGetHostTimeClock()).seconds
                    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) } else if wait < -0.05 { continue }
                    self.work.sync { self.handle(image, time: due) }
                }
            } while loop && !Task.isCancelled
        }
    }
}
