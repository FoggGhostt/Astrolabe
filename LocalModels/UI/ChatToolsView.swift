import SwiftUI

struct ChatToolsView: View {
    @ObservedObject var preferences: ChatToolPreferences
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(ChatTool.allCases, id: \.self) { tool in
                        toolCard(tool)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(KonturTheme.background.ignoresSafeArea())
            .navigationTitle("Инструменты")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .foregroundStyle(KonturTheme.text)
        .tint(KonturTheme.accent)
        .presentationDragIndicator(.visible)
    }

    private func toolCard(_ tool: ChatTool) -> some View {
        let canReset = preferences.description(for: tool) != tool.defaultDescription
        return VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: Binding(
                get: { preferences.isEnabled(tool) },
                set: { preferences.setEnabled($0, for: tool) }
            )) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.title)
                        .font(.headline)
                    Text(tool.rawValue)
                        .font(.caption.monospaced())
                        .foregroundStyle(KonturTheme.muted)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier("chatToolToggle-\(tool.rawValue)")

            VStack(alignment: .leading, spacing: 8) {
                Text("Описание для модели")
                    .font(.subheadline.weight(.semibold))

                TextField("", text: Binding(
                    get: { preferences.description(for: tool) },
                    set: { preferences.setDescription($0, for: tool) }
                ), axis: .vertical)
                .font(.body)
                .textFieldStyle(.plain)
                .lineLimit(3...12)
                .padding(10)
                .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("Описание для модели. \(tool.title)")
                .accessibilityIdentifier("chatToolDescription-\(tool.rawValue)")

                Button("Вернуть исходное описание") { preferences.resetDescription(for: tool) }
                    .font(.subheadline)
                    .foregroundStyle(canReset ? KonturTheme.accent : KonturTheme.muted)
                    .disabled(!canReset)
                    .accessibilityIdentifier("chatToolReset-\(tool.rawValue)")
            }

            if tool == .webSearch {
                Text("Приложение отправляет поисковый запрос в Google и передаёт найденные фрагменты модели.")
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
            } else if tool == .fetchURL {
                Text("При вызове приложение обращается к сайту по указанному адресу.")
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
            } else if tool == .latexPDF {
                Text("Вставьте LaTeX или прикрепите .tex и связанные файлы. Готовый PDF появится в чате.")
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
            }
        }
        .padding(14)
        .modifier(KonturPanel())
    }
}
