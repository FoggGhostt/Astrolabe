import SwiftUI

struct HubCatalogView: View {
    @ObservedObject var library: ModelLibrary
    @Binding var device: DeviceMemoryProfile
    @AppStorage(ModelBadgePreferences.catalogKey) private var visibleBadges: ModelBadgeOptions = .all
    @State private var query = ""
    @State private var phase = LoadPhase<HubRepository>.loading
    @State private var retryNumber = 0
    private let client = HuggingFaceClient()

    private var searchTerm: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                switch phase {
                case .loading:
                    ProgressView("Загрузка каталога…")
                        .frame(maxWidth: .infinity, minHeight: 240)
                case .results(let repositories) where repositories.isEmpty:
                    ContentUnavailableView(
                        "Модели не найдены",
                        systemImage: "magnifyingglass",
                        description: Text("Попробуйте название модели или автора.")
                    )
                    .frame(minHeight: 240)
                case .results(let repositories):
                    Text(searchTerm.isEmpty ? "Популярные GGUF-модели" : "Результаты поиска")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 3)
                        .padding(.top, 5)
                    LazyVStack(spacing: 0) {
                        ForEach(repositories) { repository in
                            HubRepositoryCatalogRow(
                                repository: repository, library: library, device: $device,
                                client: client, visibleBadges: visibleBadges
                            )
                            if repository.id != repositories.last?.id {
                                rowDivider
                            }
                        }
                    }
                    .modifier(KonturPanel())
                case .failure(let message):
                    loadFailure(message) { retryNumber += 1 }
                        .frame(minHeight: 240)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(KonturTheme.background.ignoresSafeArea())
        .scrollBounceBehavior(.always)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HubSearchBar(
                query: $query,
                label: "Поиск модели",
                prompt: "Например, Qwen или SmolLM",
                identifier: "hubSearchInput"
            )
        }
        .modifier(KonturNavigationBar(title: "Hugging Face"))
        .onAppear { device = .current }
        .task(id: SearchRequest(term: searchTerm, retry: retryNumber)) {
            await load(term: searchTerm)
        }
    }

    private func load(term: String) async {
        phase = .loading
        do {
            if !term.isEmpty {
                try await Task.sleep(for: .milliseconds(300))
            }
            let repositories = try await client.search(term)
            try Task.checkCancellation()
            phase = .results(repositories)
        } catch {
            if !Task.isCancelled {
                phase = .failure(error.localizedDescription)
            }
        }
    }
}

private struct HubRepositoryCatalogRow: View {
    let repository: HubRepository
    @ObservedObject var library: ModelLibrary
    @Binding var device: DeviceMemoryProfile
    let client: HuggingFaceClient
    let visibleBadges: ModelBadgeOptions
    @State private var minimum = MinimumSize.pending
    @State private var metadataResult: HubFileMetadataResult?

    private enum MinimumSize {
        case pending
        case noFiles
        case file(HubFile)
        case unavailable

        var file: HubFile? {
            if case let .file(file) = self { return file }
            return nil
        }

        var isPending: Bool {
            if case .pending = self { return true }
            return false
        }
    }

    var body: some View {
        let source = minimum.file.map { HubFileMetadataSource(repository: repository, file: $0, installed: nil) }
        let request = visibleBadges.contains(.ram) ? source : nil
        let metadata = repository.supportsTextGeneration == false
            ? ModelMemoryMetadata(supportsTextGeneration: false)
            : (metadataResult?.source == source ? metadataResult?.metadata : nil)
        VStack(alignment: .leading, spacing: 6) {
            ModelRepositoryLink(name: repository.name, repositoryID: repository.id)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            NavigationLink {
                HubRepositoryView(repository: repository, library: library, device: $device, visibleBadges: visibleBadges)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(repository.author)
                            .font(.caption)
                            .foregroundStyle(KonturTheme.muted)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                repositoryCounters
                                toolBadge
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 6) {
                                repositoryCounters
                                toolBadge
                            }
                        }
                        if case .noFiles = minimum {
                            KonturBadge(text: "Нет GGUF в одном файле", icon: "doc")
                        } else {
                            ModelFootprintBadges(
                                fileBytes: minimum.file?.size,
                                metadata: metadata,
                                device: device,
                                isRepository: true,
                                visibility: visibleBadges,
                                metadataLoading: minimum.isPending || (request != nil && metadataResult?.source != request)
                            )
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KonturTheme.accent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Показать файлы модели \(repository.name)")
        }
        .padding(14)
        .task(id: repository.revision) {
            minimum = .pending
            guard repository.supportsTextGeneration != false else { return }
            do {
                let file = try await client.files(in: repository).min { $0.size < $1.size }
                try Task.checkCancellation()
                minimum = file.map(MinimumSize.file) ?? .noFiles
            } catch {
                // Open the repository to retry the request and see any network error.
                if !Task.isCancelled { minimum = .unavailable }
            }
        }
        .task(id: request) {
            guard let request, !Task.isCancelled,
                  metadataResult?.source != request || metadataResult?.metadata == nil else { return }
            metadataResult = nil
            let metadata = await request.load()
            guard !Task.isCancelled else { return }
            metadataResult = HubFileMetadataResult(source: request, metadata: metadata)
        }
    }

