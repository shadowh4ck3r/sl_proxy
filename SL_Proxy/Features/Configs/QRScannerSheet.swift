import AVFoundation
import CoreImage
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

/// Camera sheet that imports the first proxy QR code it sees. A QR code can also be read from a
/// screenshot or photo in the Photo Library, a file, or an image on the clipboard.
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

final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.slproxy.app.qr-scanner")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var delivered = false
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])

        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            if granted {
                self.sessionQueue.async { self.configureSession() }
            } else {
                DispatchQueue.main.async {
                    self.statusLabel.text = "Camera access is required to scan QR codes. Enable it in Settings."
                }
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configureSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            DispatchQueue.main.async { self.statusLabel.text = "No camera available on this device." }
            return
        }
        session.beginConfiguration()
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        session.commitConfiguration()

        DispatchQueue.main.async {
            let layer = AVCaptureVideoPreviewLayer(session: self.session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = self.view.bounds
            self.view.layer.insertSublayer(layer, at: 0)
            self.previewLayer = layer
            self.statusLabel.isHidden = true
        }
        session.startRunning()
    }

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
