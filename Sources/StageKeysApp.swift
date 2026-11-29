import SwiftUI
import CoreText
import UniformTypeIdentifiers

@main
struct StageKeysApp: App {
    @StateObject private var store = PerformanceStore()
    init() {
        #if os(macOS)
        if let url=Bundle.main.url(forResource:"StageKeys",withExtension:"icns"),let icon=NSImage(contentsOf:url) {NSApplication.shared.applicationIconImage=icon}
        #endif
        for name in ["Figtree-VariableFont_wght"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
        }
    }
    var body: some Scene {
        WindowGroup("Worship Keys") {
            PerformanceView().environmentObject(store).preferredColorScheme(.dark).font(StageTheme.font(14))
            #if os(macOS)
                .frame(minWidth: 1100, minHeight: 780)
            #endif
        }
        #if os(macOS)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(after:.help) {
                Divider()
                Button(store.audioCheckRecording ? "Recording Audio Check…":"Record 30-Second Audio Check") {store.startAudioCheck()}.disabled(store.audioCheckRecording)
                Button("Stop Audio Check") {store.stopAudioCheck()}.disabled(!store.audioCheckRecording)
            }

        }
        #endif
    }
}
enum StageTheme {
    /// Colours and type floors come from `StageA11y`, the audited baseline: the
    /// palette is defined once, and every font size is clamped to the readable
    /// minimum so a dense control cannot render text smaller than 11 pt.
    private static func color(_ value: StageRGB) -> Color { Color(red: value.red, green: value.green, blue: value.blue) }
    static let base = color(StageA11y.Palette.base)
    static let panel = color(StageA11y.Palette.panel)
    static let raised = color(StageA11y.Palette.raised)
    static let selected = color(StageA11y.Palette.selected)
    static let toolbar = color(StageA11y.Palette.toolbar)
    static let header = color(StageA11y.Palette.header)
    static let line = color(StageA11y.Palette.line)
    static let focus = color(StageA11y.Palette.focus)
    static let ink = color(StageA11y.Palette.ink)
    static let muted = color(StageA11y.Palette.muted)
    static let active = color(StageA11y.Palette.active)
    static let colors: [Color] = StageA11y.Palette.accents.map(color) + [.cyan, .orange, .brown, .pink, .gray, .red, .yellow, .purple, .green, .pink]
    /// Layer accent text keeps the identity hue when it already clears 4.5:1 on the
    /// panel and is raised toward white when it does not. Layers past the five
    /// custom accents use the audited selection accent, because a system colour's
    /// components cannot be measured from code.
    static func accentText(_ index: Int) -> Color {
        guard index >= 0 && index < StageA11y.Palette.accents.count else { return selected }
        return color(StageA11y.legibleAccent(StageA11y.Palette.accents[index], on: StageA11y.Palette.panel))
    }
    static func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom("Figtree", size: CGFloat(StageA11y.fontSize(Double(size)))).weight(weight)
    }
    static let notes = ["C", "D♭", "D", "E♭", "E", "F", "G♭", "G", "A♭", "A", "B♭", "B"]
    static func db(_ gain: Float) -> String { gain < 0.0001 ? "−∞" : String(format: "%.1f dB", 20 * log10(gain)) }
}
struct StageButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var selected = false
    var horizontalPadding:CGFloat = 12
    var verticalPadding:CGFloat = 10
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, horizontalPadding).padding(.vertical, verticalPadding)
            .modifier(StageControlSurface(selected: selected))
            .opacity(configuration.isPressed ? 0.78 : 1)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct StageControlSurface: ViewModifier {
    var selected = false

    func body(content: Content) -> some View {
        content.font(StageTheme.font(12, weight: .semibold))
            .foregroundStyle(selected ? StageTheme.base : StageTheme.ink)
            .background(selected ? StageTheme.selected : StageTheme.raised, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(StageTheme.line, lineWidth: selected ? 0 : 1)
                    .allowsHitTesting(false)
            }
    }
}
enum StageSheet: Identifiable {
    case importSounds, settings, patch, newPatch, renamePatch, patchLibrary, transpose, tempo, setlists, learn, tonic
    case sound(Int), plugin(Int), browser(Int), effect(Int,Int), snapshot(Int), midi(Int), note(Int)
    var id: String { String(describing: self) }
}
struct PerformanceView: View {
    @EnvironmentObject var store: PerformanceStore
    @Environment(\.scenePhase) var scenePhase
    @State private var sheet: StageSheet?
    @State private var learningMode = false
    @State private var addingPatch = false
    @State private var importing = false
    @State private var exporting = false
    @State private var portableShowData = Data()
    @State private var portableShowName = "Worship Keys Show"
    var body: some View {
        GeometryReader { g in
            let wide = g.size.width >= 850
            VStack(spacing: 8) {
                toolbar
                if learningMode {
                    HStack(spacing: 12) {
                        Image(systemName: "dot.scope").foregroundStyle(StageTheme.focus)
                        Text(store.learningTarget.map { "Listening for \($0.title)" } ?? "Select a dotted control, then move a MIDI knob, fader, or button.")
                            .font(StageTheme.font(13, weight: .semibold))
                        Spacer()
                        Button("All Mappings") { sheet = .learn }.buttonStyle(StageButtonStyle())
                        Button("Done") { endMIDILearn() }.buttonStyle(StageButtonStyle(selected: true))
                    }.padding(12).background(StageTheme.active, in: RoundedRectangle(cornerRadius: 6))
                }
                if store.audioOperationInProgress {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(store.audioStatusText).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Stop Audio") { store.stopAudio() }
                            .buttonStyle(StageButtonStyle())
                            .help("Stop audio and cancel pending startup or patch loading")
                    }.padding(.horizontal, 4)
                }
                if let notice = store.outputRoutingNotice {
                    Label(notice, systemImage: "speaker.badge.exclamationmark")
                        .font(StageTheme.font(12)).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8).background(StageTheme.panel, in: RoundedRectangle(cornerRadius: 6))
                }
                if store.audioFailed, let failure = store.audioFailureMessage {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(failure).font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Retry") { store.start() }.buttonStyle(StageButtonStyle())
                        Button("Audio Settings") { sheet = .settings }.buttonStyle(StageButtonStyle())
                    }.padding(10).background(StageTheme.panel, in: RoundedRectangle(cornerRadius: 8))
                }
                if store.patch.layers.allSatisfy({!$0.loaded}) {
                    HStack {Text("Add a sample instrument, an Audio Unit, or an external MIDI destination.").font(.caption)
                        Button("Import Samples"){sheet = .importSounds}.buttonStyle(StageButtonStyle())
                        Button("Add Sound"){sheet = .browser(0)}.buttonStyle(StageButtonStyle())}
                }
                if store.hasUnavailableLegacyVoices {Text("This patch contains unavailable legacy voices. Add replacement sounds; saved settings are retained.").font(.caption)}
                if !wide { compactNavigation }
                if store.editRanges { LayerRangeEditor() } else { HStack(spacing: 10) {
                    if wide { sidebar.frame(width: 299) }
                    VStack(spacing: 8) {
                        rack
                        if store.notesMode { snapshotNotes.frame(height: max(75, g.size.height * 0.15)) }
                        HStack(spacing: 8) { snapshotStrip; workspaceButtons }.padding(5)
                            .background(StageTheme.toolbar, in: RoundedRectangle(cornerRadius: 9))
                    }

                }
                }
                if !store.editRanges { KeyboardWorkspace().frame(height: wide ? 160 : 140) }
            }.padding(wide ? 12 : 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StageTheme.base)
        }
        .onAppear { store.startAutomatically() }
        .tint(StageTheme.selected)
        .onChange(of: store.pluginInterfaceReady) { _ in
            if sheet == nil, let index = store.takePluginInterfaceRequest() { sheet = .plugin(index) }
        }
        .sheet(item: $sheet, onDismiss: {
            DispatchQueue.main.async {
                if let index=store.takePluginInterfaceRequest() { sheet = .plugin(index) }
            }
        }) { destination in
            Group {
                switch destination {
                case .importSounds: SoundImportView()
                case .settings: SettingsEditor()
                case .patch: PatchEditor()
                case .newPatch: NewPatchEditor()
                case .renamePatch: NewPatchEditor(initial:store.patch.name,renaming:true)
                case .patchLibrary: PatchLibraryPicker()
                case .transpose: TransposeEditor()
                case .tempo: TempoEditor()
                case .setlists: SetlistBrowser(importing: $importing, exporting: $exporting)
                case .learn: MIDIControlLearnView()
                case .tonic: TonicSettingsEditor()
                case .sound(let index): SoundEditor(index: index, initial: store.patch.layers[index])
                case .browser(let index): SoundBrowser(index: index)
                case .plugin(let index): PluginInterface(index:index)
                case .midi(let index): MIDIEffectEditor(index: index)
                case .effect(let index, let slot): EffectEditor(index: index, slot: slot, initial: store.patch.layers[index].effects[slot])
                case .note(let index): SnapshotNoteEditor(index: index, initial: store.patch.snapshots[index])
                case .snapshot(let index): SnapshotEditor(index: index, initial: store.patch.snapshots[index])
                }
            }.environmentObject(store).preferredColorScheme(.dark).font(StageTheme.font(14))
        }
        .alert("Worship Keys", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button("OK") { store.message = nil } } message: { Text(store.message ?? "") }
        .onOpenURL {url in
            if url.scheme?.lowercased()=="stagekeys" {store.previewSetlistShare(link:url);sheet = .setlists}
            else if url.pathExtension.lowercased()=="stagekeyssetlist" {store.previewSetlistShare(url);sheet = .setlists}
            else if url.isFileURL {
                store.importSelectedSources([url])
                sheet = .importSounds
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            guard !store.isImportingSources, !providers.isEmpty else { return false }
            Task { @MainActor in
                var files: [URL] = []
                for provider in providers {
                    let file: URL? = await withCheckedContinuation { continuation in
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                    }
                    if let file { files.append(file) }
                }
                store.importSelectedSources(files)
                sheet = .importSounds
            }
            return true
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .stageKeysSetlistShare]) { result in
            switch result {
            case .success(let url):
                if url.pathExtension.lowercased()=="stagekeyssetlist" {
                    store.previewSetlistShare(url)
                    if store.pendingSetlistShare != nil { sheet = .setlists }
                } else if PerformanceStore.AutomaticSource.detect(url) == .nord { store.importSelectedSources([url], as: .nord); sheet = .importSounds }
                else if url.pathExtension.lowercased() == "json" { store.load(url) }
                else { store.message = "Choose a Worship Keys show (.stagekeyssetlist or .json). Use Import Sounds for instrument files." }
            case .failure(let error): store.message = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $exporting, document: SetlistShareFile(data: portableShowData), contentType: .stageKeysSetlistShare, defaultFilename: portableShowName) { result in
            if case .failure(let error) = result { store.message = error.localizedDescription }
        }
        .onChange(of: store.patch.id) { _ in sheet = nil; endMIDILearn() }
        .onChange(of: store.activeSnapshot) { _ in if sheet != nil { sheet=nil } }
        .environment(\.stageMIDILearning, learningMode)
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                #if os(macOS)
                store.releaseScreenNotes()
                #else
                store.panic()
                #endif
                store.save()
            }
        }
    }
    private var toolbar: some View {
        GeometryReader { geometry in
            let width = max(920, geometry.size.width)
            ScrollView(.horizontal, showsIndicators: false) {
                toolbarControls(width: width)
                    .frame(width: width, height: geometry.size.height)
            }
        }.frame(height: 58).background(StageTheme.toolbar, in: RoundedRectangle(cornerRadius: 10))
    }
    private func toolbarControls(width: CGFloat) -> some View {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Worship Keys").font(StageTheme.font(16, weight: .bold))
                    Text(store.setlist.name).font(StageTheme.font(11)).foregroundStyle(StageTheme.muted).lineLimit(1)
                }.frame(width: min(238, max(124, width * 0.12)), alignment: .leading)
                Button { sheet = .transpose } label: {
                    HStack(spacing: 0) {
                        VStack(spacing: 3) { Text("Play In").font(StageTheme.font(11)); Text(StageTheme.notes[store.patch.playIn]) }.frame(width: 49)
                        Divider().frame(height: 24)
                        VStack(spacing: 3) { Text("Hear In").font(StageTheme.font(11)); Text(StageTheme.notes[store.patch.hearIn]) }.frame(width: 49)
                    }.frame(height: 40)
                }.buttonStyle(StageButtonStyle(horizontalPadding: 0, verticalPadding: 0)).midiLearnControl(nil)
                Button { sheet = .tempo } label: {
                    Label("\(Int(store.performedTempo)) BPM", systemImage: "timer")
                }.buttonStyle(StageButtonStyle()).accessibilityLabel("Tempo, \(Int(store.performedTempo)) BPM").midiLearnControl(nil)
                Button { store.patchLock.toggle() } label: {
                    Image(systemName: store.patchLock ? "lock.fill" : "lock.open")
                }.buttonStyle(StageButtonStyle(selected: store.patchLock)).accessibilityLabel("Patch Lock").midiLearnControl(nil)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Button { store.notesMode = false } label: {
                        Text("Effects").frame(maxWidth: .infinity)
                    }.buttonStyle(StageButtonStyle(selected: !store.notesMode)).midiLearnControl(nil)
                    Button { store.notesMode = true } label: {
                        Text("Notes").frame(maxWidth: .infinity)
                    }.buttonStyle(StageButtonStyle(selected: store.notesMode)).midiLearnControl(nil)
                }.padding(3).frame(width: min(332, max(138, width * 0.17)))
                    .background(StageTheme.panel.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                Button { store.panic() } label: { Label("Panic", systemImage: "speaker.slash").frame(height: 20) }.buttonStyle(StageButtonStyle()).midiLearnControl(.panic)
                HStack(spacing: 9) {
                    VStack(alignment: .leading, spacing: 2) { Text("Master").foregroundStyle(.secondary); Text(StageTheme.db(store.master)).monospacedDigit() }.font(StageTheme.font(12, weight: .semibold)).fixedSize()
                    MasterFader(gain: $store.master)
                        .frame(width: min(200, max(96, width * 0.112)), height: 38)
                        .midiLearnControl(.master)
                }
                Spacer(minLength: 12)
                Button { sheet = .importSounds } label: { Image(systemName:"plus.circle.fill").frame(width: CGFloat(StageA11y.denseWidth(.importSounds)), height: CGFloat(StageA11y.denseHeight(.importSounds))).contentShape(Rectangle()) }.buttonStyle(StageButtonStyle(horizontalPadding: 0, verticalPadding: 0)).accessibilityLabel("Import Sounds")
                Button { if store.started { sheet = .settings } else { store.start() } } label: {
                    Group { if store.audioIsStarting { ProgressView().controlSize(.small) } else { Image(systemName: store.started ? "speaker.wave.2" : "power") } }.frame(width: 24, height: 24)
                }.buttonStyle(StageButtonStyle()).accessibilityLabel(store.started ? "Audio Settings" : store.audioIsStarting ? "Starting Audio" : "Start Audio").disabled(store.audioIsStarting)
                Button {
                    if learningMode { endMIDILearn() }
                    else { learningMode = true }
                } label: {
                    Image(systemName: "dot.scope")
                }.buttonStyle(StageButtonStyle(selected: learningMode)).accessibilityLabel("MIDI Learn").help("MIDI Learn")
                Menu {
                    Button { sheet = .settings } label: { Label("Settings", systemImage: "gearshape") }
                    Button { sheet = .setlists } label: { Label("Shows", systemImage: "list.bullet") }
                    Divider()
                    Button("Import Sounds…") { sheet = .importSounds }
                    Button("Import Show…") { importing = true }
                    Button("Export Show…") {
                        if let show = store.prepareSetlistShare() {
                            portableShowData = show.data
                            portableShowName = show.name
                            exporting = true
                        }
                    }
                    Button("Save Show") { store.save() }
                } label: {
                    Image("WorshipKeysMark").resizable().interpolation(.high).frame(width: 34, height: 34).frame(width: CGFloat(StageA11y.denseWidth(.mainMenu)), height: CGFloat(StageA11y.denseHeight(.mainMenu))).accessibilityLabel("Main Menu")
                }.menuStyle(.borderlessButton).fixedSize().modifier(StageControlSurface())
            }.foregroundStyle(StageTheme.ink).padding(.horizontal, 8)
    }
    /// The target includes the complete styled footprint. These labels already
    /// own their audited box, so the style adds no further padding or fill size.
    private var workspaceButtonBox: CGFloat {
        #if os(iOS)
        return CGFloat(StageA11y.workspaceButtonTarget(touch: true))
        #else
        return CGFloat(StageA11y.workspaceButtonTarget(touch: false))
        #endif
    }
    private var workspaceButtons: some View {
        HStack(spacing: 6) {
            Button { store.setSustain(!store.sustain) } label: { Image(systemName: "pedal.accelerator").frame(width: workspaceButtonBox, height: workspaceButtonBox) }.buttonStyle(StageButtonStyle(selected: store.sustain, horizontalPadding:0, verticalPadding:0)).accessibilityLabel("Sustain pedal").midiLearnControl(.sustain)
            Button { store.editRanges.toggle() } label: { Image(systemName: "rectangle.split.3x1").frame(width: workspaceButtonBox, height: workspaceButtonBox) }.buttonStyle(StageButtonStyle(selected: store.editRanges, horizontalPadding:0, verticalPadding:0)).accessibilityLabel("Edit keyboard layers").midiLearnControl(nil)
            Button { store.showRanges.toggle() } label: { Image(systemName: "pianokeys").frame(width: workspaceButtonBox, height: workspaceButtonBox) }.buttonStyle(StageButtonStyle(selected: store.showRanges, horizontalPadding:0, verticalPadding:0)).accessibilityLabel("Show keyboard ranges").midiLearnControl(nil)
        }
    }
    private var compactNavigation: some View {
        HStack {
            Button(store.setlist.name) { sheet = .setlists }.buttonStyle(StageButtonStyle())
            Picker("Patch", selection: Binding(get: { store.selected }, set: { store.choose($0) })) { ForEach(store.setlist.patches.indices, id: \.self) { Text(store.setlist.patches[$0].name).tag($0) } }.disabled(store.patchLock)
            patchMenu
            Button { sheet = .tonic } label: { Image(systemName: "waveform") }.buttonStyle(StageButtonStyle()).accessibilityLabel("Tonic Pad")
        }
    }
    private var sidebar: some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                Button { sheet = .setlists } label: { HStack { Text(store.setlist.name); Spacer(); Image(systemName: "chevron.right") }.padding(14) }.buttonStyle(.plain).font(.subheadline.bold()).background(StageTheme.raised.opacity(0.4))
                ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 1) {
                        if addingPatch {
                            Button { addingPatch=false;sheet = .newPatch } label: { Label("Create a New Patch",systemImage:"doc.badge.plus").frame(maxWidth:.infinity,alignment:.leading).padding(16) }.buttonStyle(.plain)
                            Button { addingPatch=false;sheet = .patchLibrary } label: { Label("Add a Patch from the Library",systemImage:"square.and.arrow.down").frame(maxWidth:.infinity,alignment:.leading).padding(16) }.buttonStyle(.plain)
                        } else {
                        ForEach(store.setlist.patches.indices, id: \.self) { i in
                            HStack {
                                Button { store.choose(i) } label: { Text(store.setlist.patches[i].name).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14) }.buttonStyle(.plain).disabled(store.patchLock).accessibilityAddTraits(i == store.selected ? .isSelected:[])
                                if i == store.selected { patchMenu }
                            }.font(StageTheme.font(14, weight: i == store.selected ? .bold : .regular)).padding(.horizontal, 13)
                                .background(i == store.selected ? StageTheme.raised.opacity(0.6) : Color.clear).id(store.setlist.patches[i].id)
                        }
                    }
                    }
                }
                .onAppear {DispatchQueue.main.async {reader.scrollTo(store.patch.id,anchor:.center)}}
                .onChange(of:store.patch.id){id in reader.scrollTo(id,anchor:.center)}
                .onChange(of:learningMode){_ in DispatchQueue.main.async {reader.scrollTo(store.patch.id,anchor:.center)}}
                }
                HStack {
                    Button("Prev") { store.choose(store.selected - 1) }.disabled(store.patchLock || store.selected == 0).midiLearnControl(.previousPatch)
                    Spacer()
                    Button { addingPatch.toggle() } label: { Image(systemName: "plus.square") }.disabled(store.patchLock).accessibilityLabel("Add Patch")
                    Spacer()
                    Button("Next") { store.choose(store.selected + 1) }.disabled(store.patchLock || store.selected == store.setlist.patches.count - 1).midiLearnControl(.nextPatch)
                }.font(.system(size: 13, weight: .semibold)).padding(13).background(StageTheme.raised.opacity(0.4))
            }.background(StageTheme.panel, in: RoundedRectangle(cornerRadius: 9)).clipShape(RoundedRectangle(cornerRadius: 9))
            TonicPanel(onSettings:{sheet = .tonic}).frame(height: 288)
        }
    }
    private func endMIDILearn() {
        store.learningTarget = nil
        learningMode = false
    }
    private var patchMenu: some View {
        Menu {
            Button("Patch Settings…") { sheet = .patch }
            Button("Duplicate Patch") { store.duplicate() }.disabled(store.patchLock)
            Button("Save Patch to Library") { _ = store.exportCurrentPatchToLibrary() }
            Button("Rename Patch…") { sheet = .renamePatch }.disabled(store.patchLock)
            Button("Remove Patch", role: .destructive) { store.removePatch() }.disabled(store.patchLock || store.setlist.patches.count < 2)
            Button("Save Setlist") { store.save() }
        } label: { Image(systemName: "ellipsis") }.frame(width: 24)
    }
    private var rack: some View {
        GeometryReader { g in
            let columns = min(15, max(1, Int((g.size.width + 8) / 166)))
            let columnWidth = min(190, max(158, (g.size.width - CGFloat(columns - 1) * 8) / CGFloat(columns)))
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(0..<15) { i in
                        SoundModule(index: i, open: { sheet = $0 })
                            .frame(width: columnWidth)
                    }
                }.padding(.bottom, 8)
            }
        }
    }
    private var snapshotStrip: some View {
        let count = max(5, store.patch.snapshots.count)
        return HStack(spacing: 5) {
            GeometryReader { geometry in
                let width = max(90, (geometry.size.width - CGFloat(count - 1) * 5) / CGFloat(count))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(0..<count, id: \.self) { i in
                            let snapshot = store.patch.snapshots.indices.contains(i) ? store.patch.snapshots[i] : nil
                            let populated = snapshot.map { !$0.isEmptySlot } ?? false
                            Button {
                                if let snapshot, populated { store.recall(snapshot) }
                            } label: {
                                VStack(spacing: 4) {
                                    Text(populated ? snapshot!.name : "Snapshot").lineLimit(1)
                                    Text(populated ? (snapshot!.beats.map { String(format: "%.1f beats", $0) } ?? "Default") : "\(i + 1)").font(.system(size: 11)).opacity(0.65)
                                }.padding(.horizontal, 8).frame(width: width, height: 32)
                            }.buttonStyle(StageButtonStyle(selected: populated && store.activeSnapshot == snapshot?.id, horizontalPadding: 0, verticalPadding: 5))
                                .accessibilityLabel(populated ? "Snapshot \(i + 1), \(snapshot!.name)" : "Snapshot \(i + 1), empty")
                                .midiLearnControl(populated ? .snapshot(i) : nil)
                                .help(populated ? "Recall snapshot. Use the context menu to edit or clear." : "Empty slot. Use Capture Snapshot to save the current mix here.")
                                .contextMenu {
                                    if populated {
                                        Button("Customize…") { sheet = .snapshot(i) }
                                        if i > 0 { Button("Move Left") { store.moveSnapshot(i, i - 1) } }
                                        Button("Clear", role: .destructive) { store.clearSnapshot(i) }
                                    }
                                    Button("Capture Current Mix") { store.captureSnapshot(i) }
                                }
                        }
                    }
                }
            }
            Menu {
                ForEach(0..<count, id: \.self) { i in Button("Capture into Slot \(i + 1)") { store.captureSnapshot(i) } }
                Button("Next Empty Slot") { store.saveSnapshot() }
            } label: { Image(systemName: "plus").frame(width: 34, height: 42) }
                .menuStyle(.borderlessButton).fixedSize()
                .frame(minWidth: 40, minHeight: 42).modifier(StageControlSurface()).accessibilityLabel("Capture Snapshot")
            if let undo = store.snapshotUndo {
                Button("Undo \(undo.action)") { store.undoSnapshotChange() }.buttonStyle(StageButtonStyle())
                    .accessibilityLabel("Undo \(undo.action)")
                    .help("Restore the snapshot that the last capture or clear replaced.")
            }
        }.frame(height: 44)
    }
    private var snapshotNotes: some View {
        Group {
            if let id = store.activeSnapshot, let i = store.patch.snapshots.firstIndex(where: { $0.id == id }) {
                let snapshot = store.patch.snapshots[i]
                Button { sheet = .note(i) } label: {
                    if snapshot.noteText.isEmpty { VStack(spacing: 8) { Image(systemName: "plus.square").font(.title); Text("Add Snapshot Note").font(StageTheme.font(20, weight: .bold)); Text("Notes are dynamically displayed based on the currently selected Snapshot").font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
                    else { Text(snapshot.noteText).font(StageTheme.font(22)).multilineTextAlignment(snapshot.alignment == 1 ? .center : snapshot.alignment == 2 ? .trailing : .leading).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: snapshot.alignment == 1 ? .center : snapshot.alignment == 2 ? .trailing : .leading).padding(20) }
                }.buttonStyle(.plain)
            } else { Text("Select a snapshot to view or add its note").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }.background(StageTheme.panel, in: RoundedRectangle(cornerRadius: 8))
    }
}
