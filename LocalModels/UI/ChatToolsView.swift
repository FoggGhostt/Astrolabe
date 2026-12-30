import SwiftUI

struct ChatToolsView: View {
    @ObservedObject var preferences: ChatToolPreferences
    @ObservedObject private var telegram = TelegramService.shared
    @State private var showsTelegram = false
    @State private var showsTelegramDetails = false

    var body: some View {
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
        .modifier(KonturNavigationBar(title: "Инструменты"))
        .foregroundStyle(KonturTheme.text)
        .tint(KonturTheme.accent)
        .fullScreenCover(isPresented: $showsTelegram) {
            TelegramToolsView(service: telegram)
        }
        .sheet(isPresented: $showsTelegramDetails) {
            TelegramDetailsView()
        }
    }

    private func toolCard(_ tool: ChatTool) -> some View {
        let canReset = preferences.description(for: tool) != tool.defaultDescription
        return VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: Binding(
                get: { preferences.isEnabled(tool) },
                set: { enabled in
                    if tool == .telegram, enabled, telegram.access == nil {
                        showsTelegram = true
                    } else {
                        preferences.setEnabled(enabled, for: tool)
                    }
                }
            )) {
                HStack(spacing: 12) {
                    if tool == .telegram { TelegramIcon() }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tool.title)
                            .font(.headline)
                        Text(tool.rawValue)
                            .font(.caption.monospaced())
                            .foregroundStyle(KonturTheme.muted)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityIdentifier("chatToolToggle-\(tool.rawValue)")

            if tool == .telegram {
                telegramSettings
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Описание для модели")
                    .font(.subheadline.weight(.semibold))

                TextField("", text: Binding(
                    get: { preferences.description(for: tool) },
                    set: { preferences.setDescription($0, for: tool) }
                ), axis: .vertical)
                .font(.body)
                .textFieldStyle(.plain)
                .lineLimit((tool == .telegram ? 1 : 3)...12)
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
            } else if tool == .writeSkill {
                Text("Готовый скилл сразу появится в списке и станет доступен по @. Его можно открыть и отредактировать.")
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
            } else if tool == .writeFile {
                Text("В приложении «Файлы» откройте «На iPhone → Astrolabe → Файлы». По вашей просьбе модель создаст текстовый файл или допишет его. Лимит — 1 МБ на файл.\n\nПопробуйте «Сохрани план поездки в файл поездка.md».")
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
            }
        }
        .padding(14)
        .modifier(KonturPanel())
    }

    private var telegramSettings: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Чтение и отправка сообщений")
                Spacer(minLength: 4)
                Button("Подробнее") { showsTelegramDetails = true }
                    .fontWeight(.semibold)
            }
            .font(.subheadline)
            Button { showsTelegram = true } label: {
                if telegram.access != nil || telegram.state == .ready {
                    HStack(spacing: 12) {
                        Circle().fill(KonturTheme.green).frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(telegram.account.isEmpty ? "Telegram" : telegram.account)
                                .font(.subheadline.weight(.semibold))
                            Text(telegramAccessSummary)
                                .font(.caption)
                                .foregroundStyle(KonturTheme.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(KonturTheme.muted)
                    }
                    .padding(12)
                    .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    Text("Подключить Telegram")
                        .modifier(TelegramButtonLabel())
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var telegramAccessSummary: String {
        switch telegram.access {
        case .all: "Полный доступ"
        case .selected(let ids): "Выбрано чатов — \(ids.count)"
        case nil: "Настроить доступ"
        }
    }
}
