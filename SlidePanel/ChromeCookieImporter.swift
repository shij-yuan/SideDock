import Foundation
import Security
import SQLite3
import WebKit
import CryptoKit

final class ChromeCookieImporter {
    static let shared = ChromeCookieImporter()

    private let chromeRoot = NSHomeDirectory() + "/Library/Application Support/Google/Chrome"

    enum ImportError: LocalizedError {
        case chromeNotInstalled
        case keychainDenied
        case databaseOpenFailed
        case decryptionFailed

        var errorDescription: String? {
            switch self {
            case .chromeNotInstalled:
                return "Chrome profile or cookie database not found."
            case .keychainDenied:
                return "Keychain access was denied for Chrome Safe Storage. Allow SideDock in the macOS prompt or in Keychain Access, then try again."
            case .databaseOpenFailed:
                return "Cannot open Chrome cookie database."
            case .decryptionFailed:
                return "Failed to decrypt cookie value."
            }
        }
    }

    // MARK: - Public

    func importAllCookies(into cookieStore: WKHTTPCookieStore, completion: @escaping (Result<Int, Error>) -> Void) {
        let requestKeychainAccess = { [weak self] in
            guard let self else { return }

            do {
                let keys = try self.deriveEncryptionKeys()
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let dbPaths = try self.cookieDatabasePaths()
                        var dedup: [String: HTTPCookie] = [:]

                        for dbPath in dbPaths {
                            let rawCookies = try self.readCookies(fromDatabaseAt: dbPath)
                            for raw in rawCookies {
                                guard let cookie = self.buildHTTPCookie(from: raw, keys: keys) else { continue }
                                dedup[self.cookieIdentifier(cookie)] = cookie
                            }
                        }

                        let cookies = Array(dedup.values)
                        DispatchQueue.main.async {
                            let group = DispatchGroup()
                            for cookie in cookies {
                                group.enter()
                                cookieStore.setCookie(cookie) { group.leave() }
                            }
                            group.notify(queue: .main) {
                                completion(.success(cookies.count))
                            }
                        }
                    } catch {
                        DispatchQueue.main.async { completion(.failure(error)) }
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }

        if Thread.isMainThread {
            requestKeychainAccess()
        } else {
            DispatchQueue.main.async(execute: requestKeychainAccess)
        }
    }

    // MARK: - Profile Discovery

    private func cookieDatabasePaths() throws -> [String] {
        guard FileManager.default.fileExists(atPath: chromeRoot) else { throw ImportError.chromeNotInstalled }

        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: chromeRoot, isDirectory: true)
        let entries = (try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var profiles = entries
            .filter { url in
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
                let name = url.lastPathComponent
                return name == "Default" || name.hasPrefix("Profile ")
            }
            .map(\.lastPathComponent)
            .sorted()

        if let preferred = preferredProfileName(),
           let idx = profiles.firstIndex(of: preferred) {
            let p = profiles.remove(at: idx)
            profiles.insert(p, at: 0)
        }

        var paths: [String] = []
        var seen = Set<String>()
        for profile in profiles {
            let path = chromeRoot + "/\(profile)/Cookies"
            if !seen.contains(path), fm.fileExists(atPath: path) {
                paths.append(path)
                seen.insert(path)
            }
        }

        if paths.isEmpty { throw ImportError.chromeNotInstalled }
        return paths
    }

    private func preferredProfileName() -> String? {
        let localStatePath = chromeRoot + "/Local State"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: localStatePath)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = obj["profile"] as? [String: Any],
              let lastUsed = profile["last_used"] as? String,
              !lastUsed.isEmpty
        else { return nil }
        return lastUsed
    }

    // MARK: - Keychain

    private func deriveEncryptionKeys() throws -> [Data] {
        let passwordDataList = keychainPasswordData()
        guard !passwordDataList.isEmpty else { throw ImportError.keychainDenied }

        let iterationCandidates = [1003, 10000, 1]
        let keyLengthCandidates = [16, 32]
        var keys: [Data] = []
        var seen = Set<String>()

        for passwordData in passwordDataList {
            for iterations in iterationCandidates {
                for keyLength in keyLengthCandidates {
                    guard let key = deriveEncryptionKey(
                        passwordData: passwordData,
                        iterations: iterations,
                        keyLength: keyLength
                    ) else { continue }
                    let id = key.base64EncodedString()
                    if !seen.contains(id) {
                        seen.insert(id)
                        keys.append(key)
                    }
                }
            }
        }
        guard !keys.isEmpty else { throw ImportError.decryptionFailed }
        return keys
    }

