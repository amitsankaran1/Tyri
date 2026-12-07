import Foundation
import Security

enum NotionBacklogError: LocalizedError {
    case missingToken
    case invalidDataSource
    case http(status: Int, message: String)
    case unexpectedResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingToken: return "Add your Notion integration token in Settings → Tester feedback."
        case .invalidDataSource: return "Enter the Backlog data source ID in Settings → Tester feedback."
        case .http(let status, let message): return "Notion returned \(status): \(message)"
        case .unexpectedResponse(let detail): return "Unexpected Notion response: \(detail)"
        }
    }
}

/// Stores the Notion integration token in the iOS Keychain (this device only).
enum NotionTokenKeychain {
    private static let service = "name.amitsankaran.Block.feedback"
    private static let account = "notion_integration_token"
    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    @discardableResult
    static func save(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return delete() }
        SecItemDelete(baseQuery as CFDictionary)
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(trimmed.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty
        else { return nil }
        return token
    }

    @discardableResult
    static func delete() -> Bool {
        let status = SecItemDelete(baseQuery as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Files Backlog tickets with Notion's `2025-09-03` API and Direct File Uploads.
struct NotionBacklogClient {
    static let apiVersion = "2025-09-03"
    static let dataSourceDefaultsKey = "feedback.backlogDataSourceID"

    static var dataSourceID: String {
        get {
            let stored = UserDefaults.standard.string(forKey: dataSourceDefaultsKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? BacklogTicket.defaultDataSourceID : stored
        }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: dataSourceDefaultsKey) }
    }

    static var isConfigured: Bool { NotionTokenKeychain.load() != nil }

    var session: URLSession = .shared

    /// Uploads the screenshot first (if any), then creates the page that embeds it.
    func createTicket(title: String, details: String, startImmediately: Bool,
                      deviceContext: String, screenshotJPEG: Data?) async throws -> URL? {
        guard let token = NotionTokenKeychain.load() else { throw NotionBacklogError.missingToken }
        let dataSource = Self.dataSourceID
        guard UUID(uuidString: Self.hyphenated(dataSource)) != nil else { throw NotionBacklogError.invalidDataSource }

        var uploadID: String?
        if let screenshotJPEG, !screenshotJPEG.isEmpty {
            uploadID = try await uploadImage(screenshotJPEG, token: token)
        }
        let body = BacklogTicket.pageBody(dataSourceID: dataSource, title: title, details: details,
                                          startImmediately: startImmediately, deviceContext: deviceContext,
                                          screenshotUploadID: uploadID)
        let page = try await json("POST", "/v1/pages", token: token,
                                  body: try JSONSerialization.data(withJSONObject: body), contentType: "application/json")
        return (page["url"] as? String).flatMap(URL.init(string:))
    }

    private func uploadImage(_ data: Data, token: String) async throws -> String {
        let created = try await json("POST", "/v1/file_uploads", token: token,
                                     body: try JSONSerialization.data(withJSONObject: BacklogTicket.fileUploadBody()),
                                     contentType: "application/json")
        guard let id = created["id"] as? String else { throw NotionBacklogError.unexpectedResponse("missing file_upload id") }
        let boundary = "TyriBoundary-\(UUID().uuidString)"
        let sent = try await json("POST", "/v1/file_uploads/\(id)/send", token: token,
                                  body: BacklogTicket.multipartBody(data: data, boundary: boundary),
                                  contentType: "multipart/form-data; boundary=\(boundary)")
        if let status = sent["status"] as? String, status != "uploaded" {
            throw NotionBacklogError.unexpectedResponse("file upload status \(status)")
        }
        return id
    }

    private func json(_ method: String, _ path: String, token: String, body: Data, contentType: String) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://api.notion.com" + path)!)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 60
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "Notion-Version")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NotionBacklogError.unexpectedResponse("not HTTP") }
        let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200...299).contains(http.statusCode) else {
            let message = parsed["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw NotionBacklogError.http(status: http.statusCode, message: message)
        }
        return parsed
    }

    /// Accepts IDs pasted with or without hyphens.
    static func hyphenated(_ id: String) -> String {
        let hex = id.replacingOccurrences(of: "-", with: "")
        guard hex.count == 32 else { return id }
        let c = Array(hex)
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(c[$0]) }.joined(separator: "-")
    }
}
