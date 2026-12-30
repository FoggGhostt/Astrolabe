import Combine
import Foundation

enum ChatTool: String, CaseIterable, Codable, Sendable {
    case runPython = "run_python"
    case webSearch = "web_search"
    case fetchURL = "fetch_url"
    case latexPDF = "latex_pdf"
    case writeSkill = "write_skill"
    case writeFile = "write_file"
    case telegram

    var title: String {
        switch self {
        case .runPython: "Python"
        case .webSearch: "Поиск в интернете"
        case .fetchURL: "Чтение веб-страницы"
        case .latexPDF: "PDF из LaTeX"
        case .writeSkill: "Написание скилла"
        case .writeFile: "Запись в файл"
        case .telegram: "Telegram"
        }
    }

    var defaultDescription: String {
        switch self {
        case .runPython:
            "Выполняет код Python на устройстве для вычислений и обработки данных. Передай текст в input или укажи точное имя вложения из чата в attachment. Для текстового файла или PDF с текстовым слоем приложение прочитает сохранённый оригинал. Текст доступен скрипту как input_data. Выведи результат через print(). Доступ к сети и файлам устройства отсутствует."
        case .webSearch:
            "Ищет в Google и возвращает заголовки, ссылки и фрагменты результатов. Используй для актуальной информации и явных просьб поискать. Передай в query короткий поисковый запрос по теме."
        case .fetchURL:
            "Читает общедоступную HTTPS-страницу, находит нужные разделы и при необходимости переходит по найденным на странице ссылкам для ответа на запрос."
        case .latexPDF:
            "Собирает PDF из вставленного LaTeX или файла .tex и его ресурсов на iPhone. Используй, когда пользователь просит создать PDF. Для готового вложения укажи его точное имя в main_file. Для готового LaTeX в UTF-8 передай source. Если документ нужно написать по запросу, укажи null для source и main_file. Движок по умолчанию — pdfLaTeX; передавай engine: null, если пользователь явно не указал движок."
        case .writeSkill:
            "Создаёт локальный скилл по запросу пользователя и сохраняет его в библиотеке скиллов. Передай уникальное имя name без @, название title, краткое описание description и инструкции для модели в instructions."
        case .writeFile:
            "По просьбе пользователя сохрани готовый текст в папке Astrolabe на iPhone. Передай имя файла с расширением без пути в name и полный текст без обрамления в content. Для нового файла выбери action: create. Для дополнения указанного пользователем файла выбери action: append и передай только добавляемый текст, включая нужные переносы строк."
        case .telegram:
            "Взаимодействие с Telegram"
        }
    }
}

@MainActor
final class ChatToolPreferences: ObservableObject {
    static let shared = ChatToolPreferences()

    private static let enabledKey = "enabledChatTools"
    private static let descriptionsKey = "chatToolDescriptions"
    private static let telegramConfirmationKey = "telegram.confirmBeforeSending"

    @Published private var enabled: Set<ChatTool>
    @Published private var descriptions: [String: String]
    @Published var confirmTelegramSend: Bool {
        didSet { defaults.set(confirmTelegramSend, forKey: Self.telegramConfirmationKey) }
    }

    private let defaults: UserDefaults

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        confirmTelegramSend = defaults.object(forKey: Self.telegramConfirmationKey) as? Bool ?? true
        enabled = Set((defaults.stringArray(forKey: Self.enabledKey) ?? []).compactMap(ChatTool.init(rawValue:)))
        descriptions = defaults.dictionary(forKey: Self.descriptionsKey) as? [String: String] ?? [:]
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
}
