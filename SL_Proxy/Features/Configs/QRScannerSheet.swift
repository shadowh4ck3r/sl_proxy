import AVFoundation
import CoreImage
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

/// Camera sheet that imports the first proxy QR code it sees. A QR code can also be read from a
/// saved photo, a file or an image on the clipboard, which is the easy way on a Mac where
/// screenshots are files.
@MainActor
struct QRScannerSheet: View {
    @EnvironmentObject private var nodes: NodeStore
    @Environment(\.dismiss) private var dismiss
    @State private var handled = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            ZStack {
                QRScannerView { code in finish(with: code) }
                    .ignoresSafeArea()

                VStack(spacing: 10) {
                    Spacer()
                    if let notice {
                        Text(notice)
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .transition(.opacity)
                    }
                    Text("Point the camera at a proxy QR code")
                        .font(.footnote)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                    imageMenu
                }
                .padding(.bottom, 24)
                .animation(.default, value: notice)
            }
            .navigationTitle("Scan QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPicker(isPresented: $showPhotoPicker) { image in scan(image) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image]) { result in
            importFile(result)
        }
    }

    private var imageMenu: some View {
        Menu {
            Button { showPhotoPicker = true } label: {
                Label("Photo Library...", systemImage: "photo")
            }
            Button { showFileImporter = true } label: {
                Label("Choose File...", systemImage: "folder")
            }
            Button { pasteImage() } label: {
                Label("Paste Image from Clipboard", systemImage: "doc.on.clipboard")
            }
        } label: {
            Label("Scan from Image", systemImage: "photo.on.rectangle")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
        }
    }

    // MARK: Import

    private func finish(with code: String) {
        guard !handled else { return }
        handled = true
        nodes.toast = nodes.importText(code).summary
        dismiss()
    }

    /// Reads every QR code in `image` and imports them.
    private func scan(_ image: UIImage) {
        Task {
            let codes = await QRImageDecoder.decode(image)
            guard !codes.isEmpty else {
                showNotice("No QR code found in that image.")
                return
            }
            finish(with: codes.joined(separator: "\n"))
        }
    }

    private func pasteImage() {
        guard let image = UIPasteboard.general.image else {
            showNotice("There is no image on the clipboard.")
            return
        }
        scan(image)
    }

    private func importFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            showNotice("That file could not be opened as an image.")
            return
        }
        scan(image)
    }

    private func showNotice(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if notice == text { notice = nil }
        }
    }
}

/// Finds QR codes in a picture (Vision first, Core Image as a second try).
enum QRImageDecoder {
    static func decode(_ image: UIImage) async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: decodeNow(image))
            }
        }
    }

    private static func decodeNow(_ image: UIImage) -> [String] {
        guard let cgImage = upright(image) else { return [] }
        var found: [String] = []
        func add(_ text: String?) {
            if let text, !text.isEmpty, !found.contains(text) { found.append(text) }
        }

        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        for case let observation as VNBarcodeObservation in request.results ?? [] {
            add(observation.payloadStringValue)
        }

        if found.isEmpty {
            let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            for case let feature as CIQRCodeFeature in detector?.features(in: CIImage(cgImage: cgImage)) ?? [] {
                add(feature.messageString)
            }
        }
        return found
    }

    /// The picture with its orientation applied, at its full pixel size.
    private static func upright(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cgImage = image.cgImage { return cgImage }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in image.draw(at: .zero) }.cgImage
    }
}

/// Photo Library picker. It runs out of process, so it needs no photo permission.
private struct PhotoPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onImage: (UIImage) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let parent: PhotoPicker
        init(_ parent: PhotoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            let provider = results.first?.itemProvider
            DispatchQueue.main.async { self.parent.isPresented = false }
            guard let provider, provider.canLoadObject(ofClass: UIImage.self) else { return }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                guard let image = object as? UIImage else { return }
                DispatchQueue.main.async { self.parent.onImage(image) }
            }
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerViewController {
        let controller = ScannerViewController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ controller: ScannerViewController, context: Context) {
        controller.onCode = onCode
    }
}

