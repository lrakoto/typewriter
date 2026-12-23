import SwiftUI
import TypewriterCore

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("paperTheme") private var themeName = "linen"
    @AppStorage("keySounds") private var sounds = false
    @AppStorage("flashlight") private var flashlight = false
    @AppStorage("fontSize") private var fontSize = 17.0
    @AppStorage("soundVolume") private var volume = 0.25
    @State private var belowRail = false
    @FocusState private var editingTitle: Bool
    private var theme: PaperTheme { PaperTheme(rawValue: themeName) ?? .linen }

    var body: some View {
        HStack(spacing: 0) {
            if model.libraryVisible {
                Library().frame(width: 264)
                Divider()
            }
            if let note = model.selectedNote {
                desk(note)
            } else {
                VStack(spacing: 18) {
                    Text("No open note").font(.title2)
                    Button("New Note") { model.createNote() }.buttonStyle(.borderedProminent)
                    if !model.libraryVisible {
                        Button("Open Library") { model.libraryVisible = true }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(theme.paper))
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(theme == .midnight ? .dark : .light)
        .onExitCommand {
            if editingTitle { editingTitle = false }
            else if model.libraryVisible { model.libraryVisible = false }
            else { model.controlsVisible.toggle() }
        }
    }

    private func desk(_ note: Note) -> some View {
        let show = model.controlsVisible || belowRail || editingTitle || model.settingsVisible || note.deletedAt != nil
        return GeometryReader { proxy in
            let desk = DeskGeometry(size: proxy.size, typeSize: fontSize)
            ZStack(alignment: .bottom) {
                WritingSurface(noteID: note.id, text: note.text, fontSize: fontSize, theme: theme,
                               flashlight: flashlight, sounds: sounds, volume: volume, editable: note.deletedAt == nil,
                               onChange: { text in
                                   model.updateText(text)
                                   model.controlsVisible = false
                                   belowRail = false
                               })
                    .accessibilityLabel("Writing page")
                controls(note, width: proxy.size.width)
                    .frame(maxWidth: 660)
                    .padding(.horizontal, 18)
                    .padding(.bottom, max(12, (proxy.size.height - desk.axis - 48) / 2))
                    .opacity(show ? 1 : 0)
                    .offset(y: show ? 0 : 5)
                    .allowsHitTesting(show)
                    .accessibilityHidden(!show)
                    .animation(.easeOut(duration: 0.18), value: show)
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): belowRail = point.y >= desk.axis
                case .ended: belowRail = false
                }
            }
        }
    }

    private func controls(_ note: Note, width: CGFloat) -> some View {
        HStack(spacing: 6) {
            tool("sidebar.left", "Toggle library (⇧⌘L)") { model.libraryVisible.toggle() }
            tool("square.and.pencil", "New note (⌘N)") { model.createNote() }
            Divider().frame(height: 19).padding(.horizontal, 4)
            if note.deletedAt != nil {
                Button("Restore note") { model.restoreSelected() }
                Spacer()
            } else {
                TextField("Untitled", text: Binding(get: { model.selectedNote?.title ?? "" }, set: model.updateTitle))
                    .font(.system(size: 14, weight: .medium, design: .serif))
                    .textFieldStyle(.plain)
                    .focused($editingTitle)
                    .onSubmit { editingTitle = false }
                    .accessibilityLabel("Note title")
                    .help("Rename this note")
            }
            if width > 580 {
                Text("\(note.wordCount) \(note.wordCount == 1 ? "word" : "words")")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .help(model.saveStatus).padding(.horizontal, 6)
            }
            tool(sounds ? "speaker.wave.2" : "speaker.slash", sounds ? "Mute typing" : "Enable key sounds") { sounds.toggle() }
            tool(flashlight ? "flashlight.on.fill" : "flashlight.off.fill", "Toggle pointer flashlight") { flashlight.toggle() }
            tool("slider.horizontal.3", "Writing settings (⌘,)") { model.settingsVisible.toggle() }
                .popover(isPresented: $model.settingsVisible, arrowEdge: .top) { preferences }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(.white.opacity(0.2), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
    }

    private func tool(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14))
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).foregroundStyle(.primary).help(label).accessibilityLabel(label)
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Writing").font(.system(size: 20, design: .serif))
            Picker("Paper", selection: $themeName) {
                ForEach(PaperTheme.allCases) { item in Text(item.label).tag(item.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                Text("Type size")
                Slider(value: $fontSize, in: 14...24, step: 1).accessibilityLabel("Type size")
                Text("\(Int(fontSize))").monospacedDigit().frame(width: 25)
            }
            Toggle("Flashlight follows the pointer", isOn: $flashlight)
            Toggle("Mechanical key sounds", isOn: $sounds)
            HStack {
                Image(systemName: "speaker.wave.1")
                Slider(value: $volume, in: 0...0.7).accessibilityLabel("Volume")
                Image(systemName: "speaker.wave.3")
            }.disabled(!sounds)
            Divider()
            HStack {
                Text(model.saveStatus).foregroundStyle(.secondary)
                Spacer()
                Button("Show in Finder") { model.revealNotes() }
            }.font(.caption)
        }.padding(22).frame(width: 320)
    }
}

private struct Library: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Library").font(.system(size: 23, design: .serif))
                Spacer()
                Button { model.createNote() } label: { Image(systemName: "square.and.pencil") }
                    .help("New note (⌘N)").accessibilityLabel("New note")
                Button { model.libraryVisible = false } label: { Image(systemName: "sidebar.left") }
                    .help("Hide library (⇧⌘L)").accessibilityLabel("Hide library")
            }
            .buttonStyle(.borderless).font(.system(size: 14)).padding(.top, 43)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search notes", text: $model.search).textFieldStyle(.plain)
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(8).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            Picker("Folder", selection: $model.showingTrash) {
                Text("Notes").tag(false)
                Text("Trash").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(model.visibleNotes) { note in row(note) }
                    if model.visibleNotes.isEmpty {
                        Text(model.search.isEmpty ? (model.showingTrash ? "Trash is empty" : "No notes yet") : "No matching notes")
                            .foregroundStyle(.secondary).padding(.top, 24)
                    }
                }
            }
            Button { model.syncVisible = true } label: {
                Label("Apple Notes Sync…", systemImage: "arrow.triangle.2.circlepath")
            }.buttonStyle(.borderless)
            HStack {
                Button("Import…") { model.importNote() }
                Spacer()
                Button("Export…") { model.exportNote() }.disabled(model.selectedNote == nil)
            }.buttonStyle(.borderless).padding(.bottom, 20)
        }
        .padding(.horizontal, 16).background(.regularMaterial)
    }

    private func row(_ note: Note) -> some View {
        Button { model.select(note) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(note.title.isEmpty ? "Untitled" : note.title)
                    .font(.system(size: 15, weight: .medium, design: .serif)).lineLimit(1)
                Text(note.preview).lineLimit(2).font(.system(size: 12)).foregroundStyle(.secondary)
                if let link = note.appleLink {
                    Label(link.readOnly ? "Apple Notes · text copy" : "Apple Notes", systemImage: link.readOnly ? "doc" : "arrow.triangle.2.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(note.updatedAt, format: .dateTime.month(.abbreviated).day().year())
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(.primary.opacity(model.selectedID == note.id ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if note.deletedAt == nil {
                Button("Move to Trash") { model.select(note); model.trashSelected() }
            } else {
                Button("Restore Note") { model.select(note); model.restoreSelected() }
            }
            Button("Export…") { model.select(note); model.exportNote() }
        }
    }
}
