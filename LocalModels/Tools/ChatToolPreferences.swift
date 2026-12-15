import Combine
import Foundation

enum ChatTool: String, CaseIterable, Codable, Sendable {
    case runPython = "run_python"
    case webSearch = "web_search"
    case fetchURL = "fetch_url"

    var title: String {
        switch self {
        case .runPython: "Python"
        case .webSearch: "Поиск в интернете"
        case .fetchURL: "Чтение веб-страницы"
        }
    }

    var defaultDescription: String {
        switch self {
        case .runPython:
            "Выполняет код Python на устройстве для вычислений и обработки данных. Передай данные в input или укажи имя текстового вложения из этого чата в attachment. Данные доступны скрипту как input_data. Выведи результат через print(). Доступ к сети и файлам отсутствует."
        case .webSearch:
            "Ищет актуальную информацию в интернете через Brave Search. Принимает поисковый запрос и возвращает заголовки, ссылки и короткие фрагменты результатов."
        case .fetchURL:
            "Читает текст общедоступной веб-страницы по адресу HTTPS. Возвращает заголовок, итоговый адрес и фрагмент текста страницы."
        }
    }
}

@MainActor
final class ChatToolPreferences: ObservableObject {
    static let shared = ChatToolPreferences()

    private static let enabledKey = "enabledChatTools"
    private static let descriptionsKey = "chatToolDescriptions"

    @Published private var enabled: Set<ChatTool>
    @Published private var descriptions: [String: String]
    @Published private(set) var braveAPIKey: String

    private let defaults: UserDefaults

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = Set((defaults.stringArray(forKey: Self.enabledKey) ?? []).compactMap(ChatTool.init(rawValue:)))
        descriptions = defaults.dictionary(forKey: Self.descriptionsKey) as? [String: String] ?? [:]
        braveAPIKey = (try? BraveSearchCredential.load()) ?? ""
    }

    var enabledTools: [ChatTool] {
        ChatTool.allCases.filter { enabled.contains($0) }
    }

    func isEnabled(_ tool: ChatTool) -> Bool {
        enabled.contains(tool)
    }

    func setEnabled(_ isEnabled: Bool, for tool: ChatTool) {
        if isEnabled {
            enabled.insert(tool)
        } else {
            enabled.remove(tool)
        }
        defaults.set(enabledTools.map(\.rawValue), forKey: Self.enabledKey)
    }

    func description(for tool: ChatTool) -> String {
        descriptions[tool.rawValue] ?? tool.defaultDescription
    }

    func setDescription(_ description: String, for tool: ChatTool) {
        descriptions[tool.rawValue] = description == tool.defaultDescription ? nil : description
        defaults.set(descriptions, forKey: Self.descriptionsKey)
    }

    func resetDescription(for tool: ChatTool) {
        setDescription(tool.defaultDescription, for: tool)
    }

    func setBraveAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try BraveSearchCredential.save(trimmed.isEmpty ? nil : trimmed)
        braveAPIKey = trimmed
    }
}
