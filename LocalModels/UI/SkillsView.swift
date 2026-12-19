import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SkillsView: View {
    @ObservedObject var library: SkillLibrary
    let initialSkillName: String?

    init(library: SkillLibrary, initialSkillName: String? = nil) {
        self.library = library
        self.initialSkillName = initialSkillName
    }

    var body: some View {
        Group {
            if let initialSkillName {
                SkillDetailView(library: library, skillName: initialSkillName)
            } else {
                SkillsLibraryView(library: library)
            }
        }
        .foregroundStyle(KonturTheme.text)
        .tint(KonturTheme.accent)
    }
}

private struct SkillsLibraryView: View {
    @ObservedObject var library: SkillLibrary
    @State private var query = ""
    @State private var editor: SkillEditorRoute?
    @State private var pendingDeletion: ChatSkill?
    @State private var exporting: SkillExportFile?
    @State private var importPresented = false
    @State private var isImporting = false
    @State private var errorMessage: String?

    private var filteredSkills: [ChatSkill] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return library.skills }
        return library.skills.filter { skill in
            skill.title.localizedCaseInsensitiveContains(query) || skill.mention.localizedCaseInsensitiveContains(query) ||
            skill.description.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let loadError = library.loadErrorMessage {
                    Text(loadError)
                        .font(.subheadline)
                        .foregroundStyle(KonturTheme.muted)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(KonturPanel())
                } else if library.skills.isEmpty {
                    emptyLibrary
                } else {
                    searchBar
                    if filteredSkills.isEmpty {
                        Text("Скиллы не найдены")
                            .font(.subheadline)
                            .foregroundStyle(KonturTheme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .modifier(KonturPanel())
                    } else {
                        ForEach(filteredSkills) { skill in
                            NavigationLink {
                                SkillDetailView(library: library, skillName: skill.name)
                            } label: {
                                skillRow(skill)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("skill-\(skill.name)")
                            .contextMenu {
                                Button("Экспортировать SKILL.md", systemImage: "square.and.arrow.up") {
                                    prepareExport(skill)
                                }
                                Button("Изменить", systemImage: "square.and.pencil") {
                                    editor = .edit(skill)
                                }
                                Button("Удалить скилл", systemImage: "trash", role: .destructive) {
                                    pendingDeletion = skill
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(KonturTheme.background.ignoresSafeArea())
        .modifier(KonturNavigationBar(title: "Скиллы"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Создать скилл", systemImage: "square.and.pencil", action: createSkill)
                    Button("Импорт SKILL.md", systemImage: "doc", action: importSkill)
                } label: {
                    Label("Добавить скилл", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .disabled(library.loadErrorMessage != nil || isImporting)
                .accessibilityIdentifier("addSkill")
            }
        }
        .navigationDestination(item: $editor) { route in
            SkillEditorView(library: library, route: route) { _ in }
        }
        .fileImporter(isPresented: $importPresented, allowedContentTypes: [.skillMarkdown, .plainText]) { result in
            switch result {
            case .success(let url):
                readImport(url)
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .overlay {
            if isImporting {
                ProgressView("Чтение SKILL.md…")
                    .padding(16)
                    .modifier(KonturPanel(cornerRadius: 14))
                    .allowsHitTesting(false)
            }
        }
        .confirmationDialog("Удалить скилл?", isPresented: deletionPresented, titleVisibility: .visible,
                            presenting: pendingDeletion) { skill in
            Button("Удалить скилл", role: .destructive) { delete(skill) }
        } message: { skill in
            Text("\(skill.title) (\(skill.mention))")
        }
        .modifier(SkillExportPresentation(file: $exporting, errorMessage: $errorMessage))
        .skillErrorAlert($errorMessage)
    }

    private var emptyLibrary: some View {
        VStack(alignment: .leading, spacing: 12) {
            SkillGlyph(size: 40)
            Text("Скиллов пока нет")
                .font(.title3.weight(.semibold))
            Text("Создайте инструкцию для модели и вызывайте её в чате через @.")
                .font(.subheadline)
                .foregroundStyle(KonturTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: createSkill) {
                Label("Создать скилл", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KonturTheme.accentInk)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .padding(.horizontal, 14)
                    .background(KonturTheme.accent, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("createSkill")
            Button(action: importSkill) {
                Label("Импортировать SKILL.md", systemImage: "doc")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KonturTheme.accent)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("importSkill")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(KonturPanel())
        .disabled(isImporting)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(KonturTheme.muted)
                .accessibilityHidden(true)
            TextField("Поиск скиллов", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("searchSkills")
            if !query.isEmpty {
                Button("Очистить поиск", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(KonturTheme.muted)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .modifier(KonturPanel(cornerRadius: 13))
    }

    private func skillRow(_ skill: ChatSkill) -> some View {
        HStack(alignment: .top, spacing: 10) {
            SkillGlyph()
            VStack(alignment: .leading, spacing: 3) {
                Text(skill.title)
                    .font(.headline)
                    .foregroundStyle(KonturTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(skill.mention)
                    .font(.caption.monospaced())
                    .foregroundStyle(KonturTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(skill.description)
                    .font(.footnote)
                    .foregroundStyle(KonturTheme.muted)
                    .lineLimit(2)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(KonturTheme.muted)
                .padding(.top, 4)
                .accessibilityHidden(true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .modifier(KonturPanel())
        .contentShape(Rectangle())
    }

    private var deletionPresented: Binding<Bool> {
        Binding { pendingDeletion != nil } set: { if !$0 { pendingDeletion = nil } }
    }

    private func createSkill() {
        editor = .create()
    }

    private func importSkill() {
        importPresented = true
    }

    private func readImport(_ url: URL) {
        guard !isImporting else { return }
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let skill = try await Task.detached(priority: .userInitiated) { try SkillDocument.read(from: url) }.value
                editor = .create(skill, importedFilename: url.lastPathComponent)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func prepareExport(_ skill: ChatSkill) {
        guard exporting == nil else { return }
        do { exporting = try SkillExportFile.make(skill) }
        catch { errorMessage = error.localizedDescription }
    }

    private func delete(_ skill: ChatSkill) {
        do { try library.remove(name: skill.name) }
        catch { errorMessage = error.localizedDescription }
    }
}

private struct SkillDetailView: View {
    @ObservedObject var library: SkillLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var editor: SkillEditorRoute?
    @State private var pendingDeletion: ChatSkill?
    @State private var exporting: SkillExportFile?
    @State private var errorMessage: String?

    init(library: SkillLibrary, skillName: String) {
        self.library = library
        _name = State(initialValue: ChatSkill.normalizedName(skillName))
    }

    private var skill: ChatSkill? { library.skill(named: name) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let skill {
                    metadata(skill)
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Инструкция")
                            .font(.headline)
                            .padding(.horizontal, 3)
                            .accessibilityAddTraits(.isHeader)
                        ChatMarkdownView(text: skill.instructions)
                            .padding(14)
                            .modifier(KonturPanel())
                    }
                    VStack(spacing: 12) {
                        Button {
                            prepareExport(skill)
                        } label: {
                            actionRow("Экспортировать SKILL.md", icon: "square.and.arrow.up", color: KonturTheme.accent, showsChevron: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("exportSkill")
                        Button(role: .destructive) {
                            pendingDeletion = skill
                        } label: {
                            actionRow("Удалить скилл", icon: "trash", color: .red)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("deleteSkill")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        SkillGlyph(size: 40)
                        Text("Скилл недоступен")
                            .font(.title3.weight(.semibold))
                        Text(library.loadErrorMessage ?? "Скилл @\(name) был удалён или переименован.")
                            .font(.subheadline)
                            .foregroundStyle(KonturTheme.muted)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(KonturPanel())
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(KonturTheme.background.ignoresSafeArea())
        .modifier(KonturNavigationBar(title: skill?.title ?? "Скилл"))
        .toolbar {
            if let skill {
                ToolbarItem(placement: .primaryAction) {
                    Button("Изменить") { editor = .edit(skill) }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("editSkill")
                }
            }
        }
        .navigationDestination(item: $editor) { route in
            SkillEditorView(library: library, route: route) { saved in
                name = saved.name
            }
        }
        .confirmationDialog("Удалить скилл?", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: pendingDeletion) { skill in
            Button("Удалить скилл", role: .destructive) {
                do {
                    try library.remove(name: skill.name)
                    dismiss()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        } message: { skill in
            Text("\(skill.title) (\(skill.mention))")
        }
        .modifier(SkillExportPresentation(file: $exporting, errorMessage: $errorMessage))
        .skillErrorAlert($errorMessage)
    }

    private func metadata(_ skill: ChatSkill) -> some View {
        HStack(alignment: .top, spacing: 10) {
            SkillGlyph()
            VStack(alignment: .leading, spacing: 7) {
                Text(skill.mention)
                    .font(.subheadline.weight(.semibold).monospaced())
                    .foregroundStyle(KonturTheme.accent)
                    .textSelection(.enabled)
                Text(skill.description)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(KonturPanel())
    }

    private func actionRow(_ title: String, icon: String, color: Color, showsChevron: Bool = false) -> some View {
        HStack(spacing: 10) {
            Label(title, systemImage: icon)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KonturTheme.muted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .modifier(KonturPanel(cornerRadius: 14))
        .contentShape(Rectangle())
    }

    private func prepareExport(_ skill: ChatSkill) {
        guard exporting == nil else { return }
        do { exporting = try SkillExportFile.make(skill) }
        catch { errorMessage = error.localizedDescription }
    }
}

private struct SkillGlyph: View {
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: "doc.text")
            .font(.system(size: size > 34 ? 22 : 18, weight: .semibold))
            .foregroundStyle(KonturTheme.accent)
            .frame(width: size, height: size)
            .background(KonturTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

private struct SkillEditorRoute: Identifiable, Hashable {
    let id = UUID()
    let draft: ChatSkill
    let originalName: String?
    let importedFilename: String?

    static func create(_ draft: ChatSkill = ChatSkill(name: "", title: "", description: "", instructions: ""),
                       importedFilename: String? = nil) -> Self {
        Self(draft: draft, originalName: nil, importedFilename: importedFilename)
    }

    static func edit(_ skill: ChatSkill) -> Self {
        Self(draft: skill, originalName: skill.name, importedFilename: nil)
    }

    var title: String {
        if importedFilename != nil { return "Импорт скилла" }
        return originalName == nil ? "Новый скилл" : "Изменить скилл"
    }
}

private struct SkillEditorView: View {
    @ObservedObject var library: SkillLibrary
    @Environment(\.dismiss) private var dismiss
    let route: SkillEditorRoute
    let onSave: (ChatSkill) -> Void
    @State private var draft: ChatSkill
    @State private var errorMessage: String?

    init(library: SkillLibrary, route: SkillEditorRoute, onSave: @escaping (ChatSkill) -> Void) {
        self.library = library
        self.route = route
        self.onSave = onSave
        _draft = State(initialValue: route.draft)
    }

    private var canSave: Bool {
        [draft.name, draft.title, draft.description, draft.instructions].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let filename = route.importedFilename { importedFile(filename) }
                field("Название") {
                    TextField("Например, Проверка кода", text: $draft.title)
                        .accessibilityIdentifier("skillTitle")
                }
                field("Команда для чата") {
                    HStack(spacing: 0) {
                        Text("@")
                            .foregroundStyle(KonturTheme.muted)
                        TextField("code-review", text: $draft.name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("skillName")
                    }
                    .font(.body.monospaced())
                }
                if !draft.name.isEmpty, !ChatSkill.isValidName(ChatSkill.normalizedName(draft.name)) {
                    Text("Латинские буквы, цифры и дефисы между словами, до 64 символов.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                field("Описание") {
                    TextField("Когда использовать этот скилл?", text: $draft.description, axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("skillDescription")
                }
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Инструкция")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Text("Markdown")
                            .font(.caption)
                            .foregroundStyle(KonturTheme.muted)
                    }
                    .padding(.horizontal, 3)
                    ZStack(alignment: .topLeading) {
                        if draft.instructions.isEmpty {
                            Text("Опишите действия модели…")
                                .font(.subheadline.monospaced())
                                .foregroundStyle(KonturTheme.muted)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 18)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $draft.instructions)
                            .font(.subheadline.monospaced())
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .frame(minHeight: 230)
                            .accessibilityLabel("Инструкция в формате Markdown")
                            .accessibilityIdentifier("skillInstructions")
                    }
                    .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(KonturTheme.line).allowsHitTesting(false) }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(KonturTheme.background.ignoresSafeArea())
        .modifier(KonturNavigationBar(title: route.title))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(route.importedFilename == nil ? "Сохранить" : "Импорт", action: save)
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                    .accessibilityIdentifier("saveSkill")
            }
        }
        .skillErrorAlert($errorMessage)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 3)
                .accessibilityAddTraits(.isHeader)
            content()
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .modifier(KonturPanel(cornerRadius: 14))
        }
    }

    private func importedFile(_ filename: String) -> some View {
        HStack(spacing: 10) {
            SkillGlyph()
            VStack(alignment: .leading, spacing: 3) {
                Text(filename)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Метаданные прочитаны")
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
            }
            Spacer(minLength: 0)
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(KonturTheme.green)
                .accessibilityHidden(true)
        }
        .padding(10)
        .modifier(KonturPanel(cornerRadius: 14))
    }

    private func save() {
        do {
            let saved = try route.originalName.map { try library.update(draft, replacing: $0) } ?? library.create(draft)
            onSave(saved)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private extension UTType {
    static var skillMarkdown: UTType { UTType(filenameExtension: "md") ?? .plainText }
}

private struct SkillExportFile: Identifiable {
    let url: URL
    var id: URL { url }

    static func make(_ skill: ChatSkill) throws -> Self {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "AstrolabeSkillExports", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            let data = try SkillDocument.encode(skill)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "SKILL.md")
            try data.write(to: url, options: .atomic)
            return Self(url: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func discard() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

private struct SkillExportPresentation: ViewModifier {
    @Binding var file: SkillExportFile?
    @Binding var errorMessage: String?
    @State private var presentedFile: SkillExportFile?
    @State private var didExport = false

    func body(content: Content) -> some View {
        content
            .onChange(of: file?.id) { _, _ in
                if let file { presentedFile = file }
            }
            .sheet(item: $file, onDismiss: clearFile) { file in
                SkillShareSheet(file: file.url) { completed, error in
                    if let error { errorMessage = error.localizedDescription }
                    if completed { didExport = true }
                    self.file = nil
                }
                .onAppear { presentedFile = file }
                .presentationDetents([.medium, .large])
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if didExport {
                    Label("Экспорт SKILL.md завершён", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(KonturTheme.green)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(KonturPanel(cornerRadius: 14))
                        .padding(.horizontal, 18)
                        .padding(.bottom, 8)
                        .accessibilityIdentifier("skillExportCompleted")
                        .task {
                            do {
                                try await Task.sleep(for: .seconds(2.5))
                                didExport = false
                            } catch { }
                        }
                }
            }
    }

    private func clearFile() {
        presentedFile?.discard()
        presentedFile = nil
    }
}

private struct SkillShareSheet: UIViewControllerRepresentable {
    let file: URL
    let completion: @MainActor (Bool, Error?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, error in
            Task { @MainActor in completion(completed, error) }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private extension View {
    func skillErrorAlert(_ error: Binding<String?>) -> some View {
        alert("Операция со скиллом не выполнена", isPresented: Binding(
            get: { error.wrappedValue != nil },
            set: { if !$0 { error.wrappedValue = nil } }
        )) {
            Button("Закрыть", role: .cancel) { error.wrappedValue = nil }
        } message: {
            Text(error.wrappedValue ?? "")
        }
    }
}