/// A view whose own layer is the camera preview. The layer always has the size of the view, so a
/// sheet that is still being laid out (a zero-sized view on Mac Catalyst) can never leave it black.
final class QRPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.slproxy.app.qr-scanner")
    private let statusLabel = UILabel()
    private var delivered = false      // main queue only
    private var configured = false     // session queue only
    private var errorObserver: NSObjectProtocol?

    private var preview: QRPreviewView { view as! QRPreviewView }

    private static let deniedText: String = {
        #if targetEnvironment(macCatalyst)
        return "Camera access is required to scan QR codes. Allow it in System Settings > Privacy & Security > Camera, or use Scan from Image."
        #else
        return "Camera access is required to scan QR codes. Enable it in Settings."
        #endif
    }()

    override func loadView() {
        view = QRPreviewView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preview.previewLayer.session = session
        preview.previewLayer.videoGravity = .resizeAspectFill

        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        statusLabel.layer.cornerRadius = 8
        statusLabel.clipsToBounds = true
        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])

        errorObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError, object: session, queue: .main
        ) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.show(error?.localizedDescription ?? "The camera stopped unexpectedly.")
        }

        requestCamera()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.previewLayer.frame = view.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized { begin() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    deinit {
        if let errorObserver { NotificationCenter.default.removeObserver(errorObserver) }
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    // MARK: Permission and session

    private func requestCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            begin()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.begin() } else { self?.show(Self.deniedText) }
                }
            }
        default:
            show(Self.deniedText)
        }
    }

    /// Configures the session once and starts it, always on the session queue, never the main thread.
    private func begin() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.configured { self.configureSession() }
            guard self.configured else { return }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    private func configureSession() {
        session.beginConfiguration()
        var chosen: AVCaptureDevice?
        for device in Self.candidateDevices() {
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { continue }
            session.addInput(input)
            chosen = device
            break
        }
        guard let device = chosen else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.show("No camera available on this device. Use Scan from Image instead.") }
            return
        }

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            session.inputs.forEach { session.removeInput($0) }
            session.commitConfiguration()
            DispatchQueue.main.async { self.show("Could not read from the camera.") }
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        let canScan = output.availableMetadataObjectTypes.contains(.qr)
        if canScan { output.metadataObjectTypes = [.qr] }
        session.commitConfiguration()
        configured = true

        let name = device.localizedName
        DispatchQueue.main.async {
            if canScan {
                self.cameraReady(named: name)
            } else {
                self.show("This camera cannot scan QR codes. Use Scan from Image instead.")
            }
        }
    }

    private func cameraReady(named name: String) {
        #if targetEnvironment(macCatalyst)
        // A webcam preview is mirrored by default; show the picture the way a held-up code reads.
        if let connection = preview.previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        #endif
        show("Using camera: \(name)", autoHide: true)
    }

    private func show(_ text: String, autoHide: Bool = false) {
        statusLabel.text = "  \(text)  "
        statusLabel.isHidden = false
        guard autoHide else { return }
        let shown = statusLabel.text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.statusLabel.text == shown { self?.statusLabel.isHidden = true }
        }
    }

    // MARK: Camera choice

    /// Cameras to try, best first.
    private static func candidateDevices() -> [AVCaptureDevice] {
        #if targetEnvironment(macCatalyst)
        // A Mac webcam does not report a front position, so a position filter finds nothing and the
        // default lookup can return a virtual or Continuity camera, which renders black. List every
        // camera instead, put the built-in one first and virtual ones last.
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera]
        if #available(iOS 17.0, macCatalyst 17.0, *) {
            types.append(contentsOf: [.external, .continuityCamera])
        }
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
        var ranked = found.sorted { score($0) > score($1) }
        if let fallback = AVCaptureDevice.default(for: .video),
           !ranked.contains(where: { $0.uniqueID == fallback.uniqueID }) {
            ranked.append(fallback)
        }
        return ranked
        #else
        var list: [AVCaptureDevice] = []
        if let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) {
            list.append(front)
        }
        if let any = AVCaptureDevice.default(for: .video), !list.contains(where: { $0.uniqueID == any.uniqueID }) {
            list.append(any)
        }
        return list
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// 3 built-in webcam, 2 other built-in type, 1 external, 0 virtual or phone camera.
    private static func score(_ device: AVCaptureDevice) -> Int {
        let name = device.localizedName.lowercased()
        let builtIn = ["facetime", "built-in", "builtin", "macbook", "imac", "studio display", "isight"]
        if builtIn.contains(where: { name.contains($0) }) { return 3 }
        if isVirtual(device) { return 0 }
        if device.deviceType == .builtInWideAngleCamera { return 2 }
        return 1
    }

    private static func isVirtual(_ device: AVCaptureDevice) -> Bool {
        if #available(iOS 17.0, macCatalyst 17.0, *), device.deviceType == .continuityCamera { return true }
        let text = (device.localizedName + " " + device.modelID).lowercased()
        let hints = ["virtual", "obs", "eos webcam", "eoswebcam", "canon", "snap camera", "camtwist", "manycam",
                     "ndi", "mmhmm", "epoccam", "droidcam", "continuity", "iphone", "ipad", "desk view", "screen"]
        return hints.contains { text.contains($0) }
    }
    #endif

    // MARK: Results

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !delivered,
              let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = object.stringValue, !value.isEmpty else { return }
        delivered = true
        onCode?(value)
    }
}
