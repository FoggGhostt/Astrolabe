import SwiftUI

struct ModelsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var library: ModelLibrary
    @AppStorage(ModelBadgePreferences.installedKey) private var installedBadges: ModelBadgeOptions = .all
    @State private var selectedModelID: String?
    @State private var pendingDeletion: InstalledModel?
    @State private var device = DeviceMemoryProfile.current
    @State private var installedMetadata: [InstalledModel: ModelMemoryMetadata] = [:]
    private let startsInCatalog: Bool
    private let onSelect: (InstalledModel) -> Void

    init(
        library: ModelLibrary,
        selectedModelID: String?,
        startsInCatalog: Bool,
        onSelect: @escaping (InstalledModel) -> Void
    ) {
        self.library = library
        self._selectedModelID = State(initialValue: selectedModelID)
        self.startsInCatalog = startsInCatalog
        self.onSelect = onSelect
    }

    var body: some View {
        NavigationStack {
            if startsInCatalog {
                HubCatalogView(library: library, device: $device)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Готово") { dismiss() }
                        }
                    }
            } else {
                manager
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { device = .current }
        }
        .tint(KonturTheme.accent)
        .presentationDragIndicator(.visible)
        .alert("Операция с моделью не выполнена", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("Закрыть", role: .cancel) { library.errorMessage = nil }
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    private var manager: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                ModelDeviceMemorySummary(device: device)
                if !library.downloads.isEmpty {
                    downloadSection
                }
                installedSection
                recommendations
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(KonturTheme.background.ignoresSafeArea())
        .onAppear { device = .current }
        .navigationTitle("Модели")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Готово") { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    HubCatalogView(library: library, device: $device)
                } label: {
                    Label("Каталог", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .accessibilityLabel("Каталог Hugging Face")
            }
        }
        .confirmationDialog(
            "Удалить модель с устройства?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { model in
            Button("Удалить", role: .destructive) {
                library.delete(model)
            }
        } message: { model in
            Text(model.name)
        }
    }

    private var downloadSection: some View {
        let downloads = library.downloads.values.sorted { $0.name < $1.name }
        return VStack(alignment: .leading, spacing: 9) {
            sectionTitle("Загрузки")
            VStack(spacing: 0) {
                ForEach(downloads, id: \.id) { download in
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(download.name).font(.subheadline.weight(.semibold))
                            DownloadMeter(download: download)
                        }
                        Button {
                            library.cancelDownload(download.id)
                        } label: {
                            Image(systemName: "xmark.circle")
                                .font(.title3)
                                .foregroundStyle(KonturTheme.muted)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Отменить загрузку \(download.name)")
                    }
                    .padding(14)

                    if download.id != downloads.last?.id {
                        rowDivider
                    }
                }
            }
            .modifier(KonturPanel())
        }
    }

    private var installedSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("На устройстве")
            if library.installed.isEmpty {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "internaldrive")
                        .font(.title3)
                        .foregroundStyle(KonturTheme.accent)
                        .frame(width: 40, height: 40)
                        .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Моделей пока нет")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(KonturTheme.text)
                        Text("Выберите модель ниже или найдите её в каталоге.")
                            .font(.caption)
                            .foregroundStyle(KonturTheme.muted)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .modifier(KonturPanel())
            } else {
                let activeID = library.installed.first { $0.id == selectedModelID }?.id ?? library.installed.first?.id
                VStack(spacing: 0) {
                    ForEach(library.installed) { model in
                        installedRow(model, isSelected: model.id == activeID)
                        if model.id != library.installed.last?.id {
                            rowDivider
                        }
                    }
                }
                .modifier(KonturPanel())
            }
        }
    }

    private func installedRow(_ model: InstalledModel, isSelected: Bool) -> some View {
        let metadata = installedMetadata[model]
        let toolSupport = metadata?.toolSupport ?? model.toolSupport ?? .unknown
        let needsMetadata = !installedBadges.intersection([.ram, .tools]).isEmpty
        return HStack(spacing: 3) {
            Button {
                selectedModelID = model.id
                onSelect(model)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(KonturTheme.text)
                        Text(model.repositoryID)
                            .font(.caption)
                            .foregroundStyle(KonturTheme.muted)
                            .lineLimit(1)
                        ModelFootprintBadges(
                            fileBytes: model.size,
                            metadata: metadata,
                            device: device,
                            visibility: installedBadges,
                            toolSupport: toolSupport
                        )
                    }
                    Spacer(minLength: 0)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? KonturTheme.green : KonturTheme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Menu {
                Button("Удалить модель", systemImage: "trash", role: .destructive) {
                    pendingDeletion = model
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(KonturTheme.muted)
                    .frame(width: 42, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Действия для \(model.name)")
        }
        .padding(.leading, 14)
        .padding(.trailing, 5)
        .padding(.vertical, 12)
        .task(id: needsMetadata ? model : nil) {
            guard needsMetadata, installedMetadata[model] == nil,
                  let metadata = await GGUFMemoryReader.shared.metadata(for: model),
                  !Task.isCancelled else { return }
            installedMetadata[model] = metadata
        }
    }

    private var recommendations: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("Рекомендуемые модели")
            VStack(spacing: 0) {
                ForEach(RecommendedModel.models, id: \.id) { recommendation in
                    recommendationRow(recommendation)
                    if recommendation.id != RecommendedModel.models.last?.id {
                        rowDivider
                    }
                }
            }
            .modifier(KonturPanel())

            NavigationLink {
                HubCatalogView(library: library, device: $device)
            } label: {
                HStack {
                    Label("Каталог Hugging Face", systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(KonturTheme.accent)
                .padding(14)
                .modifier(KonturPanel(cornerRadius: 16))
            }
            .buttonStyle(.plain)
        }
    }

    private func recommendationRow(_ recommendation: RecommendedModel) -> some View {
        let file = recommendation.file
        let repository = recommendation.repository

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(recommendation.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KonturTheme.text)
                Text(recommendation.detail)
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ModelFootprintBadges(fileBytes: file.size, device: device)
            }
            Spacer(minLength: 0)
            ModelDownloadButton(library: library, repository: repository, file: file, displayName: recommendation.name)
        }
        .padding(14)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(KonturTheme.text)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 3)
    }

    private var rowDivider: some View {
        Rectangle().fill(KonturTheme.line).frame(height: 1).padding(.horizontal, 14)
    }
}

