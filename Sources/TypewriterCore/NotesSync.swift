import Foundation
import CryptoKit

public enum Publication: String, Codable { case pending, attempted }

public struct AppleLink: Codable, Equatable {
    public let id: String
    public let modified: Date
    public let localRevision: Data
    public let remoteRevision: Data
    public let readOnly: Bool
    public let mirroredTitle: Bool
}

public struct ApplePage {
    public let id: String
    public let name: String
    public let plaintext: String
    public let created: Date
    public let modified: Date
    public let html: String
    public let readOnly: Bool

    public init(id: String, name: String, plaintext: String, created: Date, modified: Date,
                html: String, shared: Bool, attachments: Bool) {
        self.id = id
        self.name = name
        self.plaintext = plaintext.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        self.created = created
        self.modified = modified
        self.html = html
        self.readOnly = shared || attachments || !Self.isSimple(html) || plaintext.contains("\u{fffc}")
    }

    // Only allow a plain document and the standard first-line Notes heading.
    // Anything we do not understand must survive unchanged in Apple Notes.
    static func isSimple(_ html: String) -> Bool {
        let withoutHeading = html.replacingOccurrences(
            of: #"(?i)^\s*(?:<div>)?<(b|h1)>([^<>]*)</\1>(?:</div>)?"#,
            with: "", options: .regularExpression)
        let remainder = withoutHeading.replacingOccurrences(
            of: #"(?i)</?div>|<br\s*/?>"#, with: "", options: .regularExpression)
        return !remainder.contains("<") && !remainder.contains(">")
    }

    public func link(for note: Note) -> AppleLink {
        AppleLink(id: id, modified: modified, localRevision: note.revision,
                  remoteRevision: revision, readOnly: readOnly, mirroredTitle: note.title == note.text)
    }

    public func imported(id localID: UUID = UUID()) -> Note {
        // Notes normally returns its title as line one. Keep that line once
        // in the title field, except for a one-line note with no body.
        let prefix = name + "\n"
        let body = !name.isEmpty && plaintext.hasPrefix(prefix) && plaintext.count > prefix.count
            ? String(plaintext.dropFirst(prefix.count)) : plaintext
        var note = Note(id: localID, title: name, text: body, now: created)
        note.updatedAt = modified
        note.appleLink = link(for: note)
        return note
    }

    public var revision: Data { fingerprint(name, plaintext, html) }
}

private func fingerprint(_ fields: String...) -> Data {
    var digest = SHA256()
    for field in fields {
        digest.update(data: Data("\(field.utf8.count):".utf8))
        digest.update(data: Data(field.utf8))
    }
    return Data(digest.finalize())
}

public enum SyncAction: Equatable { case keep, pull, push, preserveBoth }

extension Note {
    public var revision: Data { fingerprint(title, text) }
    public var editedSinceSync: Bool { appleLink.map { revision != $0.localRevision } ?? false }

    public func action(for page: ApplePage) -> SyncAction {
        guard let link = appleLink, link.id == page.id, deletedAt == nil else { return .keep }
        let remoteChanged = page.revision != link.remoteRevision
        if editedSinceSync {
            if remoteChanged || page.readOnly || link.readOnly || appleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .preserveBoth
            }
            return .push
        }
        return remoteChanged ? .pull : .keep
    }

    public var appleText: String {
        if title.isEmpty || (appleLink == nil && title == "Untitled") || title == text { return text }
        if appleLink?.mirroredTitle == true, let link = appleLink {
            if fingerprint(title, title) == link.localRevision { return text }
            if fingerprint(text, text) == link.localRevision { return title }
        }
        return title + "\n" + text
    }

    public func appleHTML(heading: Bool) -> String {
        appleText.components(separatedBy: "\n").enumerated().map { index, line in
            let escaped = line.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            if escaped.isEmpty { return "<div><br></div>" }
            if heading && index == 0 { return "<div><b>\(escaped)</b></div>" }
            return "<div>\(escaped)</div>"
        }.joined()
    }
}
