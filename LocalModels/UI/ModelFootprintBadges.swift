import SwiftUI

struct ModelFootprintBadges: View {
    let fileBytes: Int64?
    var metadata: ModelMemoryMetadata? = nil
    let device: DeviceMemoryProfile
    var isRepository = false
    var visibility: ModelBadgeOptions = .all
    var toolSupport: HubToolSupport? = nil
    var metadataLoading = false

    @ViewBuilder
    var body: some View {
        if showDisk || visibility.contains(.ram) || (visibility.contains(.tools) && toolSupport != nil) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { badges }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 4) { badges }
            }
        }
    }

    private var showDisk: Bool { visibility.contains(.disk) && (fileBytes ?? 0) > 0 }

    @ViewBuilder
    private var badges: some View {
        if showDisk, let fileBytes {
            let size = KonturTheme.sizeLabel(fileBytes)
            KonturBadge(text: isRepository ? "Диск от \(size)" : "Диск \(size)", icon: "internaldrive")
                .accessibilityLabel(isRepository ? "Место на диске от \(size)" : "Место на диске \(size)")
                .accessibilityIdentifier("modelDiskBadge")
        }
        if visibility.contains(.ram) {
            memoryBadge(ModelCompatibility.evaluate(fileBytes: fileBytes, metadata: metadata, device: device))
        }
        if visibility.contains(.tools), let toolSupport {
            ModelToolSupportBadge(support: toolSupport)
        }
    }

    private func memoryBadge(_ assessment: ModelCompatibility) -> some View {
        let status = assessment.status
        let label = memoryLabel(assessment)
        return HStack(spacing: 4) {
            Image(systemName: "memorychip")
            Text(label)
            Image(systemName: status.badgeSymbol)
        }
        .font(.caption2.weight(.semibold))
        .monospacedDigit()
        .foregroundStyle(status.badgeColor)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(status.badgeColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(status.badgeDescription)
        .accessibilityIdentifier("modelRAMBadge")
    }

    private func memoryLabel(_ assessment: ModelCompatibility) -> String {
        if assessment.status == .unsupported { return "Модель не поддерживается" }
        guard let bytes = assessment.estimatedBytes else {
            if metadataLoading { return "ОЗУ уточняется…" }
            return isRepository ? "ОЗУ по файлам" : "ОЗУ неизвестно"
        }
        let size = ModelCompatibility.formatBytes(bytes)
        return isRepository ? "ОЗУ от \(size)" : "ОЗУ ≈ \(size)"
    }
}

struct ModelToolSupportBadge: View {
    let support: HubToolSupport

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "wrench.and.screwdriver")
            Text("Инструменты")
            Image(systemName: statusIcon)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(support == .declared ? KonturTheme.green : KonturTheme.muted)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Внешние инструменты")
        .accessibilityValue(statusDescription)
        .accessibilityIdentifier("modelToolBadge")
    }

    private var statusIcon: String {
        switch support {
        case .declared: "checkmark.circle.fill"
        case .unsupported: "minus.circle"
        case .unknown: "questionmark.circle"
        }
    }

    private var statusDescription: String {
        switch support {
        case .declared: "Поддержка указана в данных модели"
        case .unsupported: "Не поддерживаются"
        case .unknown: "Поддержка не подтверждена"
        }
    }
}

struct ModelDeviceMemorySummary: View {
    let device: DeviceMemoryProfile

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "memorychip")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(KonturTheme.accent)
                .frame(width: 34, height: 34)
                .background(KonturTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KonturTheme.text)
                memoryDetails
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .modifier(KonturPanel(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("deviceMemorySummary")
    }

    private var title: String {
        if device.isSimulator { return "\(device.name) · симулятор" }
        guard device.physicalBytes > 0 else { return device.name }
        return "\(device.name) · \(ModelCompatibility.formatBytes(device.physicalBytes)) ОЗУ"
    }

    @ViewBuilder
    private var memoryDetails: some View {
        if device.isSimulator {
            Text("Оценка по ОЗУ Mac · \(ModelCompatibility.formatBytes(device.physicalBytes))")
        } else if let available = device.availableBytes {
            if let limit = device.processLimitBytes {
                Text("Общий лимит приложения · ≈ \(ModelCompatibility.formatBytes(limit))")
            }
            Text("Приложению доступно сейчас · \(ModelCompatibility.formatBytes(available))")
        } else {
            Text("Лимит памяти приложения неизвестен")
        }
    }
}

private extension ModelCompatibilityStatus {
    var badgeColor: Color {
        switch self {
        case .likelyFits: KonturTheme.green
        case .borderline: Color(red: 0.96, green: 0.80, blue: 0.52)
        case .insufficient, .unsupported: Color(red: 0.98, green: 0.64, blue: 0.69)
        case .unknown: KonturTheme.muted
        }
    }

    var badgeSymbol: String {
        switch self {
        case .likelyFits: "checkmark.circle.fill"
        case .borderline: "exclamationmark.triangle.fill"
        case .insufficient: "xmark.circle.fill"
        case .unsupported: "slash.circle"
        case .unknown: "questionmark.circle"
        }
    }

    var badgeDescription: String {
        switch self {
        case .likelyFits: "Скорее всего, памяти хватит"
        case .borderline: "Сейчас может не хватить памяти"
        case .insufficient: "Вероятно, памяти не хватит"
        case .unsupported: "Модель не поддерживается"
        case .unknown: "Совместимость неизвестна"
        }
    }
}
