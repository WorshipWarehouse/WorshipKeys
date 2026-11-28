import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct SettingsEditor: View {
    @EnvironmentObject var store: PerformanceStore
    @State private var section = "Audio"
    private let sections = ["Audio", "Flex Routing", "MIDI", "Tempo", "Performance", "Snapshots"]
    private let icons = ["Audio": "speaker.wave.2", "Flex Routing": "arrow.triangle.branch",
                         "MIDI": "pianokeys", "Tempo": "timer", "Performance": "slider.horizontal.3",
                         "Snapshots": "rectangle.on.rectangle"]

    var body: some View {
        EditorFrame(title: "Settings",width:960,height:760) {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 4) {
                    ForEach(sections, id: \.self) { item in
                        Button { section = item } label: {
                            HStack(spacing: 12) {
                                Image(systemName: icons[item] ?? "gear").frame(width: 20)
                                Text(item).font(StageTheme.font(13, weight: .semibold))
                                Spacer()
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(StageButtonStyle(selected: section == item)).accessibilityAddTraits(section == item ? .isSelected : [])
                    }
                    Spacer()
                }.padding(12).frame(width: 196).background(StageTheme.panel)
                Rectangle().fill(StageTheme.line).frame(width: 1).accessibilityHidden(true)

                Form {
                    if store.ratingsRecoveryRequired || store.favoritesRecoveryRequired || store.presetsRecoveryRequired {
                        Section("Personal Metadata Recovery") {
                            Text("Some saved ratings, favorites or personal effect presets could not be loaded. Their writes are blocked to preserve the original files.").foregroundStyle(.orange)
                            if store.ratingsRecoveryRequired {Button("Recover Previous Ratings") {store.recoverPreviousRatings()}}
                            if store.favoritesRecoveryRequired {Button("Recover Previous Favorites") {store.recoverPreviousFavorites()}}
                            if store.presetsRecoveryRequired {Button("Recover Previous Effect Presets") {store.recoverPreviousPresets()}}
                            Text("Restores the previous validated copy and retains damaged bytes. Current patches and active effects stay unchanged. If no valid recovery copy exists, restore your backup.").font(.caption)
                        }
                    }
                    if store.libraryRecoveryRequired {
                        Section("Sound Catalog Recovery") {
                            Text("The saved sound catalog could not be loaded. Catalog writes are blocked to preserve it.").foregroundStyle(.orange)
                            Button("Recover Previous Sound Catalog") { store.recoverPreviousLibrary() }
                            Text("Restores the previous catalog and retains the damaged file. Samples and current patches stay unchanged. If no valid copy exists, restore your library backup.").font(.caption)
                        }
                    }
                    if store.sessionRecoveryRequired || store.settingsRecoveryRequired {
                        Section("Session Recovery") {
                            Text(store.sessionSavedByNewerVersion
                                 ? "This session was saved by a newer StageKeys version. Update StageKeys to open it; automatic saves are blocked and the saved files are left unchanged."
                                 : "Saved data could not be loaded. Automatic saves are blocked to preserve the original files.").foregroundStyle(.orange)
                            if store.sessionSavedByNewerVersion {
                                Text("Recovering an older copy would replace the newer session, so it is not offered until StageKeys is updated.").font(.caption)
                            } else {
                                Button("Recover Previous Session") { store.recoverPreviousSession() }
                                Text("Restores the last known good copy and retains the damaged file. If no recovery copy exists, restore a portable backup or contact support.").font(.caption)
                            }
                        }
                    }
                    switch section {
                    case "Audio":
                        Section("Audio Output") {
                            #if os(macOS)
                            Picker("Device",selection:Binding(get:{store.audioStatus?.deviceID ?? 0},set:{store.selectAudioOutput($0)})) {
                                ForEach(store.audioOutputs) { output in Text(output.name).tag(output.id) }
                            }
                            #else
                            Text(store.audioStatus?.name ?? "System Output")
                            #endif
                            HStack { Text("Audio Status"); Spacer(); Text(store.audioStatusText).foregroundStyle(store.audioFailed ? .orange : .secondary) }
                            if store.audioFailed, let failure = store.audioFailureMessage {
                                Text(failure).font(.caption).foregroundStyle(.orange)
                                Button("Retry Audio") { store.start() }
                            }
                            if store.audioOperationInProgress {
                                Button("Stop Audio and Cancel Loading") { store.stopAudio() }
                            }
                            Toggle("Audio Running",isOn:Binding(get:{store.started},set:{if $0 {store.start()} else {store.stopAudio()}})).disabled(store.audioIsStarting)
                            Toggle("Bypass Master Limiter (Temporary)",isOn:$store.masterLimiterBypassed)
                            TimelineView(.periodic(from:.now,by:0.1)) { _ in
                                let reading=store.audio.outputMetrics
                                Text("Output sample peak \(reading.peakDB,specifier:"%.1f") dBFS · RMS \(reading.rmsDB,specifier:"%.1f") dBFS").monospacedDigit()
                                Text("Samples ≥ 0 dBFS: \(reading.overload) · invalid samples: \(reading.invalid)").font(.caption).foregroundStyle(reading.overload>0 || reading.invalid>0 ? .orange:.secondary)
                            }
                            Text("Measures the final mixed output after protection/headroom. Sample peak is not true peak. The system limiter does not expose gain reduction; no reduction value is inferred.").font(.caption).foregroundStyle(.secondary)
                            Text("For listening comparisons. The limiter returns on when StageKeys restarts; output headroom stays unchanged.").font(.caption).foregroundStyle(.secondary)
                            if let status=store.audioStatus {
                                Text("Sample Rate: \(Int(status.sampleRate)) Hz")
                                Text("Buffer: \(status.bufferFrames) samples · \(status.bufferMilliseconds,specifier:"%.1f") ms")
                                if status.canSetBuffer {
                                    Picker("Hardware Buffer",selection:Binding(get:{status.bufferFrames},set:{store.setAudioBuffer($0)})) {
                                        ForEach([UInt32(32),64,128,256,512,1024,2048].filter{$0>=status.minimumBufferFrames && $0<=status.maximumBufferFrames},id:\.self) { Text("\($0) samples").tag($0) }
                                    }
                                    Text("The hardware buffer may be shared with other audio apps.").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Button("Refresh Audio Devices") { store.refreshAudioDevices() }
                        }
                        if !store.unavailablePatchInstruments.isEmpty {
                            Section("Unavailable Patch Instruments") {
                                ForEach(store.unavailablePatchInstruments) { instrument in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Sound \(instrument.slot): \(instrument.name)")
                                        Text(instrument.reason).font(.caption).foregroundStyle(.orange)
                                    }
                                }
                                Text("Saved instrument settings remain in the patch. Stop audio to edit unavailable sounds, or install a compatible instrument and refresh before retrying.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Button("Refresh Instrument Availability") { store.refreshUnavailablePatchInstruments() }
                        Section("Audio Unit Recovery") {
                            if let status = store.pluginRecoveryStatus { Text(status).font(.caption).foregroundStyle(.orange) }
                            if store.blockedAudioUnits.isEmpty && store.pluginRecoveryStatus == nil {
                                Text("No blocked Audio Units are currently listed.").foregroundStyle(.secondary)
                            }
                            ForEach(store.blockedAudioUnits) { unit in
                                HStack {
                                    Text(unit.name).lineLimit(2)
                                    Spacer()
                                    Button("Allow Retry") { store.allowBlockedAudioUnit(unit.id) }
                                }
                            }
                            Text("Failed or interrupted instruments stay blocked until you allow another attempt. Allowing one instrument does not start audio or unblock the others. Then use Retry Audio or select the instrument again.").font(.caption).foregroundStyle(.secondary)
                            Button("Refresh Audio Unit Recovery") { store.refreshBlockedAudioUnits() }
                        }
                        Section("Shared Hall Reverb") { Slider(value:$store.reverb,in:0...65);Text("Wet Mix: \(Int(store.reverb)) %") }
                        Section("Shared Send Hall") {
                            Slider(value:$store.sharedHallReturn,in:0...1).accessibilityLabel("Shared Hall Return")
                            Text("Return Level: \(Int(store.sharedHallReturn*100)) %")
                            Text("One fully wet Large Hall receives each sound's Shared Hall Send, after its fader and pan. It does not replace imported source buses automatically.").font(.caption).foregroundStyle(.secondary)
                        }
                        Section("Local Diagnostics") {
                            Button("Copy Support Diagnostics") { store.copySupportDiagnostics() }
                            Text("Copies app version, audio rate/buffer, reported latency, detected output-pair count, MIDI/sound counts, limiter state and the last audio-change failure. No automatic upload. Device names, paths, samples, setlists and plug-in state are excluded.").font(.caption).foregroundStyle(.secondary)
                            Button(store.audioCheckRecording ? "Stop Audio Check" : "Record 30-Second Audio Check") {
                                if store.audioCheckRecording { store.stopAudioCheck() } else { store.startAudioCheck() }
                            }
                            Text("Audio checks record your performance to a local file only. Share a recording only when you choose to.").font(.caption).foregroundStyle(.secondary)
                        }
                    case "Flex Routing":
                        Section("Selected Output") {
                            Text(store.audioStatus?.name ?? "No audio output is selected.")
                            Text(store.selectedOutputChannels.map { "\($0) reported output channels" } ?? "Output channel count unavailable")
                            #if os(macOS)
                            Text(store.runningOutputRoutingSummary).font(StageTheme.font(13)).foregroundStyle(StageTheme.muted)
                            if let notice = store.outputRoutingNotice { Text(notice).foregroundStyle(.orange) }
                            #else
                            Text(store.outputRoutingState.message)
                            #endif
                        }
                        #if os(macOS)
                        Section("Routing Mode") {
                            ForEach(FlexRoutingMode.allCases) { mode in
                                Button { store.setOutputRoutingMode(mode) } label: {
                                    Label(mode.title, systemImage: (store.outputRoutingMode ?? .stereo) == mode ? "largecircle.fill.circle" : "circle")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(StageButtonStyle(selected: (store.outputRoutingMode ?? .stereo) == mode))
                                    .disabled(store.audioOperationInProgress ||
                                        (mode != .stereo && FlexOutputLayout(mode: mode, channels: store.selectedOutputChannels) == nil))
                            }
                            Text("Mono split uses outputs 1 and 2. Separate stereo uses 1–2 for keys and 3–4 for pad. A two-channel device shares a stereo mix in Stereo mode.")
                                .font(StageTheme.font(12)).foregroundStyle(StageTheme.muted)
                        }
                        if store.outputRoutingMode == .perSound {
                            Section("Current Patch") {
                                ForEach(store.patch.layers.indices.filter { store.patch.layers[$0].external != nil && store.patch.layers[$0].midiDestinationID == nil }, id: \.self) { index in
                                    let layer = store.patch.layers[index]
                                    let saved = layer.channelSettings.hardwareOutputPair ?? 0
                                    Picker(layer.name, selection: Binding(get: { saved }, set: { value in
                                        var edited = store.patch.layers[index]
                                        edited.channelSettings.hardwareOutputPair = value == 0 ? nil : value
                                        store.commitLayer(index, edited)
                                    })) {
                                        ForEach(store.hardwareSoundPairs) { pair in
                                            Text(pair.title).tag(pair.index)
                                        }
                                        if !store.hardwareSoundPairs.contains(where: { $0.index == saved }) {
                                            Text(FlexOutputPair(index: saved).title + " unavailable").tag(saved)
                                        }
                                    }.disabled(store.patchLock || store.audioOperationInProgress || store.hardwareSoundPairs.isEmpty)
                                    if saved > 0 && !store.hardwareSoundPairs.contains(where: { $0.index == saved }) {
                                        Text("This assignment is saved. Playback uses the keys mix until the assigned output is available.")
                                            .font(StageTheme.font(12)).foregroundStyle(.orange)
                                    }
                                }
                                Text("Shared effect returns use the main keys mix. Interfaces with six or more outputs provide additional pairs for individual sounds.")
                                    .font(StageTheme.font(12)).foregroundStyle(StageTheme.muted)
                            }
                        }
                        #endif
                    case "Tempo":
                        Section("Effect Tempo") {
                            Toggle("Follow external MIDI clock", isOn: $store.metronomeSettings.followsMIDIClock)
                            Text("Current tempo \(Int(store.performedTempo)) BPM")
                            Text("Tempo controls time-based audio and MIDI effects.").font(.caption).foregroundStyle(.secondary)
                        }
                    case "MIDI":
                        Section("MIDI Keyboards · Automatic Connection") {
                            Text(store.midiStatus).font(.headline)
                            if store.midiSources.isEmpty { Text("Power on your keyboard and connect its USB-MIDI port with a data cable. It connects automatically as soon as the operating system detects it.").font(.caption).foregroundStyle(.secondary) }
                            ForEach(store.midiSources) { source in
                                HStack { Image(systemName: source.connected ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(source.connected ? .green : .orange); Text(source.name); Spacer(); Text(source.connected ? "Connected" : "Connecting…").foregroundStyle(.secondary) }
                            }
                            ForEach(store.midiDevices.filter { !$0.online }) { device in
                                HStack { Image(systemName: "cable.connector.slash").foregroundStyle(.secondary); Text(device.name); Spacer(); Text("Offline").foregroundStyle(.secondary) }
                            }
                            HStack { Button("Refresh Devices") { store.refreshMIDI() }; Button("Plug and Play Defaults") { store.automaticMIDI() } }
                        }
                        Section("Primary MIDI Controller") { midiSourcePicker("Device",selection:$store.primarySourceID); midiChannelPicker(selection:$store.midiChannel) }
                        Section("Secondary MIDI Controller") { midiSourcePicker("Device",selection:$store.secondarySourceID); midiChannelPicker(selection:$store.secondaryChannel) }
                        Section("Velocity") {
                            Stepper("Minimum: \(store.velocityMinimum)",value:$store.velocityMinimum,in:0...store.velocityMaximum)
                            Stepper("Maximum: \(store.velocityMaximum)",value:$store.velocityMaximum,in:store.velocityMinimum...127)
                        }
                        Section("MIDI Outputs") {
                            if store.midiDestinations.isEmpty { Text("No MIDI outputs are available. Connect an interface or create an IAC bus in Audio MIDI Setup.").font(.caption).foregroundStyle(.secondary) }
                            ForEach(store.midiDestinations) { destination in
                                HStack {
                                    Image(systemName: destination.virtual ? "rectangle.connected.to.line.below" : destination.online ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(destination.virtual ? StageTheme.selected : destination.online ? .green : .orange)
                                    Text(destination.name)
                                    Spacer()
                                    if !destination.online { Text("Offline").foregroundStyle(.secondary) }
                                    Button("Test") { store.testMIDIDestination(destination.id) }.disabled(!destination.online)
                                }
                            }
                            Button("Refresh MIDI Outputs") { store.refreshMIDIDestinations() }
                            Text("Choose an output per sound in Sound Settings. Do not route a destination back into a StageKeys input; a loopback driver can otherwise repeat notes and controllers.").font(.caption).foregroundStyle(.secondary)
                        }
                        #if os(macOS)
                        Section("Bluetooth / Network MIDI") {
                            Text("Connect Bluetooth or network controllers in Audio MIDI Setup, then assign them above.").font(.caption)
                            Button("Open Audio MIDI Setup") { store.openAudioMIDISetup() }
                        }
                        #endif
                        Section("MIDI Monitor") {
                            if store.midiLog.isEmpty { Text("Play a key or press a pedal to verify incoming MIDI").foregroundStyle(.secondary) }
                            ForEach(Array(store.midiLog.enumerated()), id: \.offset) { _, line in Text(line).font(.system(.caption, design: .monospaced)) }
                            Button("Clear Log") { store.midiLog = [] }
                        }
                    case "Performance":
                        Toggle("Disable Silenced Sounds", isOn: $store.disableSilent)
                        Text("When enabled, muted modules and modules with their fader fully down do not create new voices.").font(.caption).foregroundStyle(.secondary)
                        Toggle("On-Screen Keyboard Playable", isOn: $store.keyboardPlayable)
                        Toggle("Display Played Notes", isOn: $store.showPlayedNotes)
                        Text("Screen playability does not disable your MIDI controller. Hiding played notes only changes key highlights.").font(.caption).foregroundStyle(.secondary)
                        Toggle("Show Layer Ranges", isOn: $store.showRanges)
                        Toggle("Dynamic MIDI Output Ranges", isOn: $store.dynamicMIDIRanges)
                        Text("Dynamic ranges show the span of active output notes after MIDI effects and transposition. The span can include unplayed pitches. Sustain and audio tails are excluded.").font(.caption).foregroundStyle(.secondary)
                        Toggle("Per-Sound Meters", isOn: $store.showSoundMeters)
                        Text("Optional sample-peak meters at each loaded external instrument channel after its fader/pan and before the shared reverb and master limiter. They are not true-peak or loudness meters.").font(.caption).foregroundStyle(.secondary)
                        Text("192 synth voices are shared by all 15 modules and the tonic pad. Each original synth module has its own voice limit in Sound Settings. Imported instruments manage their own polyphony.").font(.caption).foregroundStyle(.secondary)
                    default:
                        Section("Default Transition") { Slider(value: $store.transition, in: 0...15, step: 0.1); Text("\(store.transition, specifier: "%.1f") seconds") }
                        Text("Right-click a snapshot to customize, capture into it, reorder, or clear it. Touch devices use a long press.").font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(StageButtonStyle()).formStyle(.grouped)
            }.onAppear { store.refreshAudioDevices(); store.refreshBlockedAudioUnits(); store.refreshUnavailablePatchInstruments() }
                .onChange(of: store.patch.id) { _ in store.refreshUnavailablePatchInstruments() }
                .onDisappear { store.save() }
        }
    }
    private func midiSourcePicker(_ title: String, selection: Binding<Int32>) -> some View {
        Picker(title,selection:selection) {
            Text("All devices").tag(Int32(-1)); Text("None").tag(Int32(-2))
            ForEach(store.midiSourceNames.keys.sorted(),id:\.self) { id in
                Text((store.midiSourceNames[id] ?? "MIDI Device") + (store.midiSources.contains(where:{$0.id==id && $0.connected}) ? "" : " · Not Connected")).tag(id)
            }
        }
    }
    private func midiChannelPicker(selection: Binding<Int>) -> some View {
        Picker("Channel",selection:selection) { Text("All Channels").tag(-1); ForEach(0..<16) { Text("Channel \($0+1)").tag($0) } }
    }

}
struct SetlistBrowser: View {
    @EnvironmentObject var store: PerformanceStore
    @Environment(\.dismiss) var dismiss
    @Binding var importing: Bool
    @Binding var exporting: Bool
    @State private var search = ""
    @State private var order = SetlistBrowserOrder.recent
    @State private var templateID: UUID?
    @State private var templateName = ""
    @State private var creationError: String?
    @State private var shareData: Data?
    @State private var shareName = "Setlist"
    @State private var sharing = false
    private var entries: [SetlistLibraryDescriptor] { order.entries(store.savedSetlists, search: search, recents: store.recentSetlistIDs) }
    @State private var renameID: UUID?
    @State private var renameName = ""
    var body: some View {
        EditorFrame(title:"Setlists",width:800) {
            HStack {
                Button { store.createLocalSetlist() } label: { Label("New Setlist",systemImage:"plus") }.buttonStyle(StageButtonStyle())
                TextField("Search Setlists",text:$search).textFieldStyle(.roundedBorder)
                Picker("Sort Setlists", selection: $order) {
                    ForEach(SetlistBrowserOrder.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().pickerStyle(.menu).frame(width:170).accessibilityLabel("Sort Setlists")
                Button { store.clearRecentSetlists() } label: { Image(systemName:"clock.arrow.circlepath").frame(width:18) }
                    .buttonStyle(StageButtonStyle())
                    .disabled(store.recentSetlistIDs.isEmpty)
                    .help("Forget the recently opened order; no setlist is deleted")
                    .accessibilityLabel("Clear Recently Opened History")
                Menu("Import / Export") {
                    Button("Import Setlist…") { dismiss(); DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { importing=true } }
                    Button("Export Current Setlist…") { store.save(); dismiss(); DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { exporting=true } }
                    Button("Share Current Setlist…") { shareSetlist(nil) }
                    Button("Copy Share Link") { copyShareLink(nil) }
                }
            }.padding(.horizontal,20).padding(.bottom,12)
            if let creationError { Text(creationError).font(.caption).foregroundStyle(.orange).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,20).padding(.bottom,8) }
            ScrollView {
                LazyVStack(spacing:8) {
                    ForEach(entries) { entry in
                        HStack {
                            Button { store.openLocalSetlist(entry.id) } label: {
                                HStack(spacing:12) {
                                    Image(systemName:entry.id == store.currentSetlistID ? "checkmark.circle.fill" : "music.note.list")
                                    VStack(alignment:.leading,spacing:4) { Text(entry.name).font(StageTheme.font(16,weight:.semibold)); Text("\(entry.patchCount) patches").font(.caption).foregroundStyle(.secondary) }
                                    Spacer()
                                }.padding(14)
                            }.buttonStyle(StageButtonStyle(selected:entry.id == store.currentSetlistID)).accessibilityValue(entry.id == store.currentSetlistID ? "Current setlist" : "Saved setlist")
                            Menu {
                                Button("Rename…") { renameName=entry.name; renameID=entry.id }
                                Button("Use as Template…") { creationError=nil; templateName=String(entry.name.prefix(195))+" Copy"; templateID=entry.id }
                                Button("Remove from Recently Opened") { store.removeRecentSetlist(entry.id) }
                                    .disabled(!store.recentSetlistIDs.contains(entry.id))
                                Button("Duplicate") { store.duplicateLocalSetlist(entry.id) }
                                Button("Share…") { shareSetlist(entry.id) }
                                Button("Copy Share Link") { copyShareLink(entry.id) }
                                Button("Move to Trash",role:.destructive) { store.archiveLocalSetlist(entry.id) }.disabled(entry.id == store.currentSetlistID)
                            } label: { Image(systemName:"ellipsis").frame(width:36,height:44) }.accessibilityLabel("Options for \(entry.name)")
                        }
                    }
                    if entries.isEmpty {
                        Text(store.savedSetlists.isEmpty ? (store.setlistLibraryIssues.isEmpty ? "No saved setlists yet." : "No readable saved setlists.") : "No setlists match your search.").foregroundStyle(.secondary).padding()
                    }
                    if !store.archivedSetlists.isEmpty {
                        DisclosureGroup("Trash · \(store.archivedSetlists.count) setlists") {
                            ForEach(store.archivedSetlists) { entry in HStack { Text(entry.name); Spacer(); Button("Restore") { store.restoreLocalSetlist(entry.token) } }.padding(10) }
                        }.padding(14)
                    }
                    ForEach(Array(store.setlistLibraryIssues.enumerated()),id:\.offset) { _, issue in
                        HStack(spacing:12) {
                            Text("\(issue.fileName): \(issue.message)").font(.caption).foregroundStyle(.orange).frame(maxWidth:.infinity,alignment:.leading)
                            if issue.recoverable, let id=issue.fileID {
                                Button("Restore Previous Copy") { store.recoverPreviousSetlist(id) }
                                    .buttonStyle(StageButtonStyle())
                                    .help("Restore the last validated copy of this setlist. The damaged file is retained.")
                                    .accessibilityLabel("Restore the previous copy of \(issue.fileName)")
                            }
                        }
                    }
                }.padding(.horizontal,20)
            }
            HStack { Text("Stored on this device").font(.caption).foregroundStyle(.secondary); Spacer(); Button("Done") { store.save(); dismiss() }.buttonStyle(StageButtonStyle(selected:true)) }.padding(20)
        }.onAppear { store.save(); store.refreshSetlists() }
        .sheet(item: $store.pendingSetlistShare, onDismiss: { store.dismissSetlistShare() }) { plan in
            SetlistShareImportView(plan: plan).environmentObject(store)
        }
        .fileExporter(isPresented: $sharing, document: SetlistShareFile(data: shareData ?? Data()), contentType: .stageKeysSetlistShare, defaultFilename: shareName) { result in
            if case .failure(let error) = result { creationError = error.localizedDescription }
        }
        .alert(templateID == nil ? "Rename Setlist" : "New Setlist from Template",isPresented:Binding(get:{renameID != nil || templateID != nil},set:{if !$0 {renameID=nil;templateID=nil}}),presenting:templateID ?? renameID) { id in
            if templateID != nil {
                TextField("Name (1–200 characters)",text:$templateName)
                Button("Create Copy") {
                    if store.createLocalSetlistFromTemplate(id,name:templateName) != nil { search=""; order = .updated }
                    else { creationError=store.message ?? "Could not create this setlist. Refresh and try again."; store.message=nil }
                    templateID=nil
                }.disabled(templateName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || templateName.trimmingCharacters(in:.whitespacesAndNewlines).count > 200)
            } else {
                TextField("Name",text:$renameName)
                Button("Save") { store.renameLocalSetlist(id,name:renameName); renameID=nil }
            }
            Button("Cancel",role:.cancel) { renameID=nil;templateID=nil }
        } message: { _ in
            if templateID != nil { Text("Saves an independent local setlist. Your current setlist keeps playing; referenced sounds are shared.") }
        }
    }
    private func shareSetlist(_ id: UUID?) {
        guard let share = store.prepareSetlistShare(id: id) else { return }
        shareData = share.data
        let name = share.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        shareName = name.isEmpty ? "Setlist" : name
        sharing = true
    }
    private func copyShareLink(_ id: UUID?) {
        guard let url = store.prepareSetlistShareLink(id: id) else { return }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        #else
        UIPasteboard.general.string = url.absoluteString
        #endif
        store.message = "Setlist share link copied. It opens StageKeys on a device with the app installed."
    }
}
/// Review an untrusted package before anything is written or activated. Save and
/// Load is disabled while a known dependency is unavailable; Save to Library is
/// always offered so the setlist document is not lost.
struct SetlistShareImportView: View {
    @EnvironmentObject var store: PerformanceStore
    let plan: SetlistShareImportPlan
    var body: some View {
        EditorFrame(title: "Setlist Share", width: 680) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(plan.proposedName).font(StageTheme.font(20, weight: .semibold))
                    Text("\(plan.setlist.patches.count) patches · portable package version \(plan.package.version)")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("This package contains the setlist graph and authored metadata only. Samples, plug-ins and vendor content are not included.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !plan.missingDependencies.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Unavailable on this device").font(StageTheme.font(14, weight: .semibold)).foregroundStyle(.orange)
                            ForEach(plan.missingDependencies) { missing in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(missing.dependency.name) · \(missing.dependency.kindTitle)")
                                        .font(StageTheme.font(13, weight: .semibold))
                                    Text(missing.reason).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if !plan.collisions.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Identity conflicts resolved").font(StageTheme.font(14, weight: .semibold))
                            ForEach(plan.collisions, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if !plan.warnings.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Limits").font(StageTheme.font(14, weight: .semibold))
                            ForEach(plan.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if store.patchLock { Text("Unlock patches to load an imported setlist.").font(.caption).foregroundStyle(.orange) }
                    if store.sessionRecoveryRequired || store.settingsRecoveryRequired {
                        Text("Recover the previous session in Settings before loading an imported setlist.").font(.caption).foregroundStyle(.orange)
                    }
                    HStack {
                        Button("Save and Load") { store.completeSetlistShare(.saveAndLoad) }
                            .buttonStyle(StageButtonStyle(selected: true))
                            .disabled(!plan.canActivate || store.patchLock || store.sessionRecoveryRequired || store.settingsRecoveryRequired)
                        Button("Save to Library") { store.completeSetlistShare(.saveToLibrary) }
                            .buttonStyle(StageButtonStyle())
                        Spacer()
                        Button("Cancel", role: .cancel) { store.dismissSetlistShare() }
                            .buttonStyle(StageButtonStyle())
                    }
                }.padding(20)
            }
        }
    }
}
struct MIDILearnView: View {
    @EnvironmentObject var store: PerformanceStore
    @Environment(\.dismiss) var dismiss
    var body: some View {
        EditorFrame(title: "MIDI Learn") {
            VStack(alignment: .leading, spacing: 18) {
                Text("\(store.deviceCount) connected MIDI source(s) · \(store.midiChannel < 0 ? "All channels" : "Channel \(store.midiChannel+1)")").font(.caption).foregroundStyle(.secondary)
                Text(store.learning == nil ? "Select a sound level, then move a hardware knob or fader." : "Move a MIDI knob or fader for Sound \(store.learning!+1)…").font(.headline)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 12) {
                        ForEach(0..<15) { i in
                            VStack(spacing: 8) {
                                Text("Sound \(String(format: "%02d", i+1))").font(.subheadline.bold())
                                Text(store.patch.layers[i].loaded ? store.patch.layers[i].name : "Empty module").font(.caption).foregroundStyle(.secondary)
                                Button(store.learning == i ? "Listening…" : "Learn Level") { store.learning = store.learning == i ? nil : i }.buttonStyle(StageButtonStyle(selected: store.learning == i))
                                Text(store.setlist.assignments.first(where: { $0.value == i }).map { "CC \($0.key)" } ?? "Unassigned").font(.caption.monospacedDigit())
                                Button("Clear") { store.setlist.assignments = store.setlist.assignments.filter { $0.value != i }; store.save() }.font(.caption).buttonStyle(.plain)
                            }.frame(maxWidth: .infinity).padding(12).background(StageTheme.panel, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                Text("CC1 controls Tone modulation; CC64 controls sustain. Panic uses CC120/123. These controls are reserved. Button/snapshot MIDI Learn is not yet implemented.").font(.caption).foregroundStyle(.secondary)
                Button("Done") { store.learning = nil; store.save(); dismiss() }.buttonStyle(StageButtonStyle(selected: true))
            }.padding(20).onDisappear { store.learning = nil }
        }
    }
}
