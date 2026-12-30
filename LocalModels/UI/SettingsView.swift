import SwiftUI

struct SettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ReasoningPreferences.expandWhileGenerating) private var expandWhileGenerating = true
    @AppStorage(ReasoningPreferences.collapseAfterReply) private var collapseAfterReply = true
    @AppStorage(ModelBadgePreferences.installedKey) private var installedBadges: ModelBadgeOptions = .all
    @AppStorage(ModelBadgePreferences.catalogKey) private var catalogBadges: ModelBadgeOptions = .all
    @State private var device = DeviceMemoryProfile.current
    @ObservedObject private var tools = ChatToolPreferences.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                reasoningSettings
                telegramSettings
                modelBadgeSettings
                deviceSettings
                appInformation
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(KonturTheme.background.ignoresSafeArea())
        .modifier(KonturNavigationBar(title: "Настройки"))
        .tint(KonturTheme.accent)
        .onAppear { device = .current }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { device = .current }
        }
    }

    private var reasoningSettings: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("Размышления модели")
            VStack(spacing: 0) {
                Toggle("Раскрывать во время генерации", isOn: $expandWhileGenerating)
                    .padding(14)
                    .accessibilityIdentifier("expandWhileGenerating")
                settingDivider
                Toggle("Сворачивать после ответа", isOn: $collapseAfterReply)
                    .padding(14)
                    .accessibilityIdentifier("collapseAfterReply")
            }
            .modifier(KonturPanel())
        }
    }

    private var telegramSettings: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("Telegram")
            Toggle("Подтверждать отправку", isOn: $tools.confirmTelegramSend)
                .padding(14)
                .modifier(KonturPanel())
                .accessibilityIdentifier("confirmTelegramSend")
            Text(tools.confirmTelegramSend
                 ? "В чате и «Командах» вы подтверждаете получателя и текст перед отправкой."
                 : "В чате и «Командах» агент отправляет сообщения сразу по вашему запросу.")
                .font(.subheadline)
                .foregroundStyle(KonturTheme.muted)
                .padding(.horizontal, 3)
        }
    }

    private var modelBadgeSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Плашки моделей")
            modelBadgeGroup("Скачанные модели", options: $installedBadges, idPrefix: "installedBadge")
            modelBadgeGroup("Каталог Hugging Face", options: $catalogBadges, idPrefix: "catalogBadge")
        }
    }

    private func modelBadgeGroup(
        _ title: String,
        options: Binding<ModelBadgeOptions>,
        idPrefix: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KonturTheme.muted)
                .padding(.horizontal, 3)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                badgeToggle("Оперативная память", option: .ram, options: options, id: "\(idPrefix)RAM")
                settingDivider
                badgeToggle("Место на диске", option: .disk, options: options, id: "\(idPrefix)Disk")
                settingDivider
                badgeToggle("Внешние инструменты", option: .tools, options: options, id: "\(idPrefix)Tools")
            }
            .modifier(KonturPanel())
        }
    }

    private func badgeToggle(
        _ title: String,
        option: ModelBadgeOptions,
        options: Binding<ModelBadgeOptions>,
        id: String
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { options.wrappedValue.contains(option) },
            set: { enabled in
                var selection = options.wrappedValue
                if enabled {
                    selection.insert(option)
                } else {
                    selection.remove(option)
                }
                options.wrappedValue = selection
            }
        ))
        .padding(14)
        .accessibilityIdentifier(id)
    }

    private var settingDivider: some View {
        Rectangle()
            .fill(KonturTheme.line)
            .frame(height: 1)
            .padding(.horizontal, 14)
            .accessibilityHidden(true)
    }

    private var deviceSettings: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("Устройство")
            ModelDeviceMemorySummary(device: device)
            if !device.isSimulator {
                Text("iOS определяет лимит приложения. Память загруженной модели входит в этот лимит.")
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
                    .padding(.horizontal, 3)
            }
        }
    }

    private var appInformation: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("О приложении")
            LabeledContent("Версия", value: appVersion)
                .padding(14)
                .modifier(KonturPanel())
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(KonturTheme.text)
            .padding(.horizontal, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        switch (version, build) {
        case let (version?, build?): return "\(version) (\(build))"
        case let (version?, nil): return version
        case let (nil, build?): return build
        case (nil, nil): return "—"
        }
    }
}
