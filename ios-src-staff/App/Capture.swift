import SwiftUI
import UIKit
import Vision
import Speech
import AVFoundation

/** Camera (or the photo library where there is no camera), one picture back. */
struct PhotoPicker: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ v: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void
        init(_ done: @escaping (UIImage?) -> Void) { self.done = done }
        func imagePickerController(_ p: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ p: UIImagePickerController) { done(nil) }
    }
}

/** On-device text reading: the picture never leaves the phone. Digits and codes are what matter here. */
enum OCR {
    static func read(_ image: UIImage) async -> String {
        guard let cg = image.cgImage else { return "" }
        return await withCheckedContinuation { c in
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = false
            let h = VNImageRequestHandler(cgImage: cg, orientation: CGImagePropertyOrientation(image.imageOrientation))
            DispatchQueue.global(qos: .userInitiated).async {
                // answered once, whether it worked or not
                try? h.perform([req])
                c.resume(returning: (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n"))
            }
        }
    }
}

extension CGImagePropertyOrientation {
    init(_ o: UIImage.Orientation) {
        switch o {
        case .up: self = .up; case .down: self = .down; case .left: self = .left; case .right: self = .right
        case .upMirrored: self = .upMirrored; case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored; case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

/** «قول الرقم»: Egyptian Arabic speech to digits, until the person taps again. */
@MainActor
final class Voice: ObservableObject {
    @Published var listening = false
    private let engine = AVAudioEngine()
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var heard = ""
    private var target: ((String) -> Void)?

    func toggle(_ log: @escaping (String) -> Void, _ into: @escaping (String) -> Void) {
        if listening { stop(); return }
        SFSpeechRecognizer.requestAuthorization { s in
            Task { @MainActor in
                guard s == .authorized else { log("الإملاء مش مسموح؛ اكتب يدوي"); return }
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    Task { @MainActor in if ok { self.start(log, into) } else { log("الميكروفون مش مسموح؛ اكتب يدوي") } }
                }
            }
        }
    }

    private func start(_ log: @escaping (String) -> Void, _ into: @escaping (String) -> Void) {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "ar-EG")), rec.isAvailable else { log("الإملاء مش متاح على الموبايل ده"); return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest(); req.shouldReportPartialResults = true
            // a national ID stays on the phone when the phone can do it
            if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { b, _ in req.append(b) }
            engine.prepare(); try engine.start()
            heard = ""; target = into; request = req; listening = true
            log("قول الرقم، ودوس 🎙 تاني لما تخلص")
            task = rec.recognitionTask(with: req) { r, e in
                Task { @MainActor in
                    if let r = r { self.heard = r.bestTranscription.formattedString; into(CaptureTextParser.digitsOnly(self.heard)) }
                    if e != nil || (r?.isFinal ?? false) { self.stop() }
                }
            }
        } catch { log("الإملاء ما اشتغلش"); stop() }
    }

    func stop() {
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        request?.endAudio(); task?.cancel(); task = nil; request = nil; listening = false
        try? AVAudioSession.sharedInstance().setActive(false)
    }
}

/** false = the camera was refused before; says where to allow it. */
@MainActor func cameraAllowed(_ m: AppModel) -> Bool {
    if ![.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)) { return true }
    m.ask("الكاميرا مش مسموحة", "افتحها من: الإعدادات ← SMC Helper ← الكاميرا", [DialogButton(label: "تمام")]); return false
}

/** A number field with 🎙 and 📷 beside it, as on Android. [minDigits] picks the number out of a photo. */
struct CaptureField: View {
    @EnvironmentObject var m: AppModel
    let placeholder: String
    @Binding var text: String
    let minDigits: Int
    @StateObject private var voice = Voice()
    @State private var camera = false
    var body: some View {
        HStack {
            TextField(placeholder, text: $text).textFieldStyle(.roundedBorder).keyboardType(.numberPad).modifier(Digits())
            Button(voice.listening ? "⏹" : "🎙") { voice.toggle({ m.log($0) }) { text = $0 } }.buttonStyle(.bordered)
                .accessibilityLabel(voice.listening ? "وقّف الإملاء" : "أملي الرقم")
            Button("📷") { if cameraAllowed(m) { camera = true } }.buttonStyle(.bordered).accessibilityLabel("صوّر الرقم")
        }
        .sheet(isPresented: $camera) {
            PhotoPicker { img in
                camera = false
                guard let img = img else { return }
                Task {
                    let t = await OCR.read(img)
                    let best = Rx("[0-9٠-٩]{\(minDigits),}").findAll(t).map { ArabicDigits.normalize($0.value) }.max { $0.count < $1.count }
                    if let b = best { text = minDigits == 14 ? String(b.prefix(14)) : b } else { m.log("ما لقيتش رقم واضح في الصورة") }
                }
            }.ignoresSafeArea()
        }
    }
}
