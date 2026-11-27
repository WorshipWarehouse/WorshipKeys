import SwiftUI
import UniformTypeIdentifiers

struct SoundImportView:View {
    @EnvironmentObject private var store:PerformanceStore
    private enum ImportChoice { case file, library, samples, mainStage, mainStageSamples, nordProgram, ableton, abletonSamples, backup }
    @State private var choosing=false
    @State private var choice:ImportChoice = .file
    @State private var pending:URL?
    @State private var status:String?
    @State private var stripSelection:Set<String>?
    @State private var nordStripSelection:Set<String>?
    @State private var abletonSelection:Set<String>?
    @State private var concertSelection=""
    @State private var abletonPackSelection=""
    @State private var portableSelection:Set<String>?
    @State private var effectRequest:MainStageEffectSelectionRequest?
    private var concertCard:some View {
        Group {
            if let preview=store.mainStageConcertPreview {
                VStack(alignment:.leading,spacing:12) {
                    Text("MainStage Concert · "+preview.inventory.name).font(.headline)
                    Text("Choose one performance. Other patches remain alternatives. Parent instruments stay independent; shared buses and master processing remain separate for review.").font(.caption)
                    Picker("Performance patch",selection:$concertSelection) {
                        Text("Choose a performance…").tag("")
                        ForEach(preview.inventory.performances) {entry in
                            Text((entry.ancestors.map{URL(fileURLWithPath:$0).deletingPathExtension().lastPathComponent}+[entry.name]).joined(separator:" › ")).tag(entry.id)
                        }
                    }
                    ForEach(preview.inventory.entries.filter{$0.issue != nil}) {entry in
                        Text(entry.name+": "+(entry.issue ?? "Unavailable alternative")).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("The complete original concert is retained. Review instruments and processing before conversion; selecting a performance does not change the current patch.").font(.caption)
                    Button("Review Selected Performance") {store.prepareMainStageConcert(concertSelection)}.buttonStyle(StageButtonStyle()).disabled(store.libraryImportBusy || !preview.inventory.performances.contains{$0.id==concertSelection})
                }.padding(18).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:10))
            }
        }.onChange(of:store.mainStageConcertPreview?.id){_ in concertSelection=""}
    }
    private var abletonPackCard:some View {
        Group {
            if let draft=store.abletonPackPreview {
                VStack(alignment:.leading,spacing:12) {
                    Text("Ableton Pack").font(.headline)
                    Text("Choose one preset or set. These are alternatives; they will not be layered automatically. Supported instruments become separate strips in the next review.").font(.caption)
                    Picker("Preset or set",selection:$abletonPackSelection) {
                        Text("Choose an alternative…").tag("")
                        ForEach(draft.inventory.choices.filter(\.selectable)) {member in Text(member.name).tag(member.id)}
                    }
                    ForEach(draft.inventory.members.filter{$0.issue != nil}) {member in Text(member.name+": "+(member.issue ?? "Unavailable")).font(.caption).foregroundStyle(.secondary)}
                    Text("The complete original pack is retained with your import. Missing, ambiguous or unsupported sounds stay visible. Audio and effects translations are selective.").font(.caption)
                    Button("Review Selected Ableton Sources") {store.prepareAbletonPack(abletonPackSelection);abletonSelection=nil;status=nil}.buttonStyle(StageButtonStyle()).disabled(!draft.inventory.choices.contains{$0.id==abletonPackSelection && $0.selectable})
                    Button("Discard Pack Selection") {store.discardAbletonPack()}.buttonStyle(StageButtonStyle())
                }.padding(18).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:10))
            }
        }.onChange(of:store.abletonPackPreview?.id){_ in abletonPackSelection=""}
    }
    private var abletonCard:some View {
        Group {
            if let plan=store.abletonDeconstruction {
                VStack(alignment:.leading,spacing:12) {
                    Text("Ableton · "+plan.document.name).font(.headline)
                    Text("Playable instruments are saved in your library. Review the recovered sources before creating a performance patch. Unresolved sources stay silent; rack effects, macros and unsupported behavior remain in the source archive.").font(.caption)
                    ForEach(plan.document.sources) {source in
                        VStack(alignment:.leading,spacing:4) {
                            if source.role == .instrument {
                                Text(plan.document.intendedStripLabel(for:source.id,including:abletonSelection)).font(.caption)
                                Toggle(source.name+" · "+source.compatibilityTitle,isOn:Binding(get:{abletonSelection?.contains(source.id) ?? true},set:{on in
                                    var ids=abletonSelection ?? Set(plan.document.sources.filter{$0.role == .instrument}.map(\.id))
                                    if on {ids.insert(source.id)} else {ids.remove(source.id)};abletonSelection=ids
                                }))
                            } else {Text(source.name+(source.role == .master ? " · master context retained":" · shared context retained")).font(.headline)}
                            if let state=source.stripState {Text("Keys \(state.low)–\(state.high) · \(StageTheme.db(state.gain)) · Pan \(String(format:"%.2f",state.pan))").font(.caption)}
                            ForEach(Array(source.findings.enumerated()),id:\.offset){_,note in Text(note).font(.caption)}
                            SourceComponentReport(source:source,report:plan.document)
                        }
                    }
                    if !plan.document.sources.contains(where:{$0.role == .instrument}) {Text("No instrument sources recovered. Original track metadata is retained; no playable patch can be created.").font(.caption)}
                    ForEach(Array(plan.document.findings.enumerated()),id:\.offset){_,note in Text(note).font(.caption).foregroundStyle(.secondary)}
                    ReviewedSharedHallControls(plan:plan,reviewSource:.ableton)
                    Text("Choose 1–15 instruments. Omitted source metadata is retained; tonic slots are separate.").font(.caption)
                    Button("Create Patch with Reviewed Ableton Strips") {store.assembleAbletonStrips(including:abletonSelection)}.buttonStyle(StageButtonStyle()).disabled(store.patchLock || store.libraryImportBusy || !(1...15).contains(abletonSelection?.count ?? plan.document.sources.filter{$0.role == .instrument}.count))
                }.padding(18).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:10))
            }
        }
    }
    private var nordProgramCard:some View {
        Group {
            if let preview=store.nordProgramPreview {
                VStack(alignment:.leading,spacing:12) {
                    Text("Nord Stage 4 · "+preview.plan.document.name).font(.headline)
                    Text("Each section is a separate instrument strip. Programs contain references, not playable Nord audio. Choose an authorized library replacement explicitly, or retain a silent unresolved source. Shared organ effects remain separate.").font(.caption)
                    ForEach(preview.plan.document.sources) {source in
                        VStack(alignment:.leading,spacing:4) {
                            if source.role == .instrument {
                                Text(preview.plan.document.intendedStripLabel(for:source.id,including:nordStripSelection)).font(.caption)
                                Toggle(source.name+" · "+source.compatibilityTitle,isOn:Binding(get:{nordStripSelection?.contains(source.id) ?? true},set:{selected in
                                    var ids=nordStripSelection ?? Set(preview.plan.document.sources.filter{$0.role == .instrument}.map(\.id))
                                    if selected {ids.insert(source.id)} else {ids.remove(source.id)};nordStripSelection=ids
                                }))
                                Picker("Replacement for "+source.name,selection:Binding(get:{store.nordProgramReplacements[source.id] ?? ""},set:{store.setNordProgramReplacement(source.id,$0.isEmpty ? nil:$0)})) {
                                    Text("Unresolved — keep original descriptor").tag("")
                                    ForEach(store.librarySounds.filter{$0.sound != nil}) {entry in Text(entry.name).tag(entry.id)}
                                }
                            } else {Text(source.name+" · shared processing retained").font(.headline)}
                            if let state=source.stripState {Text("Keys \(state.low)–\(state.high) · \(StageTheme.db(state.gain)) · \(state.muted ? "Inactive":"Active") in saved scene").font(.caption)}
                            ForEach(Array(source.findings.enumerated()),id:\.offset){_,note in Text(note).font(.caption)}
                            ForEach((source.components ?? []).filter{source.role == .instrument && $0.kind == .processor && $0.effect != nil}) {component in
                                Toggle("Use approximate "+(component.effect?.title ?? component.name),isOn:Binding(get:{store.nordProgramEffects[source.id]?.contains(component.id) ?? false},set:{store.selectNordProgramEffect(source.id,component.id,$0)}))
                                Text(component.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            SourceComponentReport(source:source,report:preview.plan.document)
                        }
                    }
                    Text("Choose up to three native audio effects per section; EQ uses its dedicated controls. Unselected processors remain archived. These are explicit approximations, not verified Nord sound matches.").font(.caption)
                    ReviewedSharedGraphControls(plan:preview.plan,reviewSource:.nord)
                    ReviewedSharedHallControls(plan:preview.plan,reviewSource:.nord)
                    Button("Create Patch with Reviewed Nord Sections") {store.assembleNordProgram(including:nordStripSelection)}.buttonStyle(StageButtonStyle()).disabled(store.patchLock || store.libraryImportBusy || !(1...15).contains(nordStripSelection?.count ?? preview.plan.document.sources.filter{$0.role == .instrument}.count))
                }.padding(18).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:10))
            }
        }
    }
    var body:some View {
        EditorFrame(title:"Import Sounds",width:780,height:760) {
            ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack(spacing:18) {
                    ZStack {
                        RoundedRectangle(cornerRadius:12).fill(StageTheme.selected.opacity(0.16))
                        Image(systemName:"square.and.arrow.down.on.square.fill").font(.system(size:34,weight:.semibold)).foregroundStyle(StageTheme.selected)
                    }.frame(width:72,height:72)
                    VStack(alignment:.leading,spacing:5) {
                        Text("Build your sound library").font(StageTheme.font(23,weight:.bold))
                        Text("Choose a source below. StageKeys keeps original sample files in place and records conversion notes when a MainStage feature needs attention.").font(StageTheme.font(12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    Spacer(minLength:0)
                    VStack(alignment:.trailing,spacing:3) {
                        Text("\(store.librarySounds.count)").font(StageTheme.font(24,weight:.bold)).monospacedDigit()
                        Text(store.librarySounds.count == 1 ? "installed sound":"installed sounds").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(20).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:12)).overlay {RoundedRectangle(cornerRadius:12).stroke(.white.opacity(0.06))}

                Text("IMPORT FROM").font(StageTheme.font(11,weight:.bold)).tracking(1.2).foregroundStyle(.secondary)
                LazyVGrid(columns:[GridItem(.flexible(),spacing:12),GridItem(.flexible(),spacing:12)],spacing:12) {
                    ImportSourceCard(icon:"pianokeys",title:"MainStage",detail:"Concert, patch or channel strip · choose the effects that fill StageKeys’ visible slots",accent:StageTheme.selected){choice = .mainStage;choosing=true}
                    ImportSourceCard(icon:"waveform.badge.plus",title:"Instrument File",detail:"StageKeys Sampler, EXS, AUPRESET, experimental Nord NPNO/Stage 4 bundle or decoded UWKNORD program, audio file or supported sound bank · select several audio files at once",accent:StageTheme.colors[1]){choice = .file;choosing=true}
                    ImportSourceCard(icon:"folder.badge.plus",title:"Sampler Folder",detail:"Scan a folder for EXS and AUPRESET instruments with their original samples",accent:StageTheme.colors[2]){choice = .library;choosing=true}
                    ImportSourceCard(icon:"square.stack.3d.up",title:"Ableton",detail:"ALP pack, ALS, ADG or ADV · selective sampler sources with original hierarchy and compatibility notes",accent:StageTheme.colors[4]){choice = .ableton;choosing=true}
                    ImportSourceCard(icon:"pianokeys.inverse",title:"Nord Program",detail:"Stage 4 section report · review sources and choose authorized replacement sounds",accent:StageTheme.colors[4]){choice = .nordProgram;choosing=true}
                    ImportSourceCard(icon:"shippingbox.fill",title:"Sound Pack",detail:"Install a personal StageKeys pack or a separately downloaded sound library",accent:StageTheme.colors[3]){choice = .backup;choosing=true}
                }
                concertCard
                abletonPackCard
                abletonCard
                nordProgramCard
                nordBundleCard
                nordPreviewCard
                HStack(spacing:10) {
                    Image(systemName:"arrow.down.doc").foregroundStyle(StageTheme.selected)
                    Text("Drop a MainStage .concert, .patch or .cst file anywhere in this window").font(StageTheme.font(11,weight:.semibold))
                    Spacer()
                    Text("Original source stays unchanged").font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal,16).frame(height:44).background(StageTheme.raised.opacity(0.28),in:RoundedRectangle(cornerRadius:8)).overlay {RoundedRectangle(cornerRadius:8).stroke(style:StrokeStyle(lineWidth:1,dash:[5,4])).foregroundStyle(.white.opacity(0.12))}
                #if os(macOS)
                DisclosureGroup("Personal device transfer") {
                    ForEach(store.librarySounds) {entry in
                        if let reason=LibraryBackup.portabilityIssue(entry) {Text("\(entry.name): \(reason)").font(.caption).foregroundStyle(.secondary)}
                        else {Toggle(entry.name,isOn:Binding(get:{portableSelection?.contains(entry.id) ?? true},set:{value in var selected=portableSelection ?? Set(store.librarySounds.filter{LibraryBackup.portabilityIssue($0)==nil}.map(\.id));if value{selected.insert(entry.id)}else{selected.remove(entry.id)};portableSelection=selected}))}
                    }
                    Button("Save Selected Personal Sound Pack…") {store.exportPersonalSoundLibrary(ids:portableSelection)}.buttonStyle(StageButtonStyle())
                    Text("For personal device transfer. Current sound processing travels; session files, ratings and plug-in snapshots are excluded.").font(.caption)
                }.padding(16).background(StageTheme.panel.opacity(0.72),in:RoundedRectangle(cornerRadius:9))
                #endif
                if store.librarySounds.contains(where:{$0.originalInstrument?.file.hasSuffix(".exs")==true && $0.sound?.nativeSampler != nil && ($0.sound?.nativeSampler?.conversionVersion ?? 1)<6}) {
                    Button("Update Converted Sampler Playback") {store.updateSamplerEnvelopes()}.buttonStyle(StageButtonStyle())
                    Text("Update source filters, velocity response, level and envelope curves. Original samples and effects stay intact; edited settings are protected.").font(.caption).foregroundStyle(.secondary)
                }
                if store.mainStageConcertPreview==nil,let report=store.mainStageImportReport {
                    VStack(alignment:.leading,spacing:12) {
                    HStack {Image(systemName:"checklist").foregroundStyle(StageTheme.selected);Text("MainStage conversion").font(StageTheme.font(16,weight:.bold));Spacer();Text(report.name).font(.caption).foregroundStyle(.secondary)}
                    if store.mainStageOutcomes.contains(where:{[.converted,.duplicate].contains($0.state)}) {
                        Button("Create Patch from Ready Channels") {store.assembleConvertedMainStagePatch(readyOnly:true)}.buttonStyle(StageButtonStyle()).disabled(store.patchLock)
                    }
                    Button("Review Independent Strips…") {store.previewMainStageStrips();stripSelection=nil}.buttonStyle(StageButtonStyle()).disabled(store.libraryImportBusy)
                    if let plan=store.mainStageDeconstruction {
                        Text("Each instrument channel becomes a strip; sample zones stay inside its instrument. Unresolved sources remain silent and visible. Shared buses are retained as unsupported routing, not duplicated effects.").font(.caption)
                        ForEach(plan.document.sources) {source in
                            VStack(alignment:.leading,spacing:3) {
                                if source.role == .instrument {
                                    Text(plan.document.intendedStripLabel(for:source.id,including:stripSelection)).font(.caption)
                                    Toggle(source.name+" · "+source.compatibilityTitle,isOn:Binding(get:{stripSelection?.contains(source.id) ?? true},set:{on in
                                        var ids=stripSelection ?? Set(plan.document.sources.filter{$0.role == .instrument}.map(\.id))
                                        if on {ids.insert(source.id)} else {ids.remove(source.id)};stripSelection=ids
                                    }))
                                } else {Text(source.name+(source.role == .master ? " · master context (not playable)":" · shared processing (not playable)")).font(.headline)}
                                if let state=source.stripState {
                                    Text("Keys \(state.low)–\(state.high) · \(StageTheme.db(state.gain)) · Pan \(String(format:"%.2f",state.pan)) · Transpose \(state.effectiveTranspose)").font(.caption)
                                }
                                SourceComponentReport(source:source,report:plan.document)
                                Text(source.sampleReferences.isEmpty ? "No sample reference recovered" : source.sampleReferences.joined(separator:", ")).font(.caption)
                                ForEach(Array(source.findings.enumerated()),id:\.offset) {_,finding in Text(finding).font(.caption).foregroundStyle(.secondary)}
                            }
                        }
                        ReviewedSharedHallControls(plan:plan,reviewSource:.mainStage)
                        Text("Choose at most 15 instruments. Omitted sources remain in the saved report; tonic slots are not used.").font(.caption)
                        Button("Create Patch with Reviewed Strips") {store.assembleMainStageStrips(including:stripSelection)}.buttonStyle(StageButtonStyle()).disabled(store.patchLock || store.libraryImportBusy || !(1...15).contains(stripSelection?.count ?? plan.document.sources.filter{$0.role == .instrument}.count))
                    }
                    ForEach(store.mainStageOutcomes) {outcome in
                        VStack(alignment:.leading,spacing:4) {Text("\(outcome.name) · \(outcome.state.rawValue)").font(.headline);Text(outcome.detail).font(.caption)}.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    if !store.mainStageSearches.isEmpty {DisclosureGroup("Searched Locations") {ForEach(store.mainStageSearches){search in Text("\(search.location): \(search.detail)").font(.caption).textSelection(.enabled)}}}
                    Button("Create Patch from All Converted Channels") {store.assembleConvertedMainStagePatch()}.buttonStyle(StageButtonStyle()).disabled(store.patchLock)
                    Text("Requires one converted version of every convertible channel. Preserves channel order, effects, macros and MIDI; patch-level routing limitations remain in Conversion Notes.").font(.caption).foregroundStyle(.secondary)
                    if report.channels.contains(where:\.isConvertible) {
                        Button("Locate Samples and Convert Selected Channels") {choice = .mainStageSamples;choosing=true}.buttonStyle(StageButtonStyle())
                        Button("Convert Included Instruments") {store.convertIncludedMainStageSounds()}.buttonStyle(StageButtonStyle()).disabled(store.selectedMainStageChannels.isEmpty)
                        Text("Choose the original EXS/sample folder. Supported channel effects and controls are saved with each sound; conversion notes list remaining differences.").font(.caption).foregroundStyle(.secondary)
                    }
                    DisclosureGroup("Conversion Report · \(report.name)") {
                        ScrollView {VStack(alignment:.leading,spacing:6) {
                            ForEach(Array(report.channels.enumerated()),id:\.offset) {channelIndex,channel in
                                if channel.isConvertible {
                                    Toggle("Convert \(channel.name)",isOn:Binding(get:{store.selectedMainStageChannels.contains(channelIndex)},set:{store.selectMainStageChannel(channelIndex,$0)}))
                                    Button("Choose Effects…") {
                                        do {
                                            effectRequest=MainStageEffectSelectionRequest(channel:channelIndex,name:channel.name,draft:try store.mainStageProcessing(channelIndex),selection:store.mainStageSelection(channelIndex))
                                            status=nil
                                        } catch {status=error.localizedDescription}
                                    }.buttonStyle(StageButtonStyle())
                                }
                                Text(channel.name+": "+channel.devices.map(\.name).joined(separator:", ")).font(.caption)
                                Text(channel.nativeInstrumentStatus).font(.caption).foregroundStyle(.secondary)
                                if !channel.instruments.isEmpty {Text(channel.instruments.joined(separator:", ")).font(.caption).foregroundStyle(.secondary)}
                            }
                            ForEach(Array(report.blockers.enumerated()),id:\.offset){_,message in Text(message).font(.caption).foregroundStyle(.secondary)}
                        }.frame(maxWidth:.infinity,alignment:.leading)}.frame(maxHeight:130)
                    }
                    }.padding(18).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:10)).overlay {RoundedRectangle(cornerRadius:10).stroke(.white.opacity(0.06))}
                }
                if store.libraryImportBusy || store.libraryImportProgress != nil || status != nil {
                    HStack(alignment:.top,spacing:12) {
                        if store.libraryImportBusy {ProgressView().controlSize(.small).padding(.top,2)}
                        else {Image(systemName:status == nil ? "checkmark.circle.fill":"info.circle.fill").foregroundStyle(status == nil ? StageTheme.selected:.orange)}
                        VStack(alignment:.leading,spacing:4) {
                            Text(store.libraryImportBusy ? "Importing…":"Import status").font(StageTheme.font(13,weight:.semibold))
                            if let progress=store.libraryImportProgress {Text(progress).font(.caption).textSelection(.enabled)}
                            if let status {Text(status).font(.caption).textSelection(.enabled)}
                            if store.libraryImportBusy {ProgressView().progressViewStyle(.linear).padding(.top,4)}
                        }
                    }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(StageTheme.raised.opacity(0.3),in:RoundedRectangle(cornerRadius:9))
                }
                Spacer()
            }.padding(28).disabled(store.libraryImportBusy)
            }.overlay(alignment:.bottom) {
                if store.libraryImportBusy {Button("Cancel Import Before Commit") {store.cancelLibraryImport()}.buttonStyle(StageButtonStyle()).padding().background(StageTheme.base)}
            }
        }.fileImporter(isPresented:$choosing,allowedContentTypes:choice == .file ? [.audio,.data] : (choice == .nordProgram || choice == .ableton) ? [.data] : choice == .mainStage ? [.package,.folder,.data] : choice == .backup ? [.folder,.data]:[.folder],allowsMultipleSelection:choice == .file) {result in
            switch result {
            case .success(let urls):
                guard let url=urls.first else {status="Choose at least one file or folder.";return}
                switch choice {
                case .ableton:
                    if url.pathExtension.lowercased()=="alp" {store.inspectAbletonPack(url);abletonSelection=nil;status=nil}
                    else {
                        pending=url;status="Choose the collected sample folder for this preset. Ambiguous or unavailable sample references stay unresolved."
                        DispatchQueue.main.async {choice = .abletonSamples;choosing=true}
                    }
                case .abletonSamples:
                    if let pending {store.prepareAbletonSources(pending,samples:url);abletonSelection=nil;status=nil};pending=nil
                case .nordProgram:
                    store.inspectNordProgram(url);nordStripSelection=nil;status=nil
                case .file where urls.count > 1:
                    // One transaction, so a failure or cancellation leaves the catalog unchanged.
                    // Sampler instruments need their own sample folder, so those stay one at a time.
                    if urls.allSatisfy({!LibraryBulkImport.needsSampleFolder($0)}) {store.importLibrarySounds(urls);status=nil}
                    else {status="Import Nord pianos/bundles, MainStage patches, sound packs, EXS and AUPRESET one at a time. Select audio or sound-bank files together."}
                case .file:
                    if url.pathExtension.lowercased()=="stagekeyspack" {store.importLibraryBackup(url);status=nil}
                    else if url.pathExtension.lowercased()=="uwknord" {store.inspectNordProgram(url);nordStripSelection=nil;status=nil}
                    else if url.pathExtension.lowercased()=="npno" {store.inspectNordSound(url);status=nil}
                    else if url.pathExtension.lowercased()=="ns4pbundle" {store.inspectNordBundle(url);status=nil}
                    else if ["concert","patch","cst"].contains(url.pathExtension.lowercased()) {store.importMainStageAutomatically(url,convertAfterDiscovery:false);status=nil}
                    else if ["exs","aupreset"].contains(url.pathExtension.lowercased()) {
                        pending=url;status="Choose the folder containing this instrument’s samples. Imports preserve sample maps and translated rack effects, macros and MIDI settings. Conversion notes describe remaining approximations."
                        // Present the second picker after the first has dismissed.
                        DispatchQueue.main.async {choice = .samples;choosing=true}
                    } else if ["als","adg","adv"].contains(url.pathExtension.lowercased()) {
                        pending=url;status="Choose the collected sample folder. Supported sampler sources will be prepared independently."
                        DispatchQueue.main.async {choice = .abletonSamples;choosing=true}
                    } else if url.pathExtension.lowercased()=="alp" {store.inspectAbletonPack(url);abletonSelection=nil;status=nil}
                    else {importFile(url)}
                case .samples:
                    if let pending {importFile(pending,samples:url)}
                    pending=nil
                case .backup:store.importLibraryBackup(url)
                case .mainStageSamples:
                    store.rememberMainStageSampleFolder(url);store.importMainStageSamplers(url);status=nil
                case .mainStage:
                    store.importMainStageAutomatically(url,convertAfterDiscovery:false);status=nil
                case .library:
                    store.importSamplerLibrary(url);status=store.message;store.message=nil
                }
            case .failure(let error):status=error.localizedDescription;pending=nil
            }
        }.onDrop(of:[UTType.fileURL],isTargeted:nil){providers in
            guard let provider=providers.first else{return false}
            _ = provider.loadObject(ofClass:URL.self){url,_ in guard let url,["concert","patch","cst"].contains(url.pathExtension.lowercased()) else{return};DispatchQueue.main.async{store.importMainStageAutomatically(url,convertAfterDiscovery:false)}}
            return true
        }.onDisappear {store.discardNordImport()}.sheet(item:$effectRequest){request in MainStageEffectSelectionSheet(request:request).environmentObject(store)}
    }

    @ViewBuilder private var nordBundleCard:some View {
        if let bundle=store.nordBundlePreview {
            VStack(alignment:.leading,spacing:10) {
                Text(bundle.sourceName).font(.headline)
                Text("\(bundle.programs.count) untranslated programs · \(bundle.pianos.count) piano files · \(bundle.samples.count) sample instruments").font(.subheadline)
                Text(bundle.limitation).font(.caption).foregroundStyle(.secondary)
                ForEach(bundle.pianos,id:\.name) {entry in
                    Button("Inspect "+URL(fileURLWithPath:entry.name).lastPathComponent) {store.inspectNordBundlePiano(entry.name)}.buttonStyle(StageButtonStyle())
                }
                DisclosureGroup("Untranslated programs and declared dependencies") {
                    ForEach(bundle.programs,id:\.name) {program in
                        VStack(alignment:.leading,spacing:3) {
                            Text(URL(fileURLWithPath:program.name).deletingPathExtension().lastPathComponent).font(.headline)
                            Text(program.dependencies.map{URL(fileURLWithPath:$0).lastPathComponent}.joined(separator:", ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Discard Bundle") {store.discardNordImport()}.buttonStyle(StageButtonStyle())
            }.padding(18).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:10))
        }
    }

    @ViewBuilder private var nordPreviewCard:some View {
    if let preview=store.nordImportPreview {
        VStack(alignment:.leading,spacing:10) {
            Text("Nord Piano · "+preview.name).font(.headline)
            Text(preview.sourceVersion).font(.caption).foregroundStyle(.secondary)
            Text("Experimental attack-only conversion · \(ByteCountFormatter.string(fromByteCount:Int64(preview.pcmBytes),countStyle:.file)) decoded PCM").font(.subheadline)
            Text("Minimum managed audio storage: \(ByteCountFormatter.string(fromByteCount:Int64(preview.minimumAssetBytes),countStyle:.file)); preset/catalog overhead is additional. Personal export needs another copy.").font(.caption).foregroundStyle(.secondary)
            Text(preview.targetEligibility).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(preview.notes.enumerated()),id:\.offset) {_,note in Text(note).font(.caption).foregroundStyle(.secondary)}
            HStack {
                Button("Convert Attack Recordings") {store.importNordSound()}.buttonStyle(StageButtonStyle())
                Button("Discard") {store.discardNordImport()}.buttonStyle(StageButtonStyle())
            }
        }.padding(18).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:10))
    }
    }

    private func importFile(_ url:URL,samples:URL?=nil){
        if let sound=store.importLibrarySound(url,sampleRoot:samples){status="Added \(sound.name) to My Sounds."}
        else {status=store.message ?? "Could not import this sound.";store.message=nil}
    }
}

