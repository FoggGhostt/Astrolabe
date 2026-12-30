import Foundation
import Security

struct TelegramCredentials: Codable {
    let apiID: Int32
    let apiHash: String
    let databaseKey: Data

    private static let query: [String: String] = [
        kSecClass as String: kSecClassGenericPassword as String,
        kSecAttrService as String: "dev.kontur.localmodels.telegram",
        kSecAttrAccount as String: "credentials"
    ]

    static func load() throws -> Self? {
        var request: [String: Any] = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw TelegramError("Разблокируйте iPhone для доступа к сеансу Telegram.")
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func save(apiID: String, apiHash: String) throws -> Self {
        guard let id = Int32(apiID.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 else {
            throw TelegramError("Укажите числовой API ID.")
        }
        let hash = apiHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hash.count == 32, hash.allSatisfy(\.isHexDigit) else {
            throw TelegramError("Проверьте API Hash. В нём должно быть 32 символа.")
        }
        var key: Data
        if let existing = try load() {
            key = existing.databaseKey
        } else {
            key = Data(count: 32)
            let status = key.withUnsafeMutableBytes { bytes in
                SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
            }
            guard status == errSecSuccess else { throw TelegramError("Не удалось создать ключ сеанса.") }
        }
        let credentials = Self(apiID: id, apiHash: hash, databaseKey: key)
        let data = try JSONEncoder().encode(credentials)
        var item: [String: Any] = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw TelegramError("Не удалось сохранить настройки Telegram.") }
        return credentials
    }
}
