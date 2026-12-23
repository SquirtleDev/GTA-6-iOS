import Foundation
import SwiftUI
import AVFoundation
import CoreImage
import UIKit

/// Join-code QR: host shows it (Host tab), guest scans it
/// (Guest tab > Scan QR) instead of typing 8 digits.
/// Payload is a deep link so the iPhone Camera app can open
/// the app with the code too: squirtle-remoteplay://join?code=
enum JoinQR {
    static func payload(code: String) -> String {
        "squirtle-remoteplay://join?code=\(code)"
    }
    /// Accepts our deep link, a bare 8-digit code, or any text
    /// containing code=<8 digits>. Nil = not a join QR.
    static func parse(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 8, trimmed.allSatisfy(\.isNumber) { return trimmed }
        guard let range = trimmed.range(of: "code=") else { return nil }
        let digits = trimmed[range.upperBound...].prefix { $0.isNumber }
        return digits.count == 8 ? String(digits) : nil
    }
    static func image(code: String, size: CGFloat = 240) -> UIImage? {
        guard !code.isEmpty,
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload(code: code).utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = size / output.extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent)
        else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Camera QR scanner (guest). Real AVCapture metadata scan;
/// first valid join code wins, then it stops.
struct QRScannerView: View {
    @Environment(\.dismiss) var dismiss
    var onCode: (String) -> Void
    @State private var status = "Point the camera at the host's QR code"
    @State private var denied = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if denied {
                VStack(spacing: 16) {
                    Text("CAMERA OFF").font(.headline).foregroundStyle(.white)
                    Text("Allow camera in iPhone Settings > Squirtle Remote Play > Camera, or type the code instead.")
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center).padding(.horizontal, 32)
                }
            } else {
                QRScannerRepresentable { text in
                    if let code = JoinQR.parse(text) {
                        MenuSounds.shared.play(.popupYes)
                        onCode(code)
                        dismiss()
                    } else {
                        status = "That's not a join-code QR — try the host's code"
                    }
                } onDenied: { denied = true }
                .ignoresSafeArea()
            }
            VStack {
                HStack {
                    Button { MenuSounds.shared.play(.backCancel); dismiss() } label: {
                        Text("○  CANCEL").font(.headline).foregroundStyle(.white)
                            .padding(.horizontal, 16).frame(height: 36)
                            .background(Capsule().fill(Color.black.opacity(0.6)))
                    }.buttonStyle(.plain)
                    Spacer()
                }
                Spacer()
                Text(status).foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.65)))
                    .padding(.bottom, 28)
            }.padding(20)
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    var onText: (String) -> Void
    var onDenied: () -> Void
    func makeUIViewController(context: Context) -> QRScannerController {
        let vc = QRScannerController()
        vc.onText = onText
        vc.onDenied = onDenied
        return vc
    }
    func updateUIViewController(_ vc: QRScannerController, context: Context) {
        vc.onText = onText
        vc.onDenied = onDenied
    }
    static func dismantleUIViewController(_ vc: QRScannerController, coordinator: ()) {
        vc.stopSession()
    }
}

final class QRScannerController: UIViewController,
    AVCaptureMetadataOutputObjectsDelegate {
    var onText: ((String) -> Void)?
    var onDenied: (() -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var done = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: setup()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.setup() } else { self?.onDenied?() }
                }
            }
        default: onDenied?()
        }
    }

    private func setup() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { onDenied?(); return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { onDenied?(); return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        self.preview = preview
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
        if let connection = preview?.connection,
           connection.isVideoOrientationSupported {
            connection.videoOrientation = .landscapeRight
        }
    }

    func stopSession() {
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.stopRunning()
            }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !done,
              let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let text = object.stringValue else { return }
        if JoinQR.parse(text) != nil {
            done = true
            stopSession()
        }
        onText?(text)
    }
}
