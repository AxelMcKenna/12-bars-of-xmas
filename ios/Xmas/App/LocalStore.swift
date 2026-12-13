import Foundation
import Security

enum LocalStore {
    static let account = "nz.xmascrawl.supabase.session"

    static func readSession() -> Session? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? Backend.decoder().decode(Session.self, from: data)
    }

    static func save(_ session: Session?) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: account]
        guard let session else { SecItemDelete(query as CFDictionary); return }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(session)
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String:data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw CrawlError(status: 500, message: "Couldn’t save your sign-in securely.") }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(insert as CFDictionary,nil) == errSecSuccess else {
            throw CrawlError(status: 500, message: "Couldn’t save your sign-in securely.")
        }
    }

    private static func directory(user: String) throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var url = root.appendingPathComponent("CrawlCache").appendingPathComponent(user)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try url.setResourceValues(options)
        return url
    }

    static func put<Value: Encodable>(_ value: Value, user: String, slug: String, kind: String) throws {
        let path = try directory(user: user).appendingPathComponent("\(slug)-\(kind).json")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: path, options: [.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }

    static func get<Value: Decodable>(_ type: Value.Type, user: String, slug: String, kind: String) -> Value? {
        guard let path = try? directory(user: user).appendingPathComponent("\(slug)-\(kind).json"),
              let data = try? Data(contentsOf: path) else { return nil }
        return try? Backend.decoder().decode(type, from: data)
    }

    static func clear(user: String) {
        if let path = try? directory(user: user) { try? FileManager.default.removeItem(at: path) }
    }
}
