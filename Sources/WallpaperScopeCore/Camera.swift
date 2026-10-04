import AVFoundation
import CoreVideo
import Metal

/// Live camera frames as Metal textures, with no CPU copy. Stands in for
/// ofVideoGrabber, which the OF app opened at 640 x 480.
public final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case idle
        case running(String)
        case denied
        case noDevice
        case failed(String)
    }

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "wallpaper-scope.camera.session")
    private let frameQueue = DispatchQueue(label: "wallpaper-scope.camera.frames")
    private var textureCache: CVMetalTextureCache?

    private let lock = NSLock()
    // The CVMetalTexture owns the MTLTexture's backing, and the GPU may still be
    // reading a frame after a newer one arrives, so the last few are kept alive.
    private var recent: [CVMetalTexture] = []
    private var currentState = State.idle
    private var deliveredFrame = false

    public init(device: MTLDevice) {
        super.init()
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)

        // A session can be "running" and still deliver nothing: say why in the log.
        let center = NotificationCenter.default
        center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            print("camera: runtime error: \(error?.localizedDescription ?? "unknown")")
        }
        center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { _ in
            print("camera: interrupted (in use elsewhere, or not available right now)")
        }
        center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { _ in
            print("camera: interruption ended")
        }
    }

    /// Whether macOS has been asked for, and has granted, camera access.
    public static var authorization: String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return "authorized"
        case .notDetermined: return "not asked yet"
        case .denied: return "denied"
        case .restricted: return "restricted"
        @unknown default: return "unknown"
        }
    }

    public var state: State {
        lock.withLock { currentState }
    }

    /// The most recent frame, or nil before the first one arrives.
    public func latestTexture() -> MTLTexture? {
        lock.withLock { recent.last.flatMap(CVMetalTextureGetTexture) }
    }

    public struct Device: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
    }

    /// Cameras that can be chosen from, including external and Continuity ones.
    public static var devices: [Device] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// Asks for permission if needed, then starts capturing from the given camera,
    /// or the system default. Calling it again switches camera. `onStateChange` is
    /// called on an arbitrary queue.
    public func start(deviceID: String? = nil, onStateChange: @escaping @Sendable (State) -> Void) {
        let begin: @Sendable (Bool) -> Void = { [self] granted in
            guard granted else { return set(.denied, onStateChange) }
            sessionQueue.async { [self] in set(configureAndRun(deviceID), onStateChange) }
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: begin(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video, completionHandler: begin)
        default: begin(false)
        }
    }

    public func stop() {
        sessionQueue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func set(_ state: State, _ onStateChange: (State) -> Void) {
        lock.withLock { currentState = state }
        onStateChange(state)
    }

    private func configureAndRun(_ deviceID: String?) -> State {
        let chosen = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .video)
        guard let device = chosen else { return .noDevice }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: frameQueue)

            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                return .failed("cannot attach \(device.localizedName)")
            }
            session.addInput(input)
            session.addOutput(output)
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            return .running(device.localizedName)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard let cache = textureCache, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, buffer, nil, .bgra8Unorm,
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &texture)
        guard let texture else { return }
        let isFirst = lock.withLock {
            recent.append(texture)
            if recent.count > 4 { recent.removeFirst() }
            defer { deliveredFrame = true }
            return !deliveredFrame
        }
        if isFirst {
            print("camera: first frame, \(CVPixelBufferGetWidth(buffer)) x \(CVPixelBufferGetHeight(buffer))")
        }
    }
}