    @ViewBuilder
    private var toolBadge: some View {
        if visibleBadges.contains(.tools) {
            ModelToolSupportBadge(support: repository.toolSupport)
        }
    }

    private var repositoryCounters: some View {
        HStack(spacing: 6) {
            KonturBadge(text: repository.likes.formatted(), icon: "heart.fill")
            KonturBadge(text: repository.downloads.formatted(), icon: "arrow.down.to.line")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Отметок нравится \(repository.likes), скачиваний \(repository.downloads)")
    }
}

private struct HubRepositoryView: View {
    let repository: HubRepository
    @ObservedObject var library: ModelLibrary
    @Binding var device: DeviceMemoryProfile
    let visibleBadges: ModelBadgeOptions
    @State private var phase = LoadPhase<HubFile>.loading
    @State private var retryNumber = 0
    @State private var query = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    ModelRepositoryLink(name: repository.name, repositoryID: repository.id)
                        .font(.title2.weight(.bold))
                    Text(repository.author)
                        .font(.subheadline)
                        .foregroundStyle(KonturTheme.muted)
                    if visibleBadges.contains(.tools) {
                        ModelToolSupportBadge(support: repository.toolSupport)
                    }
                }
                switch phase {
                case .loading:
                    ProgressView("Загрузка списка файлов…")
                        .frame(maxWidth: .infinity, minHeight: 200)
                case .results(let files) where files.isEmpty:
                    modelUnavailable
                        .frame(minHeight: 220)
                case .results(let files):
                    fileList(filteredFiles(files))
                case .failure(let message):
                    loadFailure(message) { retryNumber += 1 }
                        .frame(minHeight: 200)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(KonturTheme.background.ignoresSafeArea())
        .scrollBounceBehavior(.always)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if case .results(let files) = phase, !files.isEmpty {
                HubSearchBar(
                    query: $query,
                    label: "Поиск файлов",
                    prompt: "Имя файла, папка или Q4_K_M",
                    identifier: "hubFileSearchInput"
                )
            }
        }
        .modifier(KonturNavigationBar(title: "Файлы модели", showsLargeTitle: false))
        .onAppear { device = .current }
        .task(id: retryNumber) {
            await loadFiles()
        }
    }

    private var modelUnavailable: some View {
        let isUnsupported = repository.supportsTextGeneration == false
        return ContentUnavailableView(
            isUnsupported ? "Модель не подходит для чата" : "Подходящих файлов нет",
            systemImage: isUnsupported ? "exclamationmark.bubble" : "doc",
            description: Text(isUnsupported
                ? "Hugging Face указывает для неё другую задачу."
                : "Для установки требуется GGUF-модель в одном файле.")
        )
    }

    @ViewBuilder
    private func fileList(_ files: [HubFile]) -> some View {
        if files.isEmpty {
            ContentUnavailableView(
                "Файлы не найдены",
                systemImage: "magnifyingglass",
                description: Text("Попробуйте другое имя файла, папку или вариант квантизации.")
            )
            .frame(minHeight: 220)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                Text("Файлы GGUF")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 0) {
                    ForEach(files) { file in
                        HubFileRow(repository: repository, file: file, library: library, device: device, visibleBadges: visibleBadges)
                        if file.id != files.last?.id {
                            rowDivider
                        }
                    }
                }
                .modifier(KonturPanel())
            }
        }
    }

    private func filteredFiles(_ files: [HubFile]) -> [HubFile] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return files }
        return files.filter { file in
            terms.allSatisfy { file.name.localizedStandardContains($0) }
        }
    }

    private func loadFiles() async {
        guard repository.supportsTextGeneration != false else {
            phase = .results([])
            return
        }
        phase = .loading
        do {
            let files = try await HuggingFaceClient().files(in: repository)
            try Task.checkCancellation()
            phase = .results(files)
        } catch {
            if !Task.isCancelled {
                phase = .failure(error.localizedDescription)
            }
        }
    }
}

