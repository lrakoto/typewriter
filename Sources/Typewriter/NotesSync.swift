import SwiftUI
import TypewriterCore

@MainActor
final class NotesSync: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var busy = false
    @Published private(set) var progress = ""
    @Published private(set) var summary = ""
    private let store = AppleNotes()
    private var current: Task<Void, Never>?
    private var timer: Timer?
    private let defaults = UserDefaults.standard
    private let isolated = ProcessInfo.processInfo.environment["TYPEWRITER_DATA_DIR"] != nil

    func start(_ model: AppModel) {
        guard !isolated, timer == nil else { return }
        enabled = defaults.bool(forKey: "notesSyncEnabled")
        summary = defaults.string(forKey: "notesSyncReport") ?? ""
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self, weak model] _ in
            Task { @MainActor in
                if let model { self?.run(model) }
            }
        }
        run(model)
    }

    func toggle(_ model: AppModel) {
        guard !isolated else { return }
        enabled.toggle()
        defaults.set(enabled, forKey: "notesSyncEnabled")
        if enabled { run(model, manual: true) } else { current?.cancel() }
    }

    func run(_ model: AppModel, manual: Bool = false) {
        guard enabled, !busy, !isolated else { return }
        busy = true
        progress = "Connecting to Apple Notes…"
        current = Task {
            defer { busy = false; progress = ""; current = nil }
            do {
                try await synchronize(model, manual: manual)
            } catch is CancellationError {
                summary = "Paused. Completed copies remain on this Mac."
            } catch NotesError.denied {
                enabled = false
                defaults.set(false, forKey: "notesSyncEnabled")
                summary = "Access denied. Allow Typewriter to use Notes in System Settings → Privacy & Security → Automation, then enable sync again."
            } catch {
                summary = "Apple Notes could not finish syncing (\((error as NSError).code)). Open Notes, then try Sync Now."
            }
            defaults.set(summary, forKey: "notesSyncReport")
        }
    }

    private func synchronize(_ model: AppModel, manual: Bool) async throws {
        let index = try await store.index()
        var linked: [String: UUID] = [:]
        for note in model.notes {
            if let link = note.appleLink { linked[link.id] = note.id }
        }
        var imported = 0, updated = 0, sent = 0, conflicts = 0, failed = 0, locked = 0
        let activeIDs = Set(index.ids)
        for (i, id) in index.ids.enumerated() {
            try Task.checkCancellation()
            if i % 10 == 0 { progress = "Checking \(i + 1) of \(index.ids.count)…" }
            if index.locked.contains(id) { locked += 1; continue }
            let local = linked[id].flatMap { uuid in model.notes.first { $0.id == uuid } }
            if let local {
                if local.deletedAt != nil || model.isSaving(local.id) { continue }
                if !manual && local.appleLink?.modified == index.dates[id] && !local.editedSinceSync { continue }
            }
            do {
                guard let page = try await store.read(id) else { locked += 1; continue }
                try Task.checkCancellation()
                guard var note = local else {
                    let copy = page.imported()
                    try model.applySync(copy)
                    linked[id] = copy.id
                    imported += 1
                    continue
                }
                // Never replace keystrokes typed during an Apple event.
                guard model.notes.first(where: { $0.id == note.id }) == note, !model.isSaving(note.id) else { continue }
                switch note.action(for: page) {
                case .pull:
                    try model.applySync(page.imported(id: note.id))
                    updated += 1
                case .keep:
                    let link = page.link(for: note)
                    if note.appleLink != link {
                        note.appleLink = link
                        try model.applySync(note)
                    }
                case .preserveBoth:
                    // Persist the independent copy first, so even a failed
                    // second save cannot replace the only copy of a local edit.
                    var copy = Note(title: note.title + " (local copy)", text: note.text)
                    copy.createdAt = note.createdAt
                    try model.applySync(copy)
                    try model.applySync(page.imported(id: note.id))
                    conflicts += 1
                    if model.selectedID == note.id { model.select(copy) }
                case .push:
                    let result = try await store.update(note, matching: page)
                    try acknowledge(note, result, model)
                    sent += 1
                }
            } catch is CancellationError { throw CancellationError() }
              catch NotesError.denied { throw NotesError.denied }
              catch { failed += 1 }
        }

        // A missing source can be a deletion or an offline account.
        // Never infer a deletion or a request to recreate it.
        let unavailable = linked.keys.filter { !activeIDs.contains($0) }.count
        for var note in model.notes where note.publishState == .pending && note.deletedAt == nil {
            try Task.checkCancellation()
            guard !model.isSaving(note.id), !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  model.notes.first(where: { $0.id == note.id }) == note else { continue }
            do {
                // Do not retry a create after an ambiguous timeout or crash.
                note.publishState = .attempted
                try model.applySync(note)
                let page = try await store.create(note)
                try acknowledge(note, page, model)
                sent += 1
            } catch is CancellationError { throw CancellationError() }
              catch NotesError.denied { throw NotesError.denied }
              catch { failed += 1 }
        }
        let total = model.notes.filter { $0.appleLink != nil && $0.deletedAt == nil }.count
        let uncertain = model.notes.filter { $0.publishState == .attempted }.count
        var lines = ["\(total) linked · \(locked) locked · \(failed) failed",
                     "\(imported) imported · \(updated) refreshed · \(sent) sent"]
        if conflicts > 0 { lines.append("\(conflicts) local copies preserved separately.") }
        if unavailable > 0 { lines.append("\(unavailable) sources unavailable. Local copies kept.") }
        if uncertain > 0 { lines.append("\(uncertain) new notes pending verification. Check Apple Notes before retrying.") }
        summary = lines.joined(separator: "\n") + "\n" + Date.now.formatted(date: .abbreviated, time: .standard)
    }

    private func acknowledge(_ sent: Note, _ page: ApplePage, _ model: AppModel) throws {
        guard var latest = model.notes.first(where: { $0.id == sent.id }) else { return }
        latest.appleLink = page.link(for: sent)
        latest.publishState = nil
        try model.applySync(latest)
    }
}

struct SyncSettings: View {
    @ObservedObject var sync: NotesSync
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Apple Notes").font(.system(size: 23, design: .serif))
            Text("Copy unlocked notes as text, then check for changes every minute while Typewriter is open.")
            Text("Edits to private plain-text notes sync both ways. New Typewriter notes go to your default Notes folder. Existing local notes stay here.")
            Text("Shared notes, attachments and rich formatting stay intact in Notes. Edits to their text copies and conflicting changes are saved separately. Deletions stay local.")
                .foregroundStyle(.secondary)
            Divider()
            if sync.busy {
                HStack { ProgressView().controlSize(.small); Text(sync.progress) }
            } else if !sync.summary.isEmpty {
                Text(sync.summary).font(.callout).textSelection(.enabled)
            }
            HStack {
                Button(sync.enabled ? "Pause Sync" : "Enable Sync") { sync.toggle(model) }
                if sync.enabled { Button("Sync Now") { sync.run(model, manual: true) }.disabled(sync.busy) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(26).frame(width: 470).fixedSize(horizontal: false, vertical: true)
    }
}
