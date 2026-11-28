import SwiftUI
import UniformTypeIdentifiers

struct NewPatchEditor:View {
    @EnvironmentObject private var store:PerformanceStore
    @Environment(\.dismiss) private var dismiss
    @State private var name:String
    let renaming:Bool
    init(initial:String="",renaming:Bool=false){_name=State(initialValue:initial);self.renaming=renaming}
    var body:some View {
        EditorFrame(title:renaming ? "Rename Patch" : "New Patch name",width:480,height:320) {
            VStack(alignment:.leading,spacing:16) {
                Text(renaming ? "Patch name" : "New Patch name").foregroundStyle(.secondary)
                HStack { TextField("Enter Patch name",text:$name).textFieldStyle(.plain).onSubmit{create()};Button{ name="" }label:{Image(systemName:"xmark")}.buttonStyle(.plain).accessibilityLabel("Clear patch name") }.padding(16).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:8))
                Spacer()
                HStack { Spacer();Button("Cancel"){dismiss()}.buttonStyle(StageButtonStyle());Button("Save"){create()}.buttonStyle(StageButtonStyle(selected:true)).disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || name.count>200 || store.patchLock) }
            }.padding(32)
        }
    }
    private func create(){guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,name.count<=200,!store.patchLock else{return};if renaming {store.renamePatch(name)} else {store.addPatch(name)};dismiss()}
}
struct PatchLibraryPicker:View {
    @EnvironmentObject private var store:PerformanceStore
    @Environment(\.dismiss) private var dismiss
    @State private var choices:[(String,Patch)]=[]
    @State private var search=""
    var body:some View {
        EditorFrame(title:"Add a Patch from the Library",width:650,height:580) {
            TextField("Search patches",text:$search).textFieldStyle(.roundedBorder).padding(20)
            ScrollView {
                VStack(spacing:8){ForEach(choices.indices,id:\.self){index in
                    let item=choices[index]
                    if search.isEmpty || item.1.name.localizedCaseInsensitiveContains(search) || item.0.localizedCaseInsensitiveContains(search) {
                        Button{store.addLibraryPatch(item.1);dismiss()}label:{HStack{VStack(alignment:.leading){Text(item.1.name);Text(item.0).font(.caption).foregroundStyle(.secondary)};Spacer();Image(systemName:"plus")}.padding(14)}.buttonStyle(.plain).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:8)).disabled(store.patchLock)
                    }
                }}.padding(.horizontal,20)
            }
            Button("Cancel"){dismiss()}.padding(20)
        }.onAppear{choices=store.availableLibraryPatches()}
    }
}
struct TonicSettingsEditor:View {
    @EnvironmentObject private var store:PerformanceStore
    @State private var choosing=false
    @State private var selectingSound=false
    @State private var selectedLibrarySoundID:String?
    @State private var priorSound:ExternalSound?
    @State private var priorVelocitySelector=false
    @State private var priorTimbre=0
    @State private var instrument:URL?
    @State private var eligibleSounds:[LibrarySound]=[]
    @State private var ineligibleSounds:[(String,String)]=[]
    @State private var scanning=false
    private func refreshChoices() async {
        scanning=true
        var eligible:[LibrarySound]=[],other:[(String,String)]=[]
        for (i,entry) in store.librarySounds.enumerated() {
            let sound=entry.sound ?? entry.layer?.external
            if let sound,store.tonicSoundEligibility(sound)==nil {eligible.append(entry)}
            else {other.append((entry.name,"Not a supported looped tonic instrument"))}
            if i%16==0 {await Task.yield()}
        }
        eligibleSounds=eligible;ineligibleSounds=other;scanning=false
    }
    var body:some View {
        EditorFrame(title:"Tonic Pad Settings",width:700,height:520) {
            ScrollView {VStack(alignment:.leading,spacing:20) {
                HStack(spacing:10) {
                    Text("Pad Instrument: \(store.tonicSound?.name ?? "No sound selected")").font(.headline)
                    Spacer()
                    Button("Choose Sound…"){
                        priorSound=store.tonicSound;priorVelocitySelector=store.tonicVelocitySelector;priorTimbre=store.tonicTimbre
                        selectedLibrarySoundID=nil;selectingSound=true
                    }.buttonStyle(StageButtonStyle())

                }
                if let selectedLibrarySoundID,
                   let selected=store.librarySounds.first(where:{$0.id==selectedLibrarySoundID}),
                   let sound=selected.sound ?? selected.layer?.external,
                   let reason=store.tonicSoundEligibility(sound) {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
                Picker("Pad Instrument",selection:Binding(get:{store.tonicSound?.fileName ?? ""},set:{file in
                    if let entry=eligibleSounds.first(where:{($0.sound ?? $0.layer?.external)?.fileName==file}),let sound=entry.sound ?? entry.layer?.external {store.setTonicInstrument(sound)}
                })) {
                    Text(store.tonicSound?.name ?? "Choose Sound").tag(store.tonicSound?.fileName ?? "")
                    ForEach(eligibleSounds.filter{($0.sound ?? $0.layer?.external)?.fileName != store.tonicSound?.fileName}) {entry in Text(entry.name).tag((entry.sound ?? entry.layer?.external)?.fileName ?? "")}
                }.disabled(store.tonicSoundLoading || scanning)
                if scanning {ProgressView("Checking looped pad instruments…")}
                if store.tonicVelocitySelector {Picker("Pad Timbre",selection:$store.tonicTimbre){ForEach(Array(store.tonicNames.enumerated()),id:\.offset){index,name in Text(name).tag(index)}}}
                Button("Import Pad Instrument"){instrument=nil;choosing=true}.buttonStyle(StageButtonStyle())
                Text(store.tonicSound == nil ? "Choose Sound or import a looped sampler instrument. StageKeys includes no pad sounds.":"User-library sampler · existing sample assets are used in place").font(.caption).foregroundStyle(.secondary)
                if store.tonicSound != nil {Button("Clear Pad Sound"){store.clearTonicSound()}.buttonStyle(StageButtonStyle())}
                Picker("Chord voicing", selection: $store.tonicVoicing) {
                    ForEach(TonicVoicing.allCases) { voicing in
                        Text(voicing.title).tag(voicing)
                    }
                }.pickerStyle(.segmented)
                VStack(alignment:.leading,spacing:12) {
                    Text("Brightness — \(Int(store.tonicBrightness*100)) %")
                    Slider(value:$store.tonicBrightness,in:0...1).accessibilityLabel("Tonic brightness")
                    Text("Shimmer — \(Int(store.tonicShimmer*100)) %")
                    Slider(value:$store.tonicShimmer,in:0...1).accessibilityLabel("Tonic shimmer")
                    Text(String(format:"Crossover Time — %.2f s",store.tonicCrossover))
                    Slider(value:$store.tonicCrossover,in:0.05...20).accessibilityLabel("Tonic crossover time")
                    Text("Volume")
                    Slider(value:$store.tonicGain,in:0...1).accessibilityLabel("Tonic volume")
                }
                Toggle("Patch Lock — recall these settings when this patch is selected",isOn:Binding(get:{store.tonicLocked},set:{_ in store.toggleTonicPatchLock()}))
                Text("Brightness filters the pad. Shimmer adds pitch-shifted reverb without restarting its held note. Crossover Time blends your samples between two pad banks with an equal-power fade. Rapid root changes keep the latest request until the current fade completes. Power remembers the last key.").font(.caption).foregroundStyle(.secondary)
            }.padding(28)}
        }.task{await refreshChoices()}.onDisappear{store.save()}
        .sheet(isPresented:$selectingSound) {
            NavigationStack {
                List {
                    Section("Eligible looped samplers") {
                        ForEach(eligibleSounds) { entry in
                            let sound=entry.sound ?? entry.layer?.external!
                            Button {
                                selectedLibrarySoundID=entry.id
                                if let sound {store.auditionTonicInstrument(sound)}
                            } label: {
                                HStack {
                                    VStack(alignment:.leading,spacing:4) {Text(entry.name);Text(entry.collection).font(.caption).foregroundStyle(.secondary)}
                                    Spacer()
                                    if store.tonicSound?.fileName == sound?.fileName {Image(systemName:"checkmark.circle.fill").foregroundStyle(StageTheme.selected)}
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    Section("Other library sounds") {
                        ForEach(ineligibleSounds.indices,id:\.self) {i in
                            VStack(alignment:.leading,spacing:4) {Text(ineligibleSounds[i].0);Text(ineligibleSounds[i].1).font(.caption).foregroundStyle(.secondary)}
                        }
                    }
                }
                .navigationTitle("Choose Tonic Pad Sound")
                .toolbar {
                    ToolbarItem(placement:.cancellationAction){Button("Cancel"){
                        store.restoreTonicInstrument(priorSound,velocitySelector:priorVelocitySelector,timbre:priorTimbre)
                        selectingSound=false
                    }}
                    ToolbarItem(placement:.confirmationAction){Button("Use Sound"){
                        store.commitTonicInstrumentSelection();selectingSound=false
                    }.disabled(selectedLibrarySoundID==nil || store.tonicSoundLoading)}
                }
                .overlay(alignment:.bottom){if store.tonicSoundLoading {ProgressView("Loading preview…").padding(10).background(.ultraThinMaterial,in:Capsule()).padding()}}
                .overlay {if store.librarySounds.isEmpty {VStack(spacing:8){Image(systemName:"music.note.list");Text("No User Sounds").font(.headline);Text("Import a supported looped sampler to My Sounds first.").font(.caption).foregroundStyle(.secondary)}.padding()}}
            }.interactiveDismissDisabled(true)
        }
        .fileImporter(isPresented:$choosing,allowedContentTypes:instrument == nil ? [.data]:[.folder]){result in
            switch result {
            case .success(let file):
                if let source=instrument {store.importTonicInstrument(source,samples:file);instrument=nil}
                else {instrument=file;DispatchQueue.main.async{choosing=true}}
            case .failure:instrument=nil
            }
        }

    }
}
