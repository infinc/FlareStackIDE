import Foundation
import Security
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

enum DBSecret: Equatable {
    case found(String)
    case missing
    case denied(String)
}

enum DBKeychain {
    static var copy: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemCopyMatching
    static var add: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
    static var remove: (CFDictionary) -> OSStatus = SecItemDelete

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "\(appName).database-client", kSecAttrAccount as String: id.uuidString]
    }

    private static func reason(_ status: OSStatus) -> String { SecCopyErrorMessageString(status, nil) as String? ?? "\(status)" }

    static func password(_ id: UUID) -> DBSecret {
        var search = query(id)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = copy(search as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess else { return .denied(reason(status)) }
        guard let data = item as? Data, let text = String(data: data, encoding: .utf8) else { return .denied("保存された値を読めません") }
        return .found(text)
    }

    static func save(_ password: String, for id: UUID) throws {
        let gone = remove(query(id) as CFDictionary)
        guard gone == errSecSuccess || gone == errSecItemNotFound else { throw DBFailure.local("キーチェーンに保存できませんでした: \(reason(gone))") }
        var item = query(id)
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let status = add(item as CFDictionary)
        guard status == errSecSuccess else { throw DBFailure.local("キーチェーンに保存できませんでした: \(reason(status))") }
    }

    static func delete(_ id: UUID) throws {
        let status = remove(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw DBFailure.local("キーチェーンから削除できませんでした: \(reason(status))") }
    }
}
