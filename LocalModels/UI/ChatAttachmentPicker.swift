import AVFoundation
import CoreTransferable
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ChatAttachmentSource {
    case files, photos, camera
}

@MainActor
final class ChatAttachmentDraft: ObservableObject {
    @Published private(set) var attachments: [ChatAttachment] = []
    @Published private(set) var isImporting = false
    @Published var errorMessage: String?
    private var importTask: Task<Void, Never>?

    fileprivate func importItems(_ items: [ChatAttachmentInput], onComplete: ((String?) -> Void)? = nil) {
        guard !items.isEmpty, importTask == nil else { return }
        isImporting = true
        importTask = Task { [weak self] in
            var failure: String?
            for item in items {
                guard !Task.isCancelled else { return }
                do {
                    let attachment = try await item.load()
                    guard let self, !Task.isCancelled else {
                        await ChatAttachmentLibrary.remove(attachment)
                        return
                    }
                    self.attachments.append(attachment)
                } catch {
                    guard !Task.isCancelled else { return }
                    failure = error.localizedDescription
                }
            }
            self?.importTask = nil
            self?.isImporting = false
            if let onComplete {
                onComplete(failure)
            } else {
                self?.errorMessage = failure
            }
        }
    }

    func remove(_ attachment: ChatAttachment) {
        attachments.removeAll { $0.id == attachment.id }
        Task { await ChatAttachmentLibrary.remove(attachment) }
    }

    func didSend() {
        attachments.removeAll()
    }

    func discard() {
        importTask?.cancel()
        importTask = nil
        isImporting = false
        errorMessage = nil
        let discarded = attachments
        attachments.removeAll()
        Task { await ChatAttachmentLibrary.remove(discarded) }
    }
}

struct ChatAttachmentPicker: ViewModifier {
    @Binding var source: ChatAttachmentSource?
    @ObservedObject var draft: ChatAttachmentDraft
    @State private var photos: [PhotosPickerItem] = []
    @State private var cameraImportError: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: presented(.files), allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): draft.importItems(urls.map(ChatAttachmentInput.file))
                case .failure(let error): draft.errorMessage = error.localizedDescription
                }
            }
            .photosPicker(
                isPresented: presented(.photos), selection: $photos, selectionBehavior: .ordered,
                matching: .any(of: [.images, .videos]), preferredItemEncoding: .current
            )
            .onChange(of: photos) { _, selected in
                guard !selected.isEmpty else { return }
                draft.importItems(selected.map(ChatAttachmentInput.library))
                photos.removeAll()
            }
            .fullScreenCover(isPresented: presented(.camera), onDismiss: {
                if let cameraImportError { draft.errorMessage = cameraImportError }
                cameraImportError = nil
            }) {
                ZStack {
                    ChatAttachmentCamera { result in
                        guard let result else {
                            source = nil
                            return
                        }
                        // Keep the picker alive while its temporary video is being copied.
                        draft.importItems([result]) { failure in
                            cameraImportError = failure
                            source = nil
                        }
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(!draft.isImporting)

                    if draft.isImporting {
                        ProgressView("Добавление…")
                            .tint(KonturTheme.accent)
                            .padding(16)
                            .modifier(KonturPanel(cornerRadius: 14))
                    }
                }
                .interactiveDismissDisabled(draft.isImporting)
            }
    }

    private func presented(_ option: ChatAttachmentSource) -> Binding<Bool> {
        Binding {
            source == option
        } set: { isPresented in
            if isPresented {
                source = option
            } else if source == option {
                source = nil
            }
        }
    }
}

fileprivate enum ChatAttachmentInput {
    case file(URL)
    case photo(UIImage)
    case library(PhotosPickerItem)

    func load() async throws -> ChatAttachment {
        switch self {
        case .file(let url):
            return try await ChatAttachmentLibrary.importFile(at: url)
        case .photo(let photo):
            let jpegData = await Task.detached(priority: .userInitiated) {
                photo.jpegData(compressionQuality: 0.9)
            }.value
            guard let jpegData else { throw ChatAttachmentPickerError.unavailable }
            return try await ChatAttachmentLibrary.importPhoto(jpegData: jpegData)
        case .library(let item):
            guard let transfer = try await item.loadTransferable(type: ChatPhotoLibraryTransfer.self) else {
                throw ChatAttachmentPickerError.unavailable
            }
            return transfer.attachment
        }
    }
}

private struct ChatPhotoLibraryTransfer: Transferable {
    let attachment: ChatAttachment

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            try await Self(attachment: ChatAttachmentLibrary.importFile(at: received.file))
        }
        FileRepresentation(importedContentType: .movie) { received in
            try await Self(attachment: ChatAttachmentLibrary.importFile(at: received.file))
        }
    }
}

private enum ChatAttachmentPickerError: LocalizedError {
    case unavailable

    var errorDescription: String? { "Не удалось получить выбранное фото или видео." }
}

struct ChatAttachmentCamera: UIViewControllerRepresentable {
    fileprivate let onCapture: (ChatAttachmentInput?) -> Void

    static var isAvailable: Bool { !supportedMediaTypes.isEmpty }

    private static let supportedMediaTypes: [String] = {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return [] }
        let available = UIImagePickerController.availableMediaTypes(for: .camera) ?? []
        return [UTType.image.identifier, UTType.movie.identifier].filter(available.contains)
    }()

    static func canCapture() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCapture: onCapture) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.mediaTypes = Self.supportedMediaTypes
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {
        context.coordinator.onCapture = onCapture
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        fileprivate var onCapture: (ChatAttachmentInput?) -> Void

        fileprivate init(onCapture: @escaping (ChatAttachmentInput?) -> Void) {
            self.onCapture = onCapture
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onCapture(nil)
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let movie = info[.mediaURL] as? URL {
                onCapture(.file(movie))
            } else if let photo = info[.originalImage] as? UIImage {
                onCapture(.photo(photo))
            } else {
                onCapture(nil)
            }
        }
    }
}
