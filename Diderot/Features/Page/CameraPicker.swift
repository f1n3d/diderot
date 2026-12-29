import Photos
import SwiftUI
import UIKit

/// Camera via `UIImagePickerController`; delivers the captured photo as JPEG.
struct CameraPicker: UIViewControllerRepresentable {
    /// Uploads the photo; whether it arrived where it was taken for. One that didn't goes to Photos (`deliver`).
    let onCapture: (Data) async -> Bool
    /// Says that it went there.
    let report: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    /// The app holds the only copy of a photo taken in it: one that `upload` couldn't bring where it belongs is saved.
    /// Told after a `pause`: the same toast says first why the upload failed.
    static func deliver(_ photo: Data, upload: (Data) async -> Bool, save: (Data) async -> Bool = saveToPhotos,
                        pause: Duration = ToastModifier.duration, report: (String) -> Void) async {
        guard await !upload(photo), await save(photo) else { return }
        // The reason was shown first, and is gone with this: in the background nobody read it yet.
        await BackgroundWork.untilBack()
        try? await Task.sleep(for: pause)
        report(String(localized: "The photo wasn't uploaded, so it's saved in Photos."))
    }

    /// False without the user's leave, which iOS asks for the first time, or when it can't be saved.
    static func saveToPhotos(_ photo: Data) async -> Bool {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { return false }
        do {
            // Photos calls it on a queue of its own: on the main actor, the module's default, it would crash.
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: photo, options: nil)
            }
            return true
        } catch {
            AppLog.ui.error("Photo not saved: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(parent: CameraPicker) {
            self.parent = parent
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            parent.dismiss()
            guard let image = info[.originalImage] as? UIImage else { return }
            let onCapture = parent.onCapture, report = parent.report
            // As one piece of work in the background: the upload's own time there ends with it, before a photo that didn't
            // get through is in Photos.
            BackgroundWork.run("Photo") {
                // A full-resolution photo takes a while to encode: not on the main thread, where it held up the UI.
                let data = await Task.detached(priority: .userInitiated) { image.jpegData(compressionQuality: 0.9) }.value
                if let data { await CameraPicker.deliver(data, upload: onCapture, report: report) }
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
