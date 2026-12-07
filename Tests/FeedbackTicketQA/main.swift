import Foundation

var failures = 0
func check(_ condition: Bool, _ name: String) {
    if condition { print("PASS: \(name)") } else { failures += 1; print("FAIL: \(name)") }
}
func dict(_ any: Any?) -> [String: Any] { any as? [String: Any] ?? [:] }
func list(_ any: Any?) -> [[String: Any]] { any as? [[String: Any]] ?? [] }
func text(_ block: [String: Any]) -> String {
    list(dict(block["paragraph"])["rich_text"]).map { dict($0["text"])["content"] as? String ?? "" }.joined()
}

let context = BacklogTicket.deviceContext(version: "2.4", build: "41", systemVersion: "27.2")
check(context == "v2.4 (41) · iOS 27.2", "device context format")
check(BacklogTicket.defaultDataSourceID == "42716e0e-0e3a-8169-81fd-000ba3534206", "Tyri Backlog data source prefilled")

let next = BacklogTicket.pageBody(dataSourceID: BacklogTicket.defaultDataSourceID, title: "Save freezes",
                                  details: "  Tap Save twice  ", startImmediately: true,
                                  deviceContext: context, screenshotUploadID: "upload-123")
let parent = dict(next["parent"])
check(parent["type"] as? String == "data_source_id", "parent uses data_source_id")
check(parent["data_source_id"] as? String == BacklogTicket.defaultDataSourceID, "parent id")
let props = dict(next["properties"])
check(dict(dict(props["Status"])["status"])["name"] as? String == "Next", "start immediately → Next")
check(dict(dict(props["Owner"])["select"])["name"] as? String == "Grok Bot", "agent owner set behind the scenes")
check(dict(list(dict(props["Name"])["title"]).first?["text"])["content"] as? String == "Save freezes", "title")
check(props["PR"] == nil, "PR left empty for pickup")
let children = list(next["children"])
check(children.count == 3, "details, metadata and image blocks")
check(text(children[0]) == "Tap Save twice", "details trimmed")
check(text(children[1]) == "Submitted from Tyri TestFlight · v2.4 (41) · iOS 27.2", "metadata line")
let image = dict(children[2]["image"])
check(children[2]["type"] as? String == "image" && image["type"] as? String == "file_upload", "image block uses file_upload")
check(dict(image["file_upload"])["id"] as? String == "upload-123", "image references upload id")

let inbox = BacklogTicket.pageBody(dataSourceID: "x", title: "Idea", details: "  \n ", startImmediately: false,
                                   deviceContext: context, screenshotUploadID: nil)
check(dict(dict(dict(inbox["properties"])["Status"])["status"])["name"] as? String == "Inbox", "toggle off → Inbox")
let inboxChildren = list(inbox["children"])
check(inboxChildren.count == 1 && text(inboxChildren[0]).hasPrefix(BacklogTicket.submissionMarker),
      "blank details and removed screenshot omit blocks")

let long = String(repeating: "a", count: 4500)
let segments = BacklogTicket.richText(long)
check(segments.count == 3 && segments.allSatisfy { (dict($0["text"])["content"] as? String ?? "").count <= 2000 },
      "long text split under Notion's 2,000 character limit")
check(BacklogTicket.richText("").count == 1, "empty text yields one segment")

check(JSONSerialization.isValidJSONObject(next) && JSONSerialization.isValidJSONObject(inbox), "page bodies serialize")
let upload = BacklogTicket.fileUploadBody()
check(upload["mode"] as? String == "single_part" && upload["content_type"] as? String == "image/jpeg"
      && upload["filename"] as? String == "tyri-screenshot.jpg", "file upload create body")
let payload = Data([0xFF, 0xD8, 0xFF, 0x00])
let multipart = BacklogTicket.multipartBody(data: payload, boundary: "B")
let head = Data("--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"tyri-screenshot.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
check(multipart == head + payload + Data("\r\n--B--\r\n".utf8), "multipart send body")

print(failures == 0 ? "FeedbackTicketQA passed" : "FeedbackTicketQA: \(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