private struct ImportSourceCard:View {
    let icon:String
    let title:String
    let detail:String
    let accent:Color
    let action:()->Void
    var body:some View {
        Button(action:action) {
            HStack(alignment:.top,spacing:14) {
                ZStack {
                    RoundedRectangle(cornerRadius:8).fill(accent.opacity(0.14))
                    Image(systemName:icon).font(.system(size:22,weight:.semibold)).foregroundStyle(accent)
                }.frame(width:48,height:48)
                VStack(alignment:.leading,spacing:5) {
                    Text(title).font(StageTheme.font(14,weight:.bold)).foregroundStyle(.primary)
                    Text(detail).font(StageTheme.font(11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength:4)
                Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.tertiary).padding(.top,17)
            }.padding(16).frame(maxWidth:.infinity,minHeight:92,alignment:.topLeading)
        }
        .buttonStyle(.plain)
        .background(StageTheme.panel,in:RoundedRectangle(cornerRadius:10))
        .overlay {RoundedRectangle(cornerRadius:10).stroke(.white.opacity(0.07))}
        .contentShape(RoundedRectangle(cornerRadius:10))
        .accessibilityElement(children:.combine)
        .accessibilityAddTraits(.isButton)
    }
}

struct MainStageEffectSelectionRequest:Identifiable {
    let id=UUID()
    var channel:Int
    var name:String
    var draft:MainStageProcessing.Draft
    var selection:MainStageProcessing.Selection
}

/// Choose source processing before conversion. EQ/compressor are always mapped
/// to the instrument controls; only the remaining effects compete for the three
/// visible audio slots. The complete source record is cached on the converted layer.
struct MainStageEffectSelectionSheet:View {
    @EnvironmentObject private var store:PerformanceStore
    @Environment(\.dismiss) private var dismiss
    let request:MainStageEffectSelectionRequest
    @State private var selection:MainStageProcessing.Selection
    @State private var error:String?
    init(request:MainStageEffectSelectionRequest) {
        self.request=request
        _selection=State(initialValue:request.selection)
    }
    private var unselectedCount:Int {request.draft.slotIndices.filter{!selection.audio.contains($0)}.count}
    var body:some View {
        EditorFrame(title:"MainStage Effects · \(request.name)",width:680,height:640) {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text("Source effects, in source order").font(StageTheme.font(15,weight:.semibold))
                    Text("EQ and compressor map to the instrument controls. Choose up to three other effects for the visible audio slots. Verified linear Smart Control CC mappings follow selected effects; unselected processing remains archived and inactive.").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(request.draft.effects.enumerated()),id:\.offset) {index,effect in effectRow(index,effect)}
                    if request.draft.effects.isEmpty {Text("No translated audio effects were found in this channel.").font(.caption).foregroundStyle(.secondary)}
                    Divider()
                    Text("MIDI effect").font(StageTheme.font(15,weight:.semibold))
                    Text(request.draft.hasMIDITransform ? "The source MIDI transform is retained in the archive but has no verified native translation. A selection here is a manual replacement, not a translated source effect.":"This channel has no source MIDI transform record. A native MIDI effect can still be assigned manually.").font(.caption).foregroundStyle(.secondary)
                    Picker("MIDI effect",selection:Binding<MIDIFXKind>(get:{selection.midi?.kind ?? .bypass},set:{kind in selection.midi=kind == .bypass ? nil:MIDIProgram(kind:kind)})) {
                        Text("None").tag(MIDIFXKind.bypass)
                        ForEach(MIDIFXKind.allCases,id:\.self){kind in Text(kind.rawValue.capitalized).tag(kind)}
                    }
                    if selection.midi != nil {Toggle("MIDI effect enabled",isOn:$selection.midiEnabled)}
                    if unselectedCount>0 {Text("\(unselectedCount) source effect(s) will remain archived and unassigned; the original channel strip and sample bytes are unchanged.").font(.caption).foregroundStyle(.secondary)}
                    if let error {Text(error).font(.caption).foregroundStyle(.red)}
                    HStack {
                        Text("\(selection.audio.count) of 3 audio slots selected. EQ/compressor do not consume an audio slot.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel"){dismiss()}.buttonStyle(StageButtonStyle())
                        Button("Use These Effects"){apply()}.buttonStyle(StageButtonStyle(selected:true)).disabled(selection.audio.count>3)
                    }
                }.padding(24)
            }
        }
    }
    @ViewBuilder private func effectRow(_ index:Int,_ effect:AudioEffect)->some View {
        if effect.kind==7 || effect.kind==6 {
            VStack(alignment:.leading,spacing:4) {
                HStack {Text("\(index+1). \(effect.title)").font(.subheadline.bold());Spacer();Text(effect.kind==7 ? "Instrument EQ":"Instrument Compressor").font(.caption).foregroundStyle(.secondary)}
                Text(request.draft.sourceNames.indices.contains(index) ? request.draft.sourceNames[index]:effect.title).font(.caption).foregroundStyle(.secondary)
                Text(effect.enabled ? "Enabled · mapped automatically":"Bypassed · mapped automatically").font(.caption).foregroundStyle(.secondary)
                notes(index)
            }.frame(maxWidth:.infinity,alignment:.leading).padding(10).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:6))
        } else {
            let selected=selection.audio.contains(index)
            Toggle(isOn:Binding(get:{selection.audio.contains(index)},set:{on in
                if on {if selection.audio.count<3 {selection.audio.append(index)}}
                else {selection.audio.removeAll{$0==index}}
            })) {
                VStack(alignment:.leading,spacing:4) {
                    HStack {Text("\(index+1). \(effect.title)").font(.subheadline.bold());Spacer();Text(effect.enabled ? "Enabled":"Bypassed").font(.caption).foregroundStyle(.secondary)}
                    Text(request.draft.sourceNames.indices.contains(index) ? request.draft.sourceNames[index]:effect.title).font(.caption).foregroundStyle(.secondary)
                    notes(index)
                }
            }.disabled(!selected && selection.audio.count>=3)
        }
    }
    @ViewBuilder private func notes(_ index:Int)->some View {
        if request.draft.effectNotes.indices.contains(index) {
            ForEach(Array(request.draft.effectNotes[index].enumerated()),id:\.offset){_,note in Text(note).font(.caption).foregroundStyle(.secondary)}
        }
    }
    private func apply() {
        do {try store.setMainStageEffectSelection(selection,for:request.channel);dismiss()}
        catch {self.error=error.localizedDescription}
    }
}


