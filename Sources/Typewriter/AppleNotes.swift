import AppKit
import TypewriterCore

enum NotesError: Error {
    case invalidResponse, changed, unavailable, denied
}

struct NotesIndex {
    var ids: [String]
    var dates: [String: Date] = [:]
    var locked: Set<String> = []
}

/// Notes.sdef properties. Use native Apple events off the UI thread. Text is
/// always a Unicode data parameter, never evaluated as script or loaded as HTML.
actor AppleNotes {
    private typealias AE = NSAppleEventDescriptor
    private let target = AE(bundleIdentifier: "com.apple.Notes")

    private func code(_ string: String) -> OSType {
        string.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }

    private func spec(_ kind: String, _ form: String, _ key: AE, in parent: AE = .null()) throws -> AE {
        let value = AE.record()
        value.setDescriptor(AE(typeCode: code(kind)), forKeyword: code("want"))
        value.setDescriptor(AE(enumCode: code(form)), forKeyword: code("form"))
        value.setDescriptor(key, forKeyword: code("seld"))
        value.setDescriptor(parent, forKeyword: code("from"))
        guard let result = value.coerce(toDescriptorType: code("obj ")) else { throw NotesError.invalidResponse }
        return result
    }

    private func send(_ verb: String, _ params: [String: AE]) throws -> AE {
        try Task.checkCancellation()
        let event = AE(eventClass: code("core"), eventID: code(verb), targetDescriptor: target,
                       returnID: -1, transactionID: 0)
        for (key, value) in params { event.setParam(value, forKeyword: code(key)) }
        let reply: AE
        do {
            reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 90)
        } catch {
            if (error as NSError).code == -1743 { throw NotesError.denied }
            throw error
        }
        let number = reply.paramDescriptor(forKeyword: code("errn"))?.int32Value ?? 0
        if number == -1743 { throw NotesError.denied }
        guard number == 0 else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(number)) }
        if verb == "setd" { return .null() }
        guard let result = reply.paramDescriptor(forKeyword: code("----")) else { throw NotesError.invalidResponse }
        return result
    }

    private func property(_ key: String, of object: AE = .null()) throws -> AE {
        let ref = try spec("prop", "prop", AE(typeCode: code(key)), in: object)
        return try send("getd", ["----": ref])
    }

    private func flag(_ key: String, _ object: AE) throws -> Bool {
        let response = try property(key, of: object)
        guard let boolean = response.coerce(toDescriptorType: code("bool")) else { throw NotesError.invalidResponse }
        return boolean.booleanValue
    }

    private func list(_ items: AE) throws -> [AE] {
        guard items.descriptorType == code("list") else { throw NotesError.invalidResponse }
        return try (0..<items.numberOfItems).map {
            guard let item = items.atIndex($0 + 1) else { throw NotesError.invalidResponse }
            return item
        }
    }

    func index() async throws -> NotesIndex {
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Notes").isEmpty {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Notes") else {
                throw NotesError.unavailable
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
        var ordinal = code("all ")
        guard let all = AE(descriptorType: code("abso"), bytes: &ordinal, length: 4) else { throw NotesError.invalidResponse }
        let notes = try spec("note", "indx", all)
        func identifiers() throws -> [String] {
            try list(property("ID  ", of: notes)).map {
                guard let id = $0.stringValue, !id.isEmpty else { throw NotesError.invalidResponse }
                return id
            }
        }
        let ids = try identifiers()
        var result = NotesIndex(ids: ids)
        // Use bulk metadata only as a polling optimization. Each actual read
        // addresses a stable ID and rechecks protection before getting text.
        if let dates = try? list(property("asmo", of: notes)),
           let locks = try? list(property("pwpr", of: notes)),
           dates.count == ids.count, locks.count == ids.count, try identifiers() == ids {
            for (i, id) in ids.enumerated() {
                result.dates[id] = dates[i].dateValue
                if locks[i].booleanValue { result.locked.insert(id) }
            }
        }
        return result
    }

    private func reference(_ id: String) throws -> AE { try spec("note", "ID  ", AE(string: id)) }

    func read(_ id: String) throws -> ApplePage? {
        let ref = try reference(id)
        guard try !flag("pwpr", ref) else { return nil }
        guard try property("ID  ", of: ref).stringValue == id,
              let modified = try property("asmo", of: ref).dateValue,
              let created = try property("ascd", of: ref).dateValue,
              let name = try property("pnam", of: ref).stringValue,
              let text = try property("text", of: ref).stringValue else { throw NotesError.invalidResponse }
        let body = try? property("body", of: ref).stringValue
        let shared = (try? flag("shrd", ref)) ?? true
        guard try property("asmo", of: ref).dateValue == modified, try !flag("pwpr", ref) else { throw NotesError.changed }
        return ApplePage(id: id, name: name, plaintext: text, created: created, modified: modified,
                         html: body ?? "", shared: shared, attachments: body == nil || text.contains("\u{fffc}"))
    }

    func update(_ note: Note, matching page: ApplePage) throws -> ApplePage {
        let ref = try reference(page.id)
        let folder = try property("cntr", of: ref)
        let count = try send("cnte", ["----": ref, "kocl": AE(typeCode: code("atts"))])
        guard count.int32Value == 0, try !flag("shrd", folder),
              let current = try read(page.id), current.revision == page.revision,
              note.action(for: current) == .push else { throw NotesError.changed }
        let heading = current.html.range(of: "<(b|h1)>", options: [.regularExpression, .caseInsensitive]) != nil
        let body = try spec("prop", "prop", AE(typeCode: code("body")), in: ref)
        _ = try send("setd", ["----": body, "data": AE(string: note.appleHTML(heading: heading))])
        guard let result = try read(page.id) else { throw NotesError.changed }
        return result
    }

    func create(_ note: Note) throws -> ApplePage {
        let folder = try property("dfol", of: property("dfac"))
        guard try !flag("shrd", folder) else { throw NotesError.unavailable }
        let location = AE.record()
        location.setDescriptor(folder, forKeyword: code("kobj"))
        location.setDescriptor(AE(enumCode: code("end ")), forKeyword: code("kpos"))
        guard let insertion = location.coerce(toDescriptorType: code("insl")) else { throw NotesError.invalidResponse }
        let fields = AE.record()
        fields.setDescriptor(AE(string: note.appleHTML(heading: true)), forKeyword: code("body"))
        let result = try send("crel", ["kocl": AE(typeCode: code("note")), "insh": insertion, "prdt": fields])
        guard let id = try property("ID  ", of: result).stringValue, let page = try read(id) else {
            throw NotesError.invalidResponse
        }
        return page
    }
}
