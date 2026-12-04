import ImageIO
import PhotosUI
import Vision
import VisionKit

@MainActor
final class ReminderTextCapture: NSObject, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate,
                                 UINavigationControllerDelegate, @preconcurrency VNDocumentCameraViewControllerDelegate,
                                 UIAdaptivePresentationControllerDelegate {
    enum Source { case document, library, camera }

    private weak var presenter: UIViewController?
    private var completion: ((Result<String?, Error>) -> Void)?

    init(presenter: UIViewController) {
        self.presenter = presenter
    }

    func capture(_ source: Source, completion: @escaping (Result<String?, Error>) -> Void) {
        guard let presenter else { completion(.success(nil)); return }
        self.completion = completion
        let controller: UIViewController
        switch source {
        case .document:
            let scanner = VNDocumentCameraViewController()
            scanner.delegate = self
            controller = scanner
        case .library:
            var configuration = PHPickerConfiguration()
            configuration.filter = .images
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = self
            controller = picker
        case .camera:
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.delegate = self
            controller = picker
        }
        controller.presentationController?.delegate = self
        presenter.present(controller, animated: true)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finish(.success(nil))
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) {
            guard let item = results.first?.itemProvider else { self.finish(.success(nil)); return }
            _ = item.loadDataRepresentation(for: .image) { data, error in
                Task { @MainActor in
                    if let data {
                        self.recognize([data])
                    } else {
                        self.finish(.failure(error ?? ReminderProblem.textCaptureFailed))
                    }
                }
            }
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true) { self.finish(.success(nil)) }
    }

    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        picker.dismiss(animated: true) {
            guard let data = image?.jpegData(compressionQuality: 0.9) else {
                self.finish(.failure(ReminderProblem.textCaptureFailed))
                return
            }
            self.recognize([data])
        }
    }

    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        controller.dismiss(animated: true) { self.finish(.success(nil)) }
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
        controller.dismiss(animated: true) { self.finish(.failure(error)) }
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
        controller.dismiss(animated: true) { self.recognize(scan: scan) }
    }

    private func recognize(_ images: [Data]) {
        recognizeImages { images }
    }

    private func recognize(scan: VNDocumentCameraScan) {
        recognizeImages {
            (0..<scan.pageCount).lazy.compactMap { scan.imageOfPage(at: $0).jpegData(compressionQuality: 0.9) }
        }
    }

    private func recognizeImages<Images: Sequence>(_ images: @escaping () -> Images) where Images.Element == Data {
        Task {
            do {
                let text = try await Task.detached(priority: .userInitiated) {
                    var lines: [String] = []
                    for image in images() {
                        let source = CGImageSourceCreateWithData(image as CFData, nil)
                        let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
                        let rawOrientation = properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1
                        let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up
                        let request = VNRecognizeTextRequest()
                        request.recognitionLevel = .accurate
                        try VNImageRequestHandler(data: image, orientation: orientation).perform([request])
                        lines += (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                    }
                    let text = lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { throw ReminderProblem.noCapturedText }
                    return text
                }.value
                finish(.success(text))
            } catch {
                finish(.failure(error))
            }
        }
    }

    private func finish(_ result: Result<String?, Error>) {
        let completion = completion
        self.completion = nil
        completion?(result)
    }
}