private struct HubFileRow: View {
    let repository: HubRepository
    let file: HubFile
    @ObservedObject var library: ModelLibrary
    let device: DeviceMemoryProfile
    let visibleBadges: ModelBadgeOptions
    @State private var metadataResult: HubFileMetadataResult?

    var body: some View {
        let id = file.installationID(in: repository)
        let installed = library.installed.first { $0.id == id }
        let source = HubFileMetadataSource(repository: repository, file: file, installed: installed)
        let needsMetadata = !visibleBadges.intersection([.ram, .tools]).isEmpty
        let request = needsMetadata ? source : nil
        let metadata = metadataResult?.source == source ? metadataResult?.metadata : nil
        let declaredTools = installed.map { $0.toolSupport ?? .unknown } ?? repository.explicitToolSupport ?? .unknown
        let headerTools = metadata?.toolSupport ?? .unknown
        let toolSupport = headerTools == .unknown ? declaredTools : headerTools

        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(file.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KonturTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                ModelFootprintBadges(
                    fileBytes: installed?.size ?? file.size,
                    metadata: metadata,
                    device: device,
                    visibility: visibleBadges,
                    toolSupport: toolSupport,
                    metadataLoading: needsMetadata && metadataResult?.source != source
                )
                if let download = library.downloads[id] {
                    DownloadMeter(download: download)
                }
            }
            Spacer(minLength: 0)
            ModelDownloadButton(library: library, repository: repository, file: file)
        }
        .padding(14)
        .task(id: request) {
            guard let request, !Task.isCancelled,
                  metadataResult?.source != request || metadataResult?.metadata == nil else { return }
            metadataResult = nil
            let metadata = await request.load()
            guard !Task.isCancelled else { return }
            metadataResult = HubFileMetadataResult(source: request, metadata: metadata)
        }
    }
}

private struct HubFileMetadataSource: Hashable {
    let repository: HubRepository
    let file: HubFile
    let installed: InstalledModel?

    func load() async -> ModelMemoryMetadata? {
        if let installed { return await GGUFMemoryReader.shared.metadata(for: installed) }
        return await HubGGUFMetadataReader.shared.metadata(for: file, in: repository)
    }
}

private struct HubFileMetadataResult {
    let source: HubFileMetadataSource
    let metadata: ModelMemoryMetadata?
}

private struct HubSearchBar: View {
    @Binding var query: String
    let label: String
    let prompt: String
    let identifier: String
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            searchField
            if searchFocused {
                KonturIconButton(title: "Скрыть клавиатуру", icon: "keyboard.chevron.compact.down") {
                    searchFocused = false
                }
                .accessibilityIdentifier("hubDismissKeyboard")
            }
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(KonturTheme.background)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(KonturTheme.accent)
                .accessibilityHidden(true)
            TextField(label, text: $query, prompt: Text(prompt).foregroundColor(KonturTheme.muted))
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
                .accessibilityIdentifier(identifier)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(KonturTheme.muted)
                        .frame(width: 35, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Очистить поиск")
            }
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 48)
        .modifier(KonturPanel(cornerRadius: 17))
    }
}

private enum LoadPhase<Item> {
    case loading
    case results([Item])
    case failure(String)
}

private struct SearchRequest: Hashable {
    let term: String
    let retry: Int
}

private var rowDivider: some View {
    Rectangle()
        .fill(KonturTheme.line)
        .frame(height: 1)
        .padding(.horizontal, 14)
}

private func loadFailure(_ message: String, onRetry: @escaping () -> Void) -> some View {
    ContentUnavailableView {
        Label("Нет доступа к каталогу", systemImage: "wifi.exclamationmark")
    } description: {
        Text(message)
    } actions: {
        Button("Повторить", action: onRetry)
            .buttonStyle(.bordered)
            .tint(KonturTheme.accent)
    }
}
