// The live camera that reads barcodes and QR codes, with a torch. It runs its own AVCaptureSession because
// VisionKit's DataScannerViewController has no torch control, and switching the torch on through
// AVCaptureDevice behind its back stops its camera (the preview freezes and nothing scans any more).
import AVFoundation
import SwiftUI

struct BarcodeCamera: UIViewRepresentable {
    /// Codes aren't reported while paused; the preview keeps running.
    var paused: Bool
    var torch = false
    /// Food packages by default; onboarding's setup link scanner reads QR codes.
    var types: [AVMetadataObject.ObjectType] = [.ean13, .ean8, .upce, .code128]
    /// A code came into view, with its bounds in the view.
    var onCode: (String, CGRect) -> Void
    /// Where the code in view is now; nil once there's none.
    var onBounds: (CGRect?) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> CameraPreview.PreviewView {
        let c = context.coordinator
        let view = CameraPreview.PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = c.camera.session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinched)))
        c.view = view
        c.camera.start(types: types, delegate: c)
        return view
    }

    func updateUIView(_ view: CameraPreview.PreviewView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.camera.setTorch(torch)
    }

    static func dismantleUIView(_ view: CameraPreview.PreviewView, coordinator: Coordinator) {
        coordinator.camera.stop()
    }

    /// Main thread only: the session delivers codes on the main queue.
    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        var parent: BarcodeCamera
        let camera = BarcodeSession()
        weak var view: CameraPreview.PreviewView?
        private var tracker = ScanTracker()
        private var gone: DispatchWorkItem?

        init(parent: BarcodeCamera) { self.parent = parent }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard let view else { return }
            let middle = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            let codes = objects
                .compactMap { view.previewLayer.transformedMetadataObject(for: $0) as? AVMetadataMachineReadableCodeObject }
                .compactMap { code in code.stringValue.flatMap { $0.isEmpty ? nil : (value: $0, rect: Self.box(code.bounds)) } }
                .sorted { Self.distance($0.rect, middle) < Self.distance($1.rect, middle) }
            guard let nearest = codes.first else { return }
            if let value = tracker.read(codes.map(\.value), at: ProcessInfo.processInfo.systemUptime, paused: parent.paused) {
                parent.onCode(value, nearest.rect)
            } else {
                parent.onBounds(nearest.rect)
            }
            // A code drops out of single frames all the time, so it's gone only after a moment without it.
            gone?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.parent.onBounds(nil) }
            gone = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }

        /// The camera can report a 1D barcode as little more than a line across it; keep room for the reticle.
        private static func box(_ r: CGRect) -> CGRect {
            r.insetBy(dx: min(0, (r.width - 64) / 2), dy: min(0, (r.height - 64) / 2))
        }

        private static func distance(_ r: CGRect, _ p: CGPoint) -> CGFloat { hypot(r.midX - p.x, r.midY - p.y) }

        @objc func pinched(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began: camera.beginZoom()
            case .changed: camera.zoom(by: g.scale)
            default: break
            }
        }
    }
}

/// The scanner's capture session. Everything after init happens on its own queue, so the camera and the
/// torch never block the main thread, and the torch is always set on the device the session is using.
final class BarcodeSession: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "plate.barcode-camera")
    private let output = AVCaptureMetadataOutput()
    private var device: AVCaptureDevice?
    private var wanted = false
    private var torch = false
    private var zoomBase: CGFloat = 1

    override init() {
        super.init()
        let center = NotificationCenter.default
        // iOS turns the torch off whenever the session stops (the app goes to the background, a call comes in)
        // and restarts only the session, so the torch is set again each time it starts.
        center.addObserver(self, selector: #selector(started), name: AVCaptureSession.didStartRunningNotification, object: session)
        center.addObserver(self, selector: #selector(started), name: AVCaptureSession.interruptionEndedNotification, object: session)
        center.addObserver(self, selector: #selector(failed), name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    func start(types: [AVMetadataObject.ObjectType], delegate: AVCaptureMetadataOutputObjectsDelegate) {
        queue.async { [self, weak delegate] in
            wanted = true
            if device == nil { configure(types: types, delegate: delegate) }
            if device != nil && !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in
            wanted = false
            torch = false
            applyTorch()
            if session.isRunning { session.stopRunning() }
        }
    }

    func setTorch(_ on: Bool) {
        queue.async { [self] in
            guard wanted, torch != on else { return }
            torch = on
            applyTorch()
        }
    }

    func beginZoom() {
        queue.async { [self] in zoomBase = device?.videoZoomFactor ?? 1 }
    }

    func zoom(by scale: CGFloat) {
        queue.async { [self] in
            withDevice { $0.videoZoomFactor = min(max(zoomBase * scale, $0.minAvailableVideoZoomFactor), min($0.maxAvailableVideoZoomFactor, 6)) }
        }
    }

    // MARK: On the queue

    private func configure(types: [AVMetadataObject.ObjectType], delegate: AVCaptureMetadataOutputObjectsDelegate?) {
        // One physical camera, not a virtual one that changes lenses: the torch stays with it.
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera) else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        guard session.canAddInput(input), session.canAddOutput(output) else { return }
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(delegate, queue: .main)
        // Only known once the output is attached; asking for a type that isn't there raises an exception.
        output.metadataObjectTypes = types.filter(output.availableMetadataObjectTypes.contains)
        device = camera
        withDevice {
            if $0.isFocusModeSupported(.continuousAutoFocus) { $0.focusMode = .continuousAutoFocus }
            if $0.isAutoFocusRangeRestrictionSupported { $0.autoFocusRangeRestriction = .near }
            let zoom = ScanZoom.start(fieldOfView: Double($0.activeFormat.videoFieldOfView), nearestFocus: Double($0.minimumFocusDistance))
            $0.videoZoomFactor = min(CGFloat(zoom), $0.maxAvailableVideoZoomFactor)
        }
    }

    private func applyTorch() {
        withDevice {
            guard $0.hasTorch else { return }
            if torch {
                // Even if the mode still says on: an interruption can put the light out without changing it.
                // Throws (rather than raising an exception) when the phone is too hot for the torch.
                try? $0.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
            } else {
                $0.torchMode = .off
            }
        }
    }

    private func withDevice(_ change: (AVCaptureDevice) -> Void) {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        change(device)
        device.unlockForConfiguration()
    }

    // MARK: Session notifications

    @objc private func started() {
        queue.async { [self] in if wanted { applyTorch() } }
    }

    /// The system's media service restarted, which stops every session. Other errors aren't ours to retry.
    @objc private func failed(_ note: Notification) {
        guard (note.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset else { return }
        queue.async { [self] in if wanted && !session.isRunning { session.startRunning() } }
    }
}
