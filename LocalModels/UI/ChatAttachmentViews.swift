import QuickLookThumbnailing
import SwiftUI

enum ChatPhotoStatus {
    case enabled, disabled, download, downloading, checking, unknown, unavailable, textOnly

    var title: String {
        switch self {
        case .enabled: "Анализ фото"
        case .disabled: "Фото выключены"
        case .download: "Нужен модуль для фото"
        case .downloading: "Загрузка модуля"
        case .checking: "Проверка поддержки фото"
        case .unknown: "Поддержка фото не проверена"
        case .unavailable: "Фото недоступны"
        case .textOnly: "Только текст"
        }
    }

    var color: Color { self == .enabled ? KonturTheme.green : KonturTheme.muted }
}

struct ChatAttachmentTile: View {
    let attachment: ChatAttachment
    let onPreview: () -> Void
    var onRemove: (() -> Void)?
    var photoStatus: ChatPhotoStatus?

    private var readingStatus: String {
        if attachment.kind == .image, let photoStatus {
            if photoStatus == .textOnly, attachment.extractedText?.isEmpty == false {
                return "Только текст с фото"
            }
            if photoStatus != .textOnly { return photoStatus.title }
        }
        guard attachment.extractedText?.isEmpty == false else { return "Только в чате" }
        return attachment.wasTextTruncated == true ? "Фрагмент текста" : "Текст извлечён"
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onPreview) {
                HStack(spacing: 8) {
                    ChatAttachmentThumbnail(attachment: attachment)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(attachment.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(readingStatus)
                            .font(.caption)
                            .foregroundStyle(attachment.kind == .image && photoStatus == .enabled
                                             ? KonturTheme.green : KonturTheme.muted)
                    }
                    .frame(minWidth: attachment.kind == .image ? (onRemove == nil ? 162 : 125) : nil,
                           maxWidth: attachment.kind == .image ? 162 : 154, alignment: .leading)
                }
                .padding(.leading, 7)
                .padding(.trailing, onRemove == nil ? 7 : 0)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Предпросмотр: \(attachment.name)")
            .accessibilityValue(readingStatus)
            .accessibilityIdentifier("previewChatAttachment")

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KonturTheme.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Убрать вложение: \(attachment.name)")
                .accessibilityIdentifier("removeChatAttachment")
            }
        }
        .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct ChatAttachmentThumbnail: View {
    let attachment: ChatAttachment
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?

    private let size: CGFloat = 38

    private var icon: String {
        switch attachment.kind {
        case .document: "doc"
        case .image: "photo"
        case .video: "play.rectangle"
        case .audio: "waveform"
        }
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                if attachment.kind == .video {
                    Image(systemName: "play.circle.fill")
                        .foregroundStyle(.white)
                        .shadow(radius: 3)
                }
            } else {
                Image(systemName: icon)
                    .foregroundStyle(KonturTheme.accent)
            }
        }
        .frame(width: size, height: size)
        .background(KonturTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .task(id: attachment.id) {
            guard attachment.kind == .image || attachment.kind == .video else { return }
            let request = QLThumbnailGenerator.Request(
                fileAt: attachment.fileURL, size: CGSize(width: size, height: size), scale: scale,
                representationTypes: .thumbnail
            )
            let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            if !Task.isCancelled { image = representation?.uiImage }
        }
    }
}