    private func keychainPasswordData() -> [Data] {
        var values: [Data] = []
        var seen = Set<String>()

        // Most common Chrome keychain entries.
        let exactChrome = queryKeychainData(service: "Chrome Safe Storage", account: "Chrome", matchAll: false)
        let allChrome = queryKeychainData(service: "Chrome Safe Storage", account: nil, matchAll: true)
        let chromium = queryKeychainData(service: "Chromium Safe Storage", account: nil, matchAll: true)

        for data in exactChrome + allChrome + chromium {
            guard !data.isEmpty else { continue }
            let id = data.base64EncodedString()
            if !seen.contains(id) {
                seen.insert(id)
                values.append(data)
            }
        }
        return values
    }

    private func queryKeychainData(service: String, account: String?, matchAll: Bool) -> [Data] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: matchAll ? kSecMatchLimitAll : kSecMatchLimitOne,
        ]
        if let account = account {
            query[kSecAttrAccount as String] = account
        }

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return [] }

        if let data = result as? Data {
            return [data]
        }
        if let arr = result as? [Data] {
            return arr
        }
        if let arr = result as? [Any] {
            return arr.compactMap { $0 as? Data }
        }
        return []
    }

    private func deriveEncryptionKey(passwordData: Data, iterations: Int, keyLength: Int) -> Data? {
        let passwordBytes = [UInt8](passwordData)
        let salt = Array("saltysalt".utf8)

        var derivedKey = [UInt8](repeating: 0, count: keyLength)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            passwordBytes, passwordBytes.count,
            salt, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
            UInt32(iterations),
            &derivedKey, keyLength
        )
        guard status == kCCSuccess else { return nil }
        return Data(derivedKey)
    }

    // MARK: - SQLite

    private func readCookies(fromDatabaseAt path: String) throws -> [RawCookie] {
        let copiedDB = try copyDatabaseForRead(from: path)
        let copiedDir = copiedDB.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: copiedDir) }

        var db: OpaquePointer?
        guard sqlite3_open_v2(copiedDB.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            throw ImportError.databaseOpenFailed
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)

        let sql = """
            SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly
            FROM cookies
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ImportError.databaseOpenFailed
        }
        defer { sqlite3_finalize(stmt) }

        var cookies: [RawCookie] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            cookies.append(RawCookie(
                domain: columnText(stmt, 0),
                name: columnText(stmt, 1),
                value: columnText(stmt, 2),
                encryptedValue: columnBlob(stmt, 3),
                path: columnText(stmt, 4),
                expiresUtc: sqlite3_column_int64(stmt, 5),
                isSecure: sqlite3_column_int(stmt, 6) != 0,
                isHttpOnly: sqlite3_column_int(stmt, 7) != 0
            ))
        }
        return cookies
    }

    private func copyDatabaseForRead(from path: String) throws -> URL {
        let fm = FileManager.default
        let source = URL(fileURLWithPath: path)
        guard fm.fileExists(atPath: source.path) else { throw ImportError.chromeNotInstalled }

        let tempDir = fm.temporaryDirectory.appendingPathComponent(
            "SideDockCookieImport-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let target = tempDir.appendingPathComponent("Cookies")
        try fm.copyItem(at: source, to: target)

        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: path + suffix)
            if fm.fileExists(atPath: sidecar.path) {
                let copied = tempDir.appendingPathComponent("Cookies\(suffix)")
                try? fm.copyItem(at: sidecar, to: copied)
            }
        }

        return target
    }

    private func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let cstr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: cstr)
    }

    private func columnBlob(_ stmt: OpaquePointer?, _ idx: Int32) -> Data {
        let len = sqlite3_column_bytes(stmt, idx)
        guard len > 0, let ptr = sqlite3_column_blob(stmt, idx) else { return Data() }
        return Data(bytes: ptr, count: Int(len))
    }

    // MARK: - Decryption

    private func decryptValue(_ encrypted: Data, keys: [Data], host: String) -> String? {
        guard encrypted.count > 3 else { return nil }
        let prefix = String(data: encrypted.prefix(3), encoding: .utf8) ?? ""
        guard prefix == "v10" || prefix == "v11" else { return nil }
        let payload = Data(encrypted.dropFirst(3))
        for key in keys {
            guard let decrypted = decryptCBC(payload, key: key) else { continue }
            if let value = parseCookieValue(from: decrypted, host: host) {
                return value
            }
        }
        return nil
    }

    private func decryptCBC(_ payload: Data, key: Data) -> Data? {
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var outLen = 0
        var out = [UInt8](repeating: 0, count: payload.count + kCCBlockSizeAES128)

        let status = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                payload.withUnsafeBytes { dataPtr in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES128),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyPtr.baseAddress, key.count,
                        ivPtr.baseAddress,
                        dataPtr.baseAddress, payload.count,
                        &out, out.count, &outLen
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(out.prefix(outLen))
    }

    private func parseCookieValue(from decrypted: Data, host: String) -> String? {
        if let value = String(data: decrypted, encoding: .utf8), isPlausibleCookieValue(value) {
            return value
        }

        // Chrome v80+ may prefix SHA256(host_key) before the actual cookie value.
        if decrypted.count > 32 {
            let hostHash = Data(SHA256.hash(data: Data(host.utf8)))
            if decrypted.prefix(32) == hostHash {
                let stripped = Data(decrypted.dropFirst(32))
                if let value = String(data: stripped, encoding: .utf8), isPlausibleCookieValue(value) {
                    return value
                }
            }

            // Fallback: some environments still include a 32-byte prefix that may not
            // match due to host normalization differences (leading dot, etc.).
            let stripped = Data(decrypted.dropFirst(32))
            if let value = String(data: stripped, encoding: .utf8), isPlausibleCookieValue(value) {
                return value
            }
        }

        return nil
    }

    private func isPlausibleCookieValue(_ value: String) -> Bool {
        !value.isEmpty && !value.contains("\0")
    }

    // MARK: - Cookie Building

    private func buildHTTPCookie(from raw: RawCookie, keys: [Data]) -> HTTPCookie? {
        guard !raw.domain.isEmpty, !raw.name.isEmpty else { return nil }

        let cookieValue: String
        if !raw.value.isEmpty {
            cookieValue = raw.value
        } else if let decrypted = decryptValue(raw.encryptedValue, keys: keys, host: raw.domain), !decrypted.isEmpty {
            cookieValue = decrypted
        } else {
            return nil
        }

        var props: [HTTPCookiePropertyKey: Any] = [
            .name: raw.name,
            .value: cookieValue,
            .domain: raw.domain,
            .path: raw.path.isEmpty ? "/" : raw.path,
        ]
        if raw.isSecure { props[.secure] = "TRUE" }

        // Chrome timestamps: microseconds since 1601-01-01
        if raw.expiresUtc > 0 {
            let unix = Double(raw.expiresUtc) / 1_000_000.0 - 11_644_473_600.0
            let now = Date().timeIntervalSince1970
            if unix <= now { return nil }
            props[.expires] = Date(timeIntervalSince1970: unix)
        }

        if let cookie = HTTPCookie(properties: props) {
            return cookie
        }

        // Some Chrome domains are stored with a leading dot; retry without it.
        if raw.domain.hasPrefix(".") {
            props[.domain] = String(raw.domain.dropFirst())
            return HTTPCookie(properties: props)
        }

        return nil
    }

    private func cookieIdentifier(_ cookie: HTTPCookie) -> String {
        "\(cookie.domain)|\(cookie.path)|\(cookie.name)"
    }

    private struct RawCookie {
        let domain: String
        let name: String
        let value: String
        let encryptedValue: Data
        let path: String
        let expiresUtc: Int64
        let isSecure: Bool
        let isHttpOnly: Bool
    }
}

// MARK: - CommonCrypto Declarations

private typealias CCCryptorStatus = Int32
private typealias CCOperation = UInt32
private typealias CCAlgorithm = UInt32
private typealias CCOptions = UInt32
private typealias CCPBKDFAlgorithm = UInt32
private typealias CCPseudoRandomAlgorithm = UInt32

private let kCCSuccess: CCCryptorStatus = 0
private let kCCDecrypt: CCOperation = 1
private let kCCAlgorithmAES128: CCAlgorithm = 0
private let kCCOptionPKCS7Padding: CCOptions = 1
private let kCCBlockSizeAES128 = 16
private let kCCPBKDF2: CCPBKDFAlgorithm = 2
private let kCCPRFHmacAlgSHA1: CCPseudoRandomAlgorithm = 1

@_silgen_name("CCCrypt")
private func CCCrypt(
    _ op: CCOperation, _ alg: CCAlgorithm, _ options: CCOptions,
    _ key: UnsafeRawPointer?, _ keyLength: Int,
    _ iv: UnsafeRawPointer?,
    _ dataIn: UnsafeRawPointer?, _ dataInLength: Int,
    _ dataOut: UnsafeMutableRawPointer?, _ dataOutAvailable: Int,
    _ dataOutMoved: UnsafeMutablePointer<Int>
) -> CCCryptorStatus

@_silgen_name("CCKeyDerivationPBKDF")
private func CCKeyDerivationPBKDF(
    _ algorithm: CCPBKDFAlgorithm,
    _ password: UnsafePointer<UInt8>, _ passwordLen: Int,
    _ salt: UnsafePointer<UInt8>, _ saltLen: Int,
    _ prf: CCPseudoRandomAlgorithm, _ rounds: UInt32,
    _ derivedKey: UnsafeMutablePointer<UInt8>, _ derivedKeyLen: Int
) -> CCCryptorStatus