struct DownloadMeter: View {
    let download: ModelDownload

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let fraction = download.fraction {
                ProgressView(value: fraction)
                    .tint(KonturTheme.accent)
                    .accessibilityLabel("Ход загрузки")
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(KonturTheme.accent)
                    .accessibilityLabel("Подготовка загрузки")
            }
            if download.receivedBytes > 0 {
                Text(byteProgress)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(KonturTheme.muted)
            }
        }
    }

    private var byteProgress: String {
        let receivedLabel = KonturTheme.sizeLabel(download.receivedBytes)
        guard let total = download.totalBytes else { return receivedLabel }
        return "\(receivedLabel) из \(KonturTheme.sizeLabel(total))"
    }
}

struct ModelDownloadButton: View {
    @ObservedObject var library: ModelLibrary
    let repository: HubRepository
    let file: HubFile
    var displayName: String? = nil

    var body: some View {
        let id = file.installationID(in: repository)
        if library.installed.contains(where: { $0.id == id }) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(KonturTheme.green)
                .frame(width: 44, height: 44)
                .accessibilityLabel("Установлена")
        } else if let download = library.downloads[id] {
            Button {
                library.cancelDownload(id)
            } label: {
                Image(systemName: "stop.circle")
                    .font(.title2)
                    .foregroundStyle(KonturTheme.accent)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Отменить загрузку")
            .accessibilityValue(download.fraction?.formatted(.percent.precision(.fractionLength(0))) ?? "Загрузка")
        } else {
            Button {
                library.download(file, from: repository, displayName: displayName)
            } label: {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(KonturTheme.accent)
                    .frame(width: 44, height: 44)
                    .background(KonturTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Скачать \(displayName ?? file.name)")
        }
    }
}