/// Data-only compatibility detail shared by import preview and saved patch reports.
struct SourceComponentReport:View {
    let source:PerformanceDeconstruction.Source
    var report:PerformanceDeconstruction? = nil
    var body:some View {
        if let report,let inputs=source.upstreamSourceIDs {
            let names=inputs.compactMap{id in report.sources.first{$0.id==id}.map{report.sourceRoutingTitle($0)}}
            Text("Archived source inputs: "+(names.isEmpty ? "None in the decoded program":names.joined(separator:", "))+". Native routing is reviewed separately.").font(.caption).foregroundStyle(.secondary)
        }
        if let components=source.components {
            DisclosureGroup("Parameters and Processing") {
                ForEach(components) {component in
                    VStack(alignment:.leading,spacing:3) {
                        Text(component.name+" · "+component.classification.title).font(.caption.weight(.semibold))
                        if let effect=component.effect {Text("Native processor: "+effect.title).font(.caption)}
                        Text("Original source scope: "+component.scope.title+" · "+(component.destination?.title ?? "No active destination")).font(.caption)
                        if let binding=report?.reviewedSharedGraph,let stage=binding.stages.first(where:{$0.sourceID==source.id && $0.componentIDs.contains(component.id)}),let index=stage.componentIDs.firstIndex(of:component.id) {
                            Text("Reviewed native mapping: "+source.name+" · processor \(index+1). Check the saved native graph for subsequent edits.").font(.caption)
                            Text("Original decoder report:").font(.caption.weight(.semibold))
                        }
                        Text(component.detail).font(.caption).foregroundStyle(.secondary)
                        ForEach(component.parameters.keys.sorted(),id:\.self) {key in
                            Text(key+": "+(component.parameters[key] ?? "")).font(.caption).textSelection(.enabled)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,3)
                }
            }
        } else {
            Text("Legacy source report: detailed classifications were not recorded. Original source metadata remains retained.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Manual replacement review; raw vendor send values are never interpreted as native levels.
private struct ReviewedSharedHallControls:View {
    @EnvironmentObject private var store:PerformanceStore
    let plan:PerformanceDeconstruction.Plan
    let reviewSource:PerformanceStore.ImportReviewSource
    @State private var busID=""
    @State private var sends:[String:Float]=[:]
    @State private var acknowledged=false
    var body:some View {
        Group {
            if !plan.document.reviewableSharedBuses.isEmpty && plan.document.reviewedSharedGraph==nil {
                DisclosureGroup("Shared bus replacement") {
                    VStack(alignment:.leading,spacing:10) {
                        if let binding=plan.document.reviewedSharedHall {
                            Text((plan.document.sources.first{$0.id==binding.sourceBusID}?.name ?? binding.sourceBusID)+" → Native Large Hall").font(.headline)
                            ForEach(binding.sends,id:\.sourceID) {send in
                                Text((plan.document.sources.first{$0.id==send.sourceID}?.name ?? send.sourceID)+" · native send "+String(format:"%.2f",send.level)).font(.caption)
                            }
                            Text("Manual approximation. Original bus effects and parameters remain in the source report. Omitted instruments do not send audio.").font(.caption)
                            Button("Remove Reviewed Hall Replacement") {store.removeImportedSharedHallReview(source:reviewSource)}.buttonStyle(StageButtonStyle())
                        } else {
                            Text("Replace one retained bus with the shared native Large Hall. Choose inputs and native send levels manually; original effects, routing and send units are not translated. This destination is shared across the performance.").font(.caption)
                            Picker("Source bus",selection:$busID) {
                                Text("Choose a bus…").tag("")
                                ForEach(plan.document.reviewableSharedBuses) {source in Text(source.name).tag(source.id)}
                            }
                            ForEach(plan.document.sources.filter{$0.role == .instrument && $0.status == .translated && plan.preparedLayers[$0.id]?.external != nil}) {source in
                                Toggle(source.name,isOn:Binding(get:{sends[source.id] != nil},set:{on in sends[source.id]=on ? 0.25:nil}))
                                if sends[source.id] != nil {
                                    HStack {
                                        Text("Native send "+String(format:"%.2f",sends[source.id] ?? 0)).font(.caption)
                                        Slider(value:Binding(get:{sends[source.id] ?? 0},set:{sends[source.id]=$0}),in:0...1).accessibilityLabel(source.name+" native hall send")
                                    }
                                }
                            }
                            Toggle("I accept a native hall approximation; the original bus effects are not recreated.",isOn:$acknowledged)
                            Button("Apply Reviewed Hall Replacement") {store.reviewImportedSharedHall(source:reviewSource,sourceBusID:busID,sends:sends,acknowledged:acknowledged)}.buttonStyle(StageButtonStyle()).disabled(busID.isEmpty || !acknowledged || !sends.values.contains{$0>0})
                        }
                    }.padding(.vertical,8)
                }.disabled(store.patchLock || store.libraryImportBusy)
            }
        }.onChange(of:plan.document.sourceArchiveID) {_ in busID="";sends=[:];acknowledged=false}
    }
}

/// Nord-specific native proposals: preserve known serial topology while making
/// omitted processors and unverified native unity levels an explicit choice.
private struct ReviewedSharedGraphControls:View {
    @EnvironmentObject private var store:PerformanceStore
    let plan:PerformanceDeconstruction.Plan
    let reviewSource:PerformanceStore.ImportReviewSource
    @State private var selected:[String:Set<String>]=[:]
    @State private var sends:[String:Float]=[:]
    @State private var acknowledged=false
    private func key(_ source:String,_ bus:String)->String {source+":"+bus}
    private var choices:[String:Set<String>] {selected.filter{!$0.value.isEmpty}}
    private func inputs(_ bus:PerformanceDeconstruction.Source)->[PerformanceDeconstruction.Source] {
        plan.document.sources.filter{source in source.role == .instrument && source.status == .translated && bus.upstreamSourceIDs?.contains(source.id)==true && plan.preparedLayers[source.id]?.external != nil && plan.preparedLayers[source.id]?.midiDestinationID==nil}
    }
    private var requestedInputs:[PerformanceDeconstruction.SharedGraphBinding.Input] {
        plan.document.reviewableEffectBuses.filter{choices[$0.id] != nil}.flatMap {bus in
            inputs(bus).compactMap{source in sends[key(source.id,bus.id)].map{.init(sourceID:source.id,busID:bus.id,level:$0)}}
        }
    }
    var body:some View {
        if !plan.document.reviewableEffectBuses.isEmpty {
            DisclosureGroup("Review Native Shared Effects") {
                VStack(alignment:.leading,spacing:10) {
                    if let binding=plan.document.reviewedSharedGraph {
                        ForEach(binding.stages,id:\.stageID) {stage in
                            let source=plan.document.sources.first{$0.id==stage.sourceID}
                            Text((source?.name ?? "Source bus")+" · \(stage.componentIDs.count) selected native processors").font(.headline)
                            ForEach(binding.inputs.filter{$0.busID==stage.sourceID},id:\.sourceID) {input in
                                Text((plan.document.sources.first{$0.id==input.sourceID}?.name ?? "Input")+" → "+(source?.name ?? "Bus")+String(format:" · native send %.2f",input.level)).font(.caption)
                            }
                        }
                        Text("Known links between selected buses use native unity gain. Selected buses feeding another selected bus have no direct main return; terminal selected buses return to main. Unselected bus paths are omitted, not bypassed through invented links. Omitted instruments do not send audio.").font(.caption)
                        Text("Only selected native processors are used. Original parameters and unselected or unsupported processors remain archived. Sonic equivalence is unverified.").font(.caption)
                        Button("Remove Reviewed Shared Effects") {store.removeImportedSharedGraphReview(source:reviewSource)}.buttonStyle(StageButtonStyle())
                    } else {
                        Text("Select native processor proposals and resolved inputs. Original processor order and known connections between selected buses are retained. Selected input strips use send-only output; their original direct routes are restored if this review is removed.").font(.caption)
                        ForEach(plan.document.reviewableEffectBuses) {bus in
                            Text(bus.name).font(.headline)
                            ForEach((bus.components ?? []).filter{$0.kind == .processor && $0.effect != nil}) {component in
                                Toggle(component.name+" → "+(component.effect?.title ?? "Native processor"),isOn:Binding(get:{selected[bus.id]?.contains(component.id)==true},set:{on in
                                    var ids=selected[bus.id] ?? [];if on {ids.insert(component.id)} else {ids.remove(component.id)};selected[bus.id]=ids
                                }))
                            }
                            ForEach(inputs(bus)) {source in
                                Toggle(source.name+" → "+bus.name,isOn:Binding(get:{sends[key(source.id,bus.id)] != nil},set:{on in sends[key(source.id,bus.id)]=on ? 1:nil})).disabled(choices[bus.id]==nil)
                                if sends[key(source.id,bus.id)] != nil {
                                    Slider(value:Binding(get:{sends[key(source.id,bus.id)] ?? 0},set:{sends[key(source.id,bus.id)]=$0}),in:0...1).accessibilityLabel(source.name+" to "+bus.name+" native send")
                                }
                            }
                            if inputs(bus).isEmpty {Text("No resolved direct inputs. This bus can still receive a selected upstream bus. Unresolved source instruments remain silent.").font(.caption).foregroundStyle(.secondary)}
                        }
                        Text("Unselected processors and bus paths are omitted from playback and remain in the original report. Resolve instruments first; remove this review before changing their replacements. The separate manual hall replacement cannot be active at the same time.").font(.caption)
                        Toggle("I accept selected native approximations, omitted processors, native unity bus links and terminal main returns; original behavior is unverified.",isOn:$acknowledged)
                        Button("Apply Reviewed Shared Effects") {store.reviewImportedSharedGraph(source:reviewSource,components:choices,inputs:requestedInputs,acknowledged:acknowledged)}.buttonStyle(StageButtonStyle()).disabled(!acknowledged || choices.isEmpty || !requestedInputs.contains{$0.level>0} || plan.document.reviewedSharedHall != nil)
                    }
                }.padding(.vertical,8)
            }.disabled(store.patchLock || store.libraryImportBusy)
            .onChange(of:plan.document.sourceArchiveID){_ in selected=[:];sends=[:];acknowledged=false}
            .onChange(of:plan.preparedLayers){_ in selected=[:];sends=[:];acknowledged=false}
        }
    }
}

struct SavedSharedGraphImportReport:View {
    let report:PerformanceDeconstruction
    let layers:[Layer]
    let current:SharedProcessingGraphPlan?
    private var expected:SharedProcessingGraphPlan? {
        let ids=Dictionary(uniqueKeysWithValues:report.sources.compactMap{source -> (String,UUID)? in source.destinationLayerID.map{(source.id,$0)}})
        return report.reviewedSharedGraphPlan(sourceLayerIDs:ids)
    }
    var body:some View {
        if let binding=report.reviewedSharedGraph {
            VStack(alignment:.leading,spacing:6) {
                Text("Reviewed Native Shared Effects").font(.headline)
                Text(expected==current ? "Native graph matches its import configuration; runtime resource readiness and sonic equivalence are not established by this comparison.":"Native graph differs from its import configuration. This report preserves the original review; inspect Shared Buses for current processing.").font(.caption)
                ForEach(binding.stages,id:\.stageID) {stage in
                    let source=report.sources.first{$0.id==stage.sourceID}
                    Text((source?.name ?? "Source bus")+" → "+(current?.stages.first{$0.id==stage.stageID}?.name ?? "Native bus removed")).font(.caption.weight(.semibold))
                    ForEach(Array(stage.componentIDs.enumerated()),id:\.element) {index,id in
                        Text("\(index+1) · "+(source?.components?.first{$0.id==id}?.name ?? "Source processor")+" · native approximation selected at import").font(.caption)
                    }
                }
                ForEach(binding.routes,id:\.sourceID) {route in
                    let source=report.sources.first{$0.id==route.sourceID}
                    let layer=source?.destinationLayerID.flatMap{id in layers.first{$0.id==id}}
                    Text((source?.name ?? "Input")+" · "+(source?.destinationLayerID==nil ? "Omitted from patch":layer==nil ? "Strip removed":layer?.audioRouting==route.appliedRoute ? "Reviewed send-only route retained":"Direct routing changed since import")).font(.caption)
                }
                Text("Original source components remain archived. Unselected processors, unsupported controls and omitted paths were not recreated.").font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical,8)
        }
    }
}
