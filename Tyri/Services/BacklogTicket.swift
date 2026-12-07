import Foundation

/// Request bodies for filing a TestFlight ticket into Tyri's Notion Backlog.
/// Foundation-only so `Tests/FeedbackTicketQA` can verify the exact payloads.
enum BacklogTicket {
    /// Tyri Backlog data source (`collection://42716e0e-0e3a-8169-81fd-000ba3534206`).
    static let defaultDataSourceID = "42716e0e-0e3a-8169-81fd-000ba3534206"
    /// Agent owner for in-app tickets; the local pickup routine filters on it.
    static let agentOwner = "Grok Bot"
    /// Marker the pickup routine uses to recognize in-app tickets.
    static let submissionMarker = "Submitted from Tyri TestFlight"
    static let screenshotFilename = "tyri-screenshot.jpg"
    /// Notion rejects rich_text content longer than 2,000 characters.
    static let richTextLimit = 2000

    static func status(startImmediately: Bool) -> String { startImmediately ? "Next" : "Inbox" }

    static func deviceContext(version: String, build: String, systemVersion: String) -> String {
        "v\(version) (\(build)) · iOS \(systemVersion)"
    }

    static func fileUploadBody(filename: String = screenshotFilename, contentType: String = "image/jpeg") -> [String: Any] {
        ["mode": "single_part", "filename": filename, "content_type": contentType]
    }

    static func multipartBody(data: Data, boundary: String,
                              filename: String = screenshotFilename, contentType: String = "image/jpeg") -> Data {
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: \(contentType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    static func pageBody(dataSourceID: String, title: String, details: String, startImmediately: Bool,
                         deviceContext: String, screenshotUploadID: String?) -> [String: Any] {
        let properties: [String: Any] = [
            "Name": ["title": richText(title)],
            "Status": ["status": ["name": status(startImmediately: startImmediately)]],
            "Owner": ["select": ["name": agentOwner]],
        ]
        var children: [[String: Any]] = []
        let trimmed = details.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { children.append(paragraph(trimmed)) }
        children.append(paragraph("\(submissionMarker) · \(deviceContext)"))
        if let screenshotUploadID {
            children.append([
                "object": "block", "type": "image",
                "image": ["type": "file_upload", "file_upload": ["id": screenshotUploadID]],
            ])
        }
        return [
            "parent": ["type": "data_source_id", "data_source_id": dataSourceID],
            "properties": properties,
            "children": children,
        ]
    }

    private static func paragraph(_ text: String) -> [String: Any] {
        ["object": "block", "type": "paragraph", "paragraph": ["rich_text": richText(text)]]
    }

    /// Splits long text into Notion-sized rich_text segments.
    static func richText(_ text: String) -> [[String: Any]] {
        var segments: [[String: Any]] = []
        var rest = Substring(text)
        repeat {
            let chunk = rest.prefix(richTextLimit)
            segments.append(["type": "text", "text": ["content": String(chunk)]])
            rest = rest.dropFirst(chunk.count)
        } while !rest.isEmpty
        return segments
    }
}
