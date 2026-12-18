import SwiftUI

struct ModelRepositoryLink: View {
    let name: String
    let repositoryID: String

    var body: some View {
        if let url = HuggingFaceClient.repositoryURL(for: repositoryID) {
            Link(destination: url) {
                Text(name)
                    .underline()
                    .foregroundStyle(KonturTheme.accent)
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Открыть страницу модели на Hugging Face")
        } else {
            Text(name)
                .foregroundStyle(KonturTheme.text)
        }
    }
}
