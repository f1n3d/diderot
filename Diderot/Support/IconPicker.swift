import PhotosUI
import SwiftUI

/// The person's avatar, the workspace's icon or a space's, with a menu to change or remove it.
struct IconPicker<Icon: View>: View {
    let hasImage: Bool
    /// Sends the new image, or nil to remove the one there.
    let save: (CoverImage.File?) async throws -> Void
    /// Says why an image couldn't be used or saved.
    let report: (String) -> Void
    @ViewBuilder let icon: Icon

    @State private var isSaving = false
    @State private var showsPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showsCamera = false
    @State private var showsFileImporter = false

    var body: some View {
        Menu {
            Button("Photo Library", systemImage: "photo.on.rectangle") { showsPhotoPicker = true }
            if CameraPicker.isAvailable {
                Button("Take Photo", systemImage: "camera") { showsCamera = true }
            }
            Button("Choose File", systemImage: "folder") { showsFileImporter = true }
            if hasImage {
                Button("Remove Picture", systemImage: "trash", role: .destructive) { change { nil } }
            }
        } label: {
            VStack(spacing: 8) {
                icon
                    .opacity(isSaving ? 0.4 : 1)
                    .overlay { if isSaving { ProgressView() } }
                Text("Change Picture").font(.subheadline)
            }
        }
        .disabled(isSaving)
        .accessibilityIdentifier("change-picture")
        .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            pick { try await CoverImage.file(from: item, for: .icon) }
        }
        .linkFullScreenCover(isPresented: $showsCamera) {
            CameraPicker { data in
                await pick { try await CoverImage.file(from: data, name: nil, for: .icon) }.value
            } report: { report($0) }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): pick { try await CoverImage.file(at: url, for: .icon) }
            case .failure(let error): report(error.userMessage)
            }
        }
    }

    /// A photo that doesn't come (nil) changes nothing. The task tells whether the image was saved.
    @discardableResult
    private func pick(_ prepare: @escaping @Sendable () async throws -> CoverImage.File?) -> Task<Bool, Never> {
        change {
            guard let file = try await prepare() else { throw CancellationError() }
            return file
        }
    }

    @discardableResult
    private func change(_ file: @escaping () async throws -> CoverImage.File?) -> Task<Bool, Never> {
        isSaving = true
        return Task {
            defer { isSaving = false }
            do {
                try await save(try await file())
                return true
            } catch is CancellationError {
                return false
            } catch {
                report(error.userMessage)
                return error is SavedUnseen
            }
        }
    }
}
