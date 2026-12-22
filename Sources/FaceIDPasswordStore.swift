import Foundation
import LocalAuthentication
import Security

/// Fill Password protocol (\`fp,<base64-utf8>\`): the host types the password and never
/// presses Return; line breaks are removed here too, before it is sent.
enum FillPasswordProtocol {
    /// The password without \`\r\`/\`\n\`.
    static func stripLineBreaks(_ password: String) -> String {
        String(password.unicodeScalars.filter { $0 != "\r" && $0 != "\n" }.map(Character.init))
    }

    /// Standard base64 of the UTF-8 password, line breaks removed.
    static func encode(_ password: String) -> String {
        Data(stripLineBreaks(password).utf8).base64EncodedString()
    }

    /// The WebSocket message, or nil if nothing is left to type.
    static func message(_ password: String) -> String? {
        let clean = stripLineBreaks(password)
        guard !clean.isEmpty else { return nil }
        return "fp," + Data(clean.utf8).base64EncodedString()
    }
}

/// Per-host Mac login passwords in the iOS Keychain, readable only after Face ID /
/// Touch ID with the currently enrolled biometrics (\`.biometryCurrentSet\`). Never in
/// UserDefaults or plaintext. A separate non-secret flag records *whether* a password
/// is saved, so the UI can ask without popping Face ID.
enum FaceIDPasswordStore {
    private static let service = "com.davidhope.voxlpocket.mac-login"
    private static let flagPrefix = "fillPassword.saved."

    enum StoreError: LocalizedError {
        case biometryUnavailable
        case cancelled
        case keychain(OSStatus)
        var errorDescription: String? {
            switch self {
            case .biometryUnavailable: return "Face ID isn't available. Set a device passcode and enrol Face ID."
            case .cancelled: return "Face ID was cancelled."
            case .keychain(let s): return "Keychain error \(s)."
            }
        }
    }

    private static func baseQuery(_ host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: host]
    }

    /// Whether a Mac password is saved for \`host\`. Never shows Face ID.
    static func hasPassword(for host: String) -> Bool {
        UserDefaults.standard.bool(forKey: flagPrefix + host)
    }

    /// Saves (or replaces) the Mac password for \`host\`, gated by the current biometrics.
    static func save(_ password: String, for host: String) throws {
        var err: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, &err) else {
            throw StoreError.biometryUnavailable
        }
        SecItemDelete(baseQuery(host) as CFDictionary)
        var q = baseQuery(host)
        q[kSecValueData as String] = Data(password.utf8)
        q[kSecAttrAccessControl as String] = access
        let st = SecItemAdd(q as CFDictionary, nil)
        guard st == errSecSuccess else {
            UserDefaults.standard.removeObject(forKey: flagPrefix + host)
            throw StoreError.keychain(st)
        }
        UserDefaults.standard.set(true, forKey: flagPrefix + host)
    }

    /// Reads the saved password after Face ID. \`done\` runs on the main queue.
    static func read(for host: String, reason: String, done: @escaping (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let ctx = LAContext()
            ctx.localizedReason = reason
            var q = baseQuery(host)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            q[kSecUseAuthenticationContext as String] = ctx
            var out: CFTypeRef?
            let st = SecItemCopyMatching(q as CFDictionary, &out)
            let result: Result<String, Error>
            switch st {
            case errSecSuccess:
                if let d = out as? Data, let s = String(data: d, encoding: .utf8) { result = .success(s) }
                else { result = .failure(StoreError.keychain(errSecDecode)) }
            case errSecItemNotFound:
                UserDefaults.standard.removeObject(forKey: flagPrefix + host)
                result = .failure(StoreError.keychain(st))
            case errSecUserCanceled, errSecAuthFailed:
                result = .failure(StoreError.cancelled)
            default:
                result = .failure(StoreError.keychain(st))
            }
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Deletes the saved password (no Face ID needed to delete).
    static func delete(for host: String) {
        SecItemDelete(baseQuery(host) as CFDictionary)
        UserDefaults.standard.removeObject(forKey: flagPrefix + host)
    }
}
