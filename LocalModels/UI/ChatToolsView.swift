import SwiftUI

struct ChatToolsView: View {
    @ObservedObject var preferences: ChatToolPreferences
    @Environment(\.dismiss) private var dismiss
    @FocusState private var braveKeyFocused: Bool
    @State private var braveKeyDraft = ""
    @State private var credentialError: String?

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
            .alert("Ключ Brave Search", isPresented: Binding(
                get: { credentialError != nil },
                set: { if !$0 { credentialError = nil } }
            )) {
                Button("Закрыть", role: .cancel) { credentialError = nil }
            } message: {
                Text(credentialError ?? "")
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
                Rectangle()
                    .fill(KonturTheme.line)
                    .frame(height: 1)
                    .accessibilityHidden(true)
                braveSettings
            } else if tool == .fetchURL {
                Text("При вызове приложение обращается к сайту по указанному адресу.")
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
            }
        }
        .padding(14)
        .modifier(KonturPanel())
    }

    private var braveSettings: some View {
        let canSave = !braveKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            Text("Ключ API Brave Search")
                .font(.subheadline.weight(.semibold))

            SecureField("Введите ключ", text: $braveKeyDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(saveBraveKey)
                .focused($braveKeyFocused)
                .padding(10)
                .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("Ключ API Brave Search")
                .accessibilityIdentifier("braveAPIKey")

            Text(preferences.braveAPIKey.isEmpty ? "Для поиска нужен ключ Brave Search." : "Ключ сохранён.")
                .font(.caption)
                .foregroundStyle(KonturTheme.muted)

            Text("Поисковый запрос отправляется в Brave Search.")
                .font(.caption)
                .foregroundStyle(KonturTheme.muted)

            if preferences.braveAPIKey.isEmpty, let url = URL(string: "https://api-dashboard.search.brave.com/") {
                Link("Получить ключ Brave Search", destination: url)
                    .font(.subheadline)
            }

            HStack(spacing: 16) {
                Button("Сохранить ключ", action: saveBraveKey)
                    .foregroundStyle(canSave ? KonturTheme.accent : KonturTheme.muted)
                    .disabled(!canSave)
                    .accessibilityIdentifier("saveBraveAPIKey")
                if !preferences.braveAPIKey.isEmpty {
                    Button("Удалить ключ", role: .destructive) { changeBraveKey("") }
                        .accessibilityIdentifier("removeBraveAPIKey")
                }
            }
            .font(.subheadline)
        }
    }

    private func saveBraveKey() {
        guard !braveKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        changeBraveKey(braveKeyDraft)
    }

    private func changeBraveKey(_ key: String) {
        do {
            try preferences.setBraveAPIKey(key)
            braveKeyDraft = ""
            braveKeyFocused = false
        } catch {
            credentialError = key.isEmpty ? "Не удалось удалить ключ из Связки ключей." : "Не удалось сохранить ключ в Связке ключей."
        }
    }
}
