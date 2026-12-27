import SwiftUI
import UniformTypeIdentifiers
import FujiKit

struct Darkroom: App {
    var body: some Scene {
        Window("FujiKit Darkroom", id: "darkroom") {
            Workspace()
                .frame(minWidth: 940, minHeight: 630)
                .preferredColorScheme(.light)
                .onAppear { NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true) }
        }
        .defaultSize(width: 1180, height: 790)
        .windowStyle(.hiddenTitleBar)
    }
}

private struct Proof: View {
    let url: URL
    @State private var photo: CGImage?
    @State private var invalid = false

    var body: some View {
        Group {
            if let photo {
                Image(decorative: photo, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else if invalid {
                Label("Unreadable image", systemImage: "exclamationmark.triangle")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: url) {
            photo = nil
            invalid = false
            let file = url
            let decoded = await Task.detached(priority: .userInitiated) {
                try? PrintStyle.thumbnail(file, pixels: 1700)
            }.value
            guard !Task.isCancelled else { return }
            photo = decoded
            invalid = decoded == nil
        }.onDisappear { photo = nil }
    }
}

@MainActor
private struct Workspace: View {
    @State private var frames: [Frame] = []
    @State private var picks: [URL] = []
    @State private var focus: URL?
    @State private var lastFocused: URL?
    @State private var columns = 2
    @State private var style: PrintStyle = .matte
    @State private var blind = false
    @State private var busy = ""
    @State private var problem: String?
    @State private var source: URL?
    @State private var variants = Session.defaults
    @State private var approval = false
    @State private var saved: URL?
    @State private var tripTitle = ""
    @State private var tripSource: URL?
    @State private var destination: URL?
    @State private var tripCount = 12
    @State private var cameraLooks = true
    @State private var edition: URL?
    @State private var editionRoot: URL?
    @State private var showPalette = false
    @State private var showGuide = false
    @State private var preferences = false
    @State private var updates = false
    @State private var available: String?
    @State private var initial = Set<URL>()
    @AppStorage(Releases.setting) private var automatic = false
    @AppStorage(Releases.checked) private var last: Double = 0
    @State private var job: Task<Void, Never>?
    @State private var stopping = false
    @State private var enabled = Set(Session.defaults.map(\.name))
    private let accent = Studio.mark
    private var selected: [RenderVariant] { variants.filter { enabled.contains($0.name) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if frames.isEmpty { welcome } else { grid }
            Divider()
            footer
        }
        .background(Studio.paper)
        .tint(accent)
        .disabled(!busy.isEmpty)
        .overlay {
            if job != nil {
                ZStack {
                    Studio.ink.opacity(0.62)
                    VStack(spacing: 18) {
                        ProgressView().controlSize(.large)
                        Text(stopping ? "Finishing the current operation safely…" : busy)
                            .multilineTextAlignment(.center).lineSpacing(3).font(.title3).frame(maxWidth: 460)
                        Button("Stop after this step") { stopping = true; job?.cancel() }.disabled(stopping)
                    }.padding(34).background(Studio.paper, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .sheet(isPresented: $showGuide) { CameraGuide() }
        .sheet(isPresented: $preferences) {
            let selection = Set(picks)
            PhotoPreferences(favorites: picks, passed: frames.map(\.url).filter { !selection.contains($0) },
                             changed: initial != selection)
        }
        .sheet(isPresented: $updates) { UpdateSettings(available: $available) }
        .task {
            guard automatic, Releases.due(now: .now, last: last) else { return }
            last = Date.now.timeIntervalSince1970
            available = try? await Releases.check()
        }
        .sheet(isPresented: $showPalette) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Camera looks").font(Studio.headline(30))
                Text("Import a Dial In plan or Recipe Exchange file. Only development settings are applied.")
                palette
                Button("Done") { showPalette = false }.buttonStyle(.borderedProminent)
            }.padding(24).frame(width: 450).background(Studio.paper)
        }
        .sheet(isPresented: $approval) { settings }
        .alert("FujiKit Darkroom", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text("FujiKit").font(.custom("HelveticaNeue-Bold", size: 19)).tracking(-0.75)
            Divider().frame(height: 18)
            Text("Darkroom").font(Studio.headline(21))
            Spacer(minLength: 6)
            if let edition {
                Button("Magazine", systemImage: "book") { NSWorkspace.shared.open(edition) }
                Button("Remake", action: redo).disabled(picks.isEmpty || picks.count > 20)
                    .help("Make a new magazine, carousel and Stories from your current picks.")
            }
            Button("Add photos…", systemImage: "photo.stack", action: addPhotos)
                .keyboardShortcut("o", modifiers: .command)
            Button("Open RAF…", systemImage: "camera", action: chooseRAF)
            Menu {
                Button("Camera guide…") { showGuide = true }
                Button("Personal selection…") { preferences = true }
                Button(available == nil ? "Check for updates…" : "Update available…") { updates = true }
            } label: {
                Image(systemName: available == nil ? "gearshape" : "arrow.down.circle.fill")
            }.menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Camera guide, personal selection and updates")
                .help("Camera guide, personal selection and updates")
        }.padding(.horizontal, 26).frame(height: 60)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if !busy.isEmpty {
                ProgressView().controlSize(.small)
                Text(busy).lineLimit(2)
            } else {
                if frames.isEmpty {
                    Label("Darkroom edits locally", systemImage: "lock")
                        .foregroundStyle(Studio.quiet).font(.callout)
                } else {
                    Button("New shoot") {
                        initial = []; frames = []; picks = []; focus = nil; saved = nil
                        edition = nil; editionRoot = nil; blind = false; tripTitle = ""; lastFocused = nil; columns = 2
                    }.help("Remove photos from this window. All files stay on disk.")
                }
                if let saved {
                    Button("Show folder", systemImage: "folder") { NSWorkspace.shared.open(saved) }
                }
                Spacer()
                if frames.isEmpty {
                    if let available {
                        Button("Darkroom \(available) available") { updates = true }.buttonStyle(.link).foregroundStyle(Studio.mark)
                    }
                    Button("Camera guide…") { showGuide = true }.buttonStyle(.link).foregroundStyle(Studio.mark)
                    Button("Personal selection…") { preferences = true }.buttonStyle(.link).foregroundStyle(Studio.mark)
                } else {
                    Text("\(picks.count) picked").foregroundStyle(Studio.quiet).monospacedDigit()
                    Picker("Format", selection: $style) {
                        ForEach(PrintStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                    Button("Export picks…", action: export).buttonStyle(.borderedProminent)
                        .disabled(picks.isEmpty)
                }
            }
        }.padding(.horizontal, 26).frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: frames.isEmpty ? 46 : 58)
    }

    private var welcome: some View {
        GeometryReader { bounds in
            let margin = max(28, min(60, bounds.size.width * 0.045))
            let gap = max(32, min(72, bounds.size.width * 0.055))
            let side = max(374, min(425, bounds.size.width * 0.39))
            ScrollView {
                HStack(alignment: .center, spacing: gap) {
                    if let sample = Bundle.main.url(forResource: "Sample", withExtension: nil) {
                        SamplePlate(directory: sample) { startTrip(sample: true) }
                    } else {
                        // The command-line SwiftPM build has no app bundle or licensed sample.
                        VStack(alignment: .leading, spacing: 18) {
                            SectionLabel("Darkroom for Mac")
                            Text("Photographic\neditions").font(Studio.headline(53))
                            Divider()
                            Text("Choose a folder or camera for an automatic edit. To pick individual images yourself, use Add photos.")
                                .font(.title3).foregroundStyle(Studio.quiet).lineSpacing(3)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    newEdition.frame(width: side, alignment: .leading)
                }
                .frame(maxWidth: 1080)
                .padding(.horizontal, margin).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }.defaultScrollAnchor(.center, for: .alignment)
        }
    }

    private var newEdition: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("New edition").font(Studio.headline(42)).accessibilityAddTraits(.isHeader)
                Text("Make a PDF magazine, a carousel and Stories from one shoot.")
                    .lineSpacing(2).foregroundStyle(Studio.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                StudioChoice(label: "Source", first: "USB camera", second: "Photo folder…",
                             secondSelected: tripSource != nil) { useFolder in
                    if !useFolder { tripSource = nil }
                    else if let directory = folder() { tripSource = directory }
                }
                if let tripSource {
                    Button {
                        if let directory = folder() { self.tripSource = directory }
                    } label: {
                        Label(tripSource.lastPathComponent + "  ·  Change…", systemImage: "folder")
                            .lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.link).foregroundStyle(Studio.mark).help(tripSource.path)
                }
                StudioChoice(label: "Edit", first: "Existing JPEGs", second: "Camera looks",
                             secondSelected: cameraLooks) { cameraLooks = $0 }
                Text(instructions).font(.callout).lineSpacing(2).foregroundStyle(Studio.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                if cameraLooks {
                    HStack(spacing: 12) {
                        Button("Looks · \(selected.count)…") { showPalette = true }
                        Text(selected.isEmpty ? "Choose at least one look." : selected.map { $0.name == "unchanged" ? "As shot" : $0.label ?? $0.name }.joined(separator: ", "))
                            .font(.callout).lineLimit(2).foregroundStyle(Studio.quiet)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 16) {
                    TextField("Edition title (optional)", text: $tripTitle)
                        .controlSize(.large)
                    Stepper("Up to \(tripCount) \(tripCount == 1 ? "pick" : "picks")", value: $tripCount, in: 1...20)
                        .monospacedDigit().fixedSize()
                }
                HStack(spacing: 8) {
                    Text("Save to").foregroundStyle(Studio.quiet)
                    Button { if let path = folder() { destination = path } } label: {
                        Label(destination?.lastPathComponent ?? "Pictures / FujiKit Darkroom", systemImage: "folder")
                            .lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.link).foregroundStyle(Studio.mark)
                        .help(destination?.path ?? "Choose a private destination outside cloud sync.")
                }
            }
            VStack(alignment: .leading, spacing: 9) {
                Button(action: { startTrip() }) {
                    HStack {
                        Text(cameraLooks ? "Develop my shoot" : "Make my edition").fontWeight(.semibold)
                        Spacer()
                        Image(systemName: "arrow.right")
                    }.padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 25)
                }.buttonStyle(EditionAction())
                    .disabled(cameraLooks && selected.isEmpty)
                Text(cameraLooks
                     ? "The X100VI develops each look. Darkroom removes verified temporary renders. C1–C7 and card originals stay intact."
                     : "Selection and layout run on this Mac. Originals stay intact.")
                    .font(.callout).lineSpacing(2).foregroundStyle(Studio.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var instructions: String {
        if tripSource != nil {
            return cameraLooks
                ? "Use a folder of X100VI RAFs. Connect one charged X100VI in USB RAW CONV./BACKUP RESTORE."
                : "Use up to 2,000 JPEGs or PNGs, including subfolders. A reviewed Dial In sequence keeps its order and length (up to 20)."
        }
        return cameraLooks
            ? "Connect one charged X100VI in USB CARD READER for up to 100 recent RAFs from the last shoot day. At the prompt, switch to USB RAW CONV./BACKUP RESTORE and reconnect."
            : "Connect one Fujifilm in USB CARD READER. Copy up to 100 newest JPEGs from the last shoot day. Leave the camera connected until copying finishes."
    }

    private func startTrip(sample: Bool = false) {
        let location: URL?
        if sample {
            guard let folder = Bundle.main.url(forResource: "Sample", withExtension: nil) else {
                problem = "Sample shoot is missing from this copy of Darkroom."
                return
            }
            location = folder
        } else { location = tripSource }
        let raw = !sample && cameraLooks, looks = selected, limit = sample ? 5 : tripCount
        let title = sample ? "Earth from orbit" : tripTitle
        let chosen = destination
        busy = "Preparing the edit…"
        saved = nil
        edition = nil
        stopping = false
        job = Task {
            defer { busy = ""; job = nil; stopping = false }
            do {
                let parent: URL
                if let chosen { parent = chosen }
                else {
                    parent = try FileManager.default.url(for: .picturesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                        .appendingPathComponent("FujiKit Darkroom")
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                           attributes: [.posixPermissions: 0o700])
                }
                let root = try Session.newFolder(in: parent, prefix: "Shoot " + ImportDay.today())
                saved = root
                if sample, let location {
                    try FileManager.default.copyItem(at: location.appendingPathComponent("CREDITS.txt"),
                                                     to: root.appendingPathComponent("CREDITS.txt"))
                }
                let result = try await Trip.run(source: location, raw: raw, looks: looks, limit: limit, title: title,
                                                into: root, useTaste: !sample) { message in
                    await MainActor.run { busy = message }
                }
                frames = result.frames
                initial = Set(result.picks)
                tripTitle = result.title
                picks = result.picks
                focus = nil
                blind = false
                editionRoot = root
                edition = root.appendingPathComponent("Edition/Magazine.pdf")
                if let edition { NSWorkspace.shared.open(edition) }
            } catch {
                let message = Task.isCancelled ? "Stopped. Completed files are still on disk." : error.localizedDescription
                problem = message + (saved == nil ? "" : "\nUse Show folder to inspect any saved files.")
            }
        }
    }

    private func redo() {
        guard let saved = editionRoot else { return }
        let urls = picks, title = tripTitle
        busy = "Rebuilding your edition…"
        Task {
            defer { busy = "" }
            do {
                let out = try Session.newFolder(in: saved, prefix: "Revision")
                try await Edition.export(urls, title: title, into: out) { message in await MainActor.run { busy = message } }
                edition = out.appendingPathComponent("Magazine.pdf")
                if let edition { NSWorkspace.shared.open(edition) }
            } catch { problem = error.localizedDescription }
        }
    }

    private var grid: some View {
        let current = focus.flatMap { id in frames.firstIndex(where: { $0.url == id }) }
        let numbered = Dictionary(picks.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: min)
        return VStack(spacing: 0) {
            HStack(spacing: 16) {
                if let current {
                    Button("Compare", systemImage: "square.grid.2x2") { compare() }
                        .keyboardShortcut(.escape, modifiers: [])
                    Spacer()
                    Button("Previous frame", systemImage: "chevron.left") { focus = ContactSheet.adjacent(to: focus, in: frames, by: -1) }
                        .labelStyle(.iconOnly).disabled(current == 0)
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Text("\(current + 1) of \(frames.count)").monospacedDigit()
                    Button("Next frame", systemImage: "chevron.right") { focus = ContactSheet.adjacent(to: focus, in: frames, by: 1) }
                        .labelStyle(.iconOnly).disabled(current + 1 == frames.count)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                } else {
                    Text("Contact sheet").font(Studio.headline(23)).accessibilityAddTraits(.isHeader)
                    Text("\(frames.count) \(frames.count == 1 ? "frame" : "frames")").foregroundStyle(.secondary)
                    Spacer()
                    if frames.count > 2 {
                        Picker("Columns", selection: $columns) {
                            ForEach(2...min(4, frames.count), id: \.self) { n in Text("\(n)").tag(n) }
                        }.pickerStyle(.segmented).fixedSize()
                    }
                }
                Toggle("Hide names", isOn: $blind).toggleStyle(.checkbox)
                    .onChange(of: blind) { _, on in if on { frames.shuffle() } }
                    .help("Shuffles the photos and hides file information for a blind comparison.")
            }.padding(.horizontal, 26).frame(height: 45)
            GeometryReader { geo in
                if let current {
                    let frame = frames[current]
                    proof(frame, index: current, pick: numbered[frame.url],
                          height: max(250, geo.size.height - 72), single: true)
                        .padding(.horizontal, 22).padding(.vertical, 12)
                } else {
                    ScrollViewReader { reader in
                        ScrollView {
                            let count = min(frames.count, columns)
                            let width = (geo.size.width - 44 - CGFloat(count - 1) * 18) / CGFloat(count)
                            let height = min(geo.size.height - 76, width * (count < 3 ? 0.65 : 0.67))
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: count), spacing: 22) {
                                ForEach(Array(frames.enumerated()), id: \.element.id) { index, frame in
                                    proof(frame, index: index, pick: numbered[frame.url], height: height, single: false)
                                        .id(frame.url)
                                }
                            }.padding(.horizontal, 22).padding(.vertical, 14)
                        }.onAppear {
                            if let last = lastFocused {
                                reader.scrollTo(last, anchor: .center)
                                lastFocused = nil
                            }
                        }
                    }
                }
            }.background(Studio.ink)
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(Studio.paper)
        .tint(Studio.selected)
        .background(Studio.proof)
    }

    private func compare() {
        lastFocused = focus
        focus = nil
    }

    private func proof(_ frame: Frame, index: Int, pick: Int?, height: CGFloat, single: Bool) -> some View {
        let caption = blind ? "Frame \(index + 1)" : frame.label
        let tight = !single && columns > 2 && !blind
        let identification = HStack(spacing: 8) {
            if !blind {
                Text(String(format: "%02d", index + 1)).font(Studio.label).foregroundStyle(.secondary)
            }
            Text(caption).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle).help(caption)
        }
        return VStack(spacing: tight ? 5 : 8) {
            Button {
                if single { compare() } else { focus = frame.url }
            } label: {
                Proof(url: frame.url)
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .background(Studio.proof)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel((single ? "Return to contact sheet, " : "Enlarge ") + caption)
                .help(single ? "Return to the contact sheet (Esc)" : "Click to enlarge and compare with the arrow keys")
            if tight {
                identification.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                if !tight {
                    identification
                    Spacer(minLength: 2)
                }
                if !blind {
                    Button("Frame details", systemImage: "info.circle") { problem = frame.note }
                        .labelStyle(.iconOnly).buttonStyle(.plain).help(frame.note)
                    Button("Reveal original", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([frame.url])
                    }.labelStyle(.iconOnly).buttonStyle(.plain).help("Reveal original in Finder")
                }
                if tight { Spacer() }
                let control = Button {
                    ContactSheet.toggle(frame.url, in: &picks)
                } label: {
                    Label(pick.map { "Pick \($0)" } ?? "Pick", systemImage: pick == nil ? "circle" : "checkmark.circle.fill")
                        .font(.body.weight(.semibold)).monospacedDigit().lineLimit(1)
                        .foregroundStyle(pick == nil ? Studio.paper : Studio.selected)
                        .padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain).fixedSize()
                    .help(pick == nil ? "Add to the selection" : "Remove from the selection")
                    .accessibilityLabel(pick.map { "Remove pick \($0)" } ?? "Pick this frame")
                    .contextMenu {
                        if let pick {
                            Button("Move pick earlier") { ContactSheet.move(frame.url, in: &picks, by: -1) }.disabled(pick == 1)
                            Button("Move pick later") { ContactSheet.move(frame.url, in: &picks, by: 1) }.disabled(pick == picks.count)
                        }
                    }
                if single {
                    control.keyboardShortcut("p", modifiers: [])
                        .help(pick == nil ? "Pick this photograph (P)" : "Remove this pick (P)")
                } else {
                    control
                }
            }
        }
    }

    @ViewBuilder private var palette: some View {
            HStack {
                Button("Use plan or recipe JSON…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    guard panel.runModal() == .OK, let file = panel.url else { return }
                    do {
                        variants = try Trip.palette(file)
                        enabled = Set(variants.map(\.name))
                    } catch {
                        let alert = NSAlert()
                        alert.messageText = "Cannot import this recipe"
                        alert.informativeText = String(describing: error)
                        alert.runModal()
                    }
                }
                Button("Built-in looks") {
                    variants = Session.defaults
                    enabled = Set(variants.map(\.name))
                }
            }
            ForEach(variants, id: \.name) { v in
                Toggle(v.label ?? v.name, isOn: Binding(
                    get: { enabled.contains(v.name) },
                    set: { if $0 { enabled.insert(v.name) } else { enabled.remove(v.name) } }))
                    .lineLimit(1).help(v.settings.summary)
            }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Render in camera").font(Studio.headline(30))
            Text(source?.lastPathComponent ?? "").font(.body.monospaced())
            Text("Connect only the matching X100VI. Set Connection Mode to USB RAW CONV./BACKUP RESTORE and close other camera apps.")
            Divider()
            palette
            Divider()
            Text("Some settings depend on the exposure. Review each frame’s info for adjustments or skipped settings.").font(.callout)
            Text("The camera receives the RAF once. Each look temporarily changes the RAW conversion profile. FujiKit retrieves the JPEG and requests removal of the temporary camera output. C1–C7 stay untouched.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Cancel", role: .cancel) { approval = false }
                Spacer()
                Button("Choose folder and render \(selected.count)…") { render() }
                    .buttonStyle(.borderedProminent).disabled(selected.isEmpty)
            }
        }.frame(width: 430).padding(26).background(Studio.paper)
    }

    private func folder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use this folder"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func addPhotos() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        focus = nil
        for url in panel.urls where !frames.contains(where: { $0.url == url }) {
            frames.append(Frame(url: url, label: url.lastPathComponent, note: "Imported photo. Camera rendering history unknown."))
        }
        if blind { frames.shuffle() }
    }

    private func chooseRAF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "raf") ?? .rawImage]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Session.checkRAF(url)
            source = url
            approval = true
        } catch { problem = error.localizedDescription }
    }

    private func render() {
        guard let source, let parent = folder() else { return }
        approval = false
        busy = "Preparing…"
        let looks = selected
        Task {
            defer { busy = "" }
            do {
                let output = try Session.newFolder(in: parent, prefix: "Renders")
                saved = output
                let transport = ImageCaptureTransport()
                let result = try await Session.render(source, variants: looks, into: output, via: transport) { msg in
                    await MainActor.run { busy = msg }
                }
                frames += result
                if blind { frames.shuffle() }
                focus = nil
            } catch { problem = String(describing: error) }
        }
    }

    private func export() {
        guard let parent = folder() else { return }
        let list = picks, layout = style
        busy = "Exporting…"
        Task {
            defer { busy = "" }
            do {
                let url = try await Task.detached { try layout.export(list, parent: parent) }.value
                saved = url
                NSWorkspace.shared.open(url)
            } catch { problem = error.localizedDescription }
        }
    }
}
