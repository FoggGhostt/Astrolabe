import SwiftUI

struct ModelsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var library: ModelLibrary
    @AppStorage(ModelBadgePreferences.installedKey) private var installedBadges: ModelBadgeOptions = .all
    @State private var selectedModelID: String?
    @State private var pendingDeletion: InstalledModel?
    @State private var device = DeviceMemoryProfile.current
    @State private var installedMetadata: [InstalledModel: ModelMemoryMetadata] = [:]
    @State private var checkedInstalledMetadata: Set<InstalledModel> = []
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
        Group {
            if startsInCatalog {
                HubCatalogView(library: library, device: $device)
            } else {
                manager
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { device = .current }
        }
        .tint(KonturTheme.accent)
    }

    private var manager: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if !library.downloads.isEmpty || !library.photoDownloads.isEmpty {
                    downloadSection
                }
                installedSection
                catalogLink
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(KonturTheme.background.ignoresSafeArea())
        .onAppear { device = .current }
        .modifier(KonturNavigationBar(title: "Модели"))
        .toolbar {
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
        let photoModels = library.installed.filter { library.photoDownloads[$0.id] != nil }
        return VStack(alignment: .leading, spacing: 9) {
            sectionTitle("Загрузки")
            VStack(spacing: 0) {
                ForEach(downloads, id: \.id) { download in
                    downloadRow(download, title: download.name) {
                        library.cancelDownload(download.id)
                    }
                    if download.id != downloads.last?.id || !photoModels.isEmpty {
                        rowDivider
                    }
                }
                ForEach(photoModels) { model in
                    if let download = library.photoDownloads[model.id] {
                        downloadRow(download, title: "Модуль для фото · \(model.name)") {
                            library.cancelPhotoDownload(for: model)
                        }
                        if model.id != photoModels.last?.id {
                            rowDivider
                        }
                    }
                }
            }
            .modifier(KonturPanel())
        }
    }

    private func downloadRow(_ download: ModelDownload, title: String, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline.weight(.semibold))
                DownloadMeter(download: download)
            }
            Button(action: cancel) {
                Image(systemName: "xmark.circle")
                    .font(.title3)
                    .foregroundStyle(KonturTheme.muted)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Отменить загрузку \(title)")
        }
        .padding(14)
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
                        Text("Откройте каталог Hugging Face, чтобы скачать модель.")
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
                        PhotoModuleControls(model: model, library: library)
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
            VStack(alignment: .leading, spacing: 6) {
                ModelRepositoryLink(name: model.name, repositoryID: model.repositoryID)
                    .font(.subheadline.weight(.semibold))

                Button {
                    selectedModelID = model.id
                    onSelect(model)
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.repositoryID)
                                .font(.caption)
                                .foregroundStyle(KonturTheme.muted)
                                .lineLimit(1)
                            ModelFootprintBadges(
                                fileBytes: model.size,
                                metadata: metadata,
                                device: device,
                                visibility: installedBadges,
                                toolSupport: toolSupport,
                                metadataLoading: needsMetadata && !checkedInstalledMetadata.contains(model)
                            )
                        }
                        Spacer(minLength: 0)
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? KonturTheme.green : KonturTheme.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityHint("Выбрать модель \(model.name) для чата")
            }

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
            guard needsMetadata, !checkedInstalledMetadata.contains(model) else { return }
            let metadata = await GGUFMemoryReader.shared.metadata(for: model)
            guard !Task.isCancelled else { return }
            installedMetadata[model] = metadata
            checkedInstalledMetadata.insert(model)
        }
    }

    private var catalogLink: some View {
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

private struct PhotoModuleControls: View {
    let model: InstalledModel
    @ObservedObject var library: ModelLibrary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.photoModules?.isEmpty == true {
                Text("Только текст")
                    .font(.footnote)
                    .foregroundStyle(KonturTheme.muted)
            } else {
                Rectangle().fill(KonturTheme.line).frame(height: 1)
                if let module = model.photoModule {
                    Toggle(isOn: Binding(
                        get: { model.photosEnabled },
                        set: { library.setPhotosEnabled($0, for: model) }
                    )) {
                        title
                    }
                    .tint(KonturTheme.accent)
                    moduleLabel(module)
                    Text(model.photosEnabled
                         ? "Модуль занимает ОЗУ только при работе с фото."
                         : "Модуль выгружен из ОЗУ. Файл остаётся на устройстве.")
                        .font(.footnote)
                        .foregroundStyle(KonturTheme.muted)
                } else {
                    title
                    downloadControls
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .task(id: model.id) {
            if model.photoModules == nil {
                await library.loadPhotoModules(for: model)
            }
        }
    }

    private var title: some View {
        Label {
            Text("Изображения")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KonturTheme.text)
        } icon: {
            Image(systemName: "photo.on.rectangle")
                .font(.headline)
                .foregroundStyle(KonturTheme.accent)
        }
    }

    private func moduleLabel(_ module: PhotoModule) -> some View {
        Text("\(module.name) · \(KonturTheme.sizeLabel(module.size))")
            .font(.footnote)
            .foregroundStyle(KonturTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var downloadControls: some View {
        if let download = library.photoDownloads[model.id] {
            let percent = download.fraction?.formatted(.percent.precision(.fractionLength(0)))
            Text(percent.map { "Загрузка модуля · \($0)" } ?? "Загрузка модуля…")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(KonturTheme.accent)
            Text("Пока доступны текстовые запросы.")
                .font(.footnote)
                .foregroundStyle(KonturTheme.muted)
        } else if library.photoChecks.contains(model.id) {
            ProgressView("Проверка поддержки фото…")
                .font(.footnote)
        } else if let error = library.photoErrors[model.id] {
            Text(error)
                .font(.footnote)
                .foregroundStyle(KonturTheme.muted)
            if model.photoModules == nil {
                Button("Повторить проверку") {
                    Task { await library.loadPhotoModules(for: model) }
                }
                .buttonStyle(PhotoModuleButtonStyle())
            } else {
                moduleLink("Повторить загрузку")
            }
        } else if let modules = model.photoModules, let module = modules.first {
            if modules.count == 1 {
                moduleLabel(module)
            } else {
                Text(modules.map { "\($0.format) · \(KonturTheme.sizeLabel($0.size))" }.joined(separator: " / "))
                    .font(.footnote)
                    .foregroundStyle(KonturTheme.muted)
            }
            moduleLink("Скачать модуль для фото")
        }
    }

    private func moduleLink(_ title: String) -> some View {
        NavigationLink {
            PhotoModuleView(modelID: model.id, library: library)
        } label: {
            Text(title)
        }
        .buttonStyle(PhotoModuleButtonStyle())
    }
}

private struct PhotoModuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(KonturTheme.accentInk)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(KonturTheme.accent, in: RoundedRectangle(cornerRadius: 13))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

private struct PhotoModuleView: View {
    let modelID: String
    @ObservedObject var library: ModelLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var selected: PhotoModule?

    private var model: InstalledModel? {
        library.installed.first { $0.id == modelID }
    }

    var body: some View {
        ScrollView {
            if let model {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.name).font(.headline)
                        Text(model.repositoryID)
                            .font(.footnote)
                            .foregroundStyle(KonturTheme.muted)
                    }
                    if let error = library.photoErrors[modelID] {
                        failure(error, model: model)
                    } else if let modules = model.photoModules, !modules.isEmpty {
                        choices(modules, model: model)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(KonturTheme.background.ignoresSafeArea())
        .modifier(KonturNavigationBar(title: "Модуль для фото"))
        .onChange(of: library.photoDownloads[modelID] != nil || model?.photoModule != nil || model == nil) { _, leave in
            if leave { dismiss() }
        }
    }

    private func choices(_ modules: [PhotoModule], model: InstalledModel) -> some View {
        let selection = modules.count == 1 ? modules.first : selected
        return VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 0) {
                ForEach(modules) { module in
                    Button {
                        selected = module
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(optionTitle(module)).font(.headline)
                                Text(optionDescription(module))
                                    .font(.subheadline)
                                    .foregroundStyle(KonturTheme.muted)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: module == selection ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(module == selection ? KonturTheme.green : KonturTheme.muted)
                        }
                        .padding(16)
                        .frame(minHeight: 96)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(module == selection ? .isSelected : [])
                    if module != modules.last {
                        Rectangle().fill(KonturTheme.line).frame(height: 1).padding(.horizontal, 14)
                    }
                }
            }
            .modifier(KonturPanel())
            Text(modules.count == 1
                 ? "Для анализа фото нужен этот файл. Скачать его можно отдельно от модели."
                 : "Для анализа фото нужен один из этих файлов. Скачать его можно отдельно от модели.")
                .font(.footnote)
                .foregroundStyle(KonturTheme.muted)
            Button(selection.map { "Скачать \(optionTitle($0))" } ?? "Выберите модуль") {
                guard let selection else { return }
                library.downloadPhotoModule(selection, for: model)
            }
            .buttonStyle(PhotoModuleButtonStyle())
            .disabled(selection == nil)
            .opacity(selection == nil ? 0.5 : 1)
        }
    }

    private func optionTitle(_ module: PhotoModule) -> String {
        "\(module.format) · \(KonturTheme.sizeLabel(module.size))"
    }

    private func optionDescription(_ module: PhotoModule) -> String {
        switch module.format {
        case "Q8_0": "Меньше места на устройстве"
        case "F16", "BF16": "Более высокая точность весов"
        default: module.name
        }
    }

    private func failure(_ message: String, model: InstalledModel) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Загрузка прервалась", systemImage: "wifi.exclamationmark")
                .font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(KonturTheme.muted)
            Text("Текстовый чат доступен.")
                .font(.footnote)
                .foregroundStyle(KonturTheme.muted)
            Button("Повторить загрузку") {
                library.retryPhotoModule(for: model)
            }
            .buttonStyle(PhotoModuleButtonStyle())
            if (model.photoModules?.count ?? 0) > 1 {
                Button("Выбрать другой модуль") {
                    selected = nil
                    library.clearPhotoError(for: model)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KonturTheme.accent)
                .frame(minHeight: 44)
            }
        }
        .padding(16)
        .modifier(KonturPanel())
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
                library.download(file, from: repository)
            } label: {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(KonturTheme.accent)
                    .frame(width: 44, height: 44)
                    .background(KonturTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Скачать \(file.name)")
        }
    }
}
