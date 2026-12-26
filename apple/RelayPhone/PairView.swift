import AVFoundation
import RelayCore
import RelayUI
import SwiftUI

struct PairView: View {
    @Environment(PhoneLink.self) private var link
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var problem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("In Relay on your Mac, choose Phone, then Pair a phone. Scan the code it shows.").font(Theme.sans(16)).lineSpacing(4).foregroundStyle(Theme.t2)
            Spacer()
            if !problem.isEmpty { Text(problem).font(Theme.sans(14)).foregroundStyle(Theme.fail).padding(.bottom, 12) }
            Button { scan() } label: { Text("Scan code").frame(maxWidth: .infinity, minHeight: 34) }.buttonStyle(SolidButton())
            Button { accept(UIPasteboard.general.string ?? "") } label: { Text("Paste code instead").frame(maxWidth: .infinity, minHeight: 34) }.buttonStyle(SolidButton(primary: false)).padding(.top, 10)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).background(Theme.bg)
        .navigationTitle("Pair your Mac").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .presentationDetents([.medium])
        .sheet(isPresented: $scanning) {
            ScannerView { s in scanning = false; accept(s) }.ignoresSafeArea()
                .overlay(alignment: .bottom) { Text("Point at the code on your Mac").font(Theme.sans(15, .medium)).foregroundStyle(.white).padding(.bottom, 50) }
        }
    }
    private func scan() {
        problem = ""
        guard AVCaptureDevice.default(for: .video) != nil else { problem = "No camera here. Copy the code on your Mac and paste it."; return }
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { if ok { scanning = true } else { problem = "Allow the camera in Settings, or paste the code." } }
        }
    }
    private func accept(_ s: String) {
        guard let c = PairingCode(url: s) else { problem = "That isn’t a Relay pairing code."; return }
        problem = ""; PairingStore.write(c); link.connect(c); dismiss()
    }
}

struct ScannerView: UIViewControllerRepresentable {
    var found: (String) -> Void
    func makeUIViewController(context: Context) -> Scanner { let s = Scanner(); s.found = found; return s }
    func updateUIViewController(_: Scanner, context: Context) {}

    final class Scanner: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var found: ((String) -> Void)?
        private var last: String?
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
            session.addInput(input)
            let out = AVCaptureMetadataOutput()
            session.addOutput(out); out.setMetadataObjectsDelegate(self, queue: .main); out.metadataObjectTypes = [.qr]
            let p = AVCaptureVideoPreviewLayer(session: session); p.videoGravity = .resizeAspectFill; view.layer.addSublayer(p); preview = p
            let s = session; DispatchQueue.global().async { s.startRunning() }
        }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }
        override func viewWillDisappear(_ a: Bool) { super.viewWillDisappear(a); session.stopRunning() }
        func metadataOutput(_: AVCaptureMetadataOutput, didOutput o: [AVMetadataObject], from _: AVCaptureConnection) {
            guard let s = (o.first as? AVMetadataMachineReadableCodeObject)?.stringValue, let f = found else { return }
            
            // Something else was in view. Keeps looking.
            guard s != last else { return }
            last = s; f(s)
        }
    }
}
