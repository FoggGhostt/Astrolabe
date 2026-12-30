import Foundation
import TDLibFramework

@MainActor
final class TelegramClient {
    private static let receiver = DispatchQueue(label: "dev.kontur.telegram.receive", qos: .utility)
    private let id: Int32
    private var requests: [String: CheckedContinuation<Data, Error>] = [:]
    private var sendResults: [Int64: Result<Int64, Error>] = [:]
    private var pendingSends: [Int64: CheckedContinuation<Int64, Error>] = [:]
    private var closed = false
    var onUpdate: ((TelegramJSON) -> Void)?

    init() {
        _ = td_execute(#"{"@type":"setLogVerbosityLevel","new_verbosity_level":0}"#)
        id = td_create_client_id()
        // TDLib has a single receiver. Copy the data before calling td_receive again.
        receiveNext()
    }

    private func receiveNext() {
        Self.receiver.async { [weak self] in
            while let payload = td_receive(1) {
                let data = Data(bytes: payload, count: strlen(payload))
                Task { @MainActor in
                    if let self, !self.receive(data) { self.receiveNext() }
                }
                return
            }
            Task { @MainActor in self?.receiveNext() }
        }
    }

    func request(_ method: String, _ arguments: TelegramJSON = [:]) async throws -> TelegramJSON {
        try Task.checkCancellation()
        guard !closed else { throw TelegramError("Сеанс Telegram завершён.") }
        let token = UUID().uuidString
        var body = arguments
        body["@type"] = method
        body["@extra"] = token
        let data = try JSONSerialization.data(withJSONObject: body)
        let json = String(decoding: data, as: UTF8.self)
        let timeout = Task { [weak self] in
            try await Task.sleep(for: .seconds(35))
            self?.requests.removeValue(forKey: token)?.resume(throwing: TelegramError("Telegram не ответил вовремя."))
        }
        defer { timeout.cancel() }
        let response: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                requests[token] = continuation
                td_send(id, json)
            }
        } onCancel: {
            Task { @MainActor in
                self.requests.removeValue(forKey: token)?.resume(throwing: CancellationError())
            }
        }
        guard let object = try JSONSerialization.jsonObject(with: response) as? TelegramJSON else {
            throw TelegramError("Некорректный ответ Telegram.")
        }
        return object
    }

    func sendText(chatID: Int64, text: TelegramFormattedText, replyTo: TelegramMessagePreview? = nil,
                  topic: TelegramMessagePreview.Topic? = nil) async throws {
        var arguments: TelegramJSON = [
            "chat_id": chatID,
            "input_message_content": [
                "@type": "inputMessageText",
                "text": text.json,
                "clear_draft": false
            ] as TelegramJSON
        ]
        if let topic { arguments["topic_id"] = topic.json }
        if let replyTo {
            guard replyTo.chatID == chatID else { throw TelegramError("Сообщение из другого чата.") }
            arguments["reply_to"] = [
                "@type": "inputMessageReplyToMessage", "message_id": replyTo.id,
                "checklist_task_id": 0, "poll_option_id": ""
            ] as TelegramJSON
        }
        let response = try await request("sendMessage", arguments)
        let state = response.object("sending_state")
        if state.type == "messageSendingStateFailed" {
            let error = state.object("error")
            throw TelegramError(code: error.integer("code"), message: error.string("message"))
        }
        let repliedID: Int64
        if state.type == "messageSendingStatePending" {
            repliedID = try await sendConfirmation(for: response.id())
        } else {
            repliedID = response.object("reply_to").id("message_id")
        }
        if let replyTo, repliedID != replyTo.id {
            throw TelegramError("Сообщение отправлено, но Telegram не подтвердил привязку ответа. Проверьте чат.")
        }
    }

    private func sendConfirmation(for messageID: Int64) async throws -> Int64 {
        if let result = sendResults.removeValue(forKey: messageID) {
            return try result.get()
        }
        let timeout = Task { [weak self] in
            try await Task.sleep(for: .seconds(45))
            self?.pendingSends.removeValue(forKey: messageID)?.resume(
                throwing: TelegramError("Статус отправки неизвестен. Проверьте чат в Telegram.")
            )
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingSends[messageID] = continuation
        }
    }

    private func receive(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? TelegramJSON,
              json.integer("@client_id") == Int(id) else { return false }
        if let request = requests.removeValue(forKey: json.string("@extra")) {
            if json.type == "error" {
                request.resume(throwing: TelegramError(code: json.integer("code"), message: json.string("message")))
            } else {
                request.resume(returning: data)
            }
        } else if json.type == "updateMessageSendSucceeded" || json.type == "updateMessageSendFailed" {
            let messageID = json.id("old_message_id")
            let error = json.object("error")
            let replyID = json.object("message").object("reply_to").id("message_id")
            let result: Result<Int64, Error> = json.type == "updateMessageSendSucceeded"
                ? .success(replyID) : .failure(TelegramError(code: error.integer("code"), message: error.string("message")))
            if let send = pendingSends.removeValue(forKey: messageID) {
                send.resume(with: result)
            } else {
                // Acknowledgement can arrive before the sendMessage response is processed.
                if sendResults.count >= 32 { sendResults.removeAll() }
                sendResults[messageID] = result
            }
        } else if ["updateAuthorizationState", "updateChatFolders", "updateNewChat", "updateChatPosition",
                   "updateChatLastMessage", "updateChatDraftMessage", "updateChatTitle",
                   "updateChatPhoto", "updateMessageContent"].contains(json.type) {
            onUpdate?(json)
        }
        if json.object("authorization_state").type == "authorizationStateClosed" {
            closed = true
            let error = TelegramError("Сеанс Telegram завершён.")
            for request in requests.values { request.resume(throwing: error) }
            for send in pendingSends.values { send.resume(throwing: error) }
            requests.removeAll()
            pendingSends.removeAll()
        }
        return closed
    }
}
