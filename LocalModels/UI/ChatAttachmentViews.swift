import QuickLookThumbnailing
import SwiftUI

struct ChatAttachmentTile: View {
    let attachment: ChatAttachment
    let onPreview: () -> Void
    var onRemove: (() -> Void)?

    private var readingStatus: String {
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
                            .foregroundStyle(KonturTheme.muted)
                    }
                    .frame(maxWidth: 154, alignment: .leading)
                }
                .padding(7)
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
