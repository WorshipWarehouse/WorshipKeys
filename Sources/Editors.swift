import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

struct EditorFrame<Content: View>: View {
    @Environment(\.dismiss) var dismiss
    let title: String
    var width:CGFloat = 650
    var height:CGFloat = 620
    var showsHeader = true
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            if showsHeader {
                HStack(spacing: 12) {
                    Text(title).font(StageTheme.font(18, weight: .bold))
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.buttonStyle(StageButtonStyle(horizontalPadding: 0, verticalPadding: 0)).accessibilityLabel("Close")
                }.padding(.horizontal, 20).padding(.vertical, 4)
                    .background(StageTheme.header)
                Rectangle().fill(StageTheme.line).frame(height: 1).accessibilityHidden(true)
            }
            content()
        }
        #if os(macOS)
        .frame(minWidth:min(width,max(320,(NSScreen.main?.visibleFrame.width ?? width)-80)),idealWidth:width,maxWidth:width,minHeight:min(height,max(360,(NSScreen.main?.visibleFrame.height ?? height)-100)),idealHeight:height,maxHeight:height)
        #else
        .frame(minWidth:320,idealWidth:width,minHeight:360,idealHeight:height)
        #endif
        .background(StageTheme.base)
    }
}
struct ChannelSlider: View {
    let title: String
    @Binding var value: Float
    var range: ClosedRange<Float>
    var suffix = ""
    var body: some View {
        HStack(spacing: 16) {
            Text(title).frame(width: 130, alignment: .leading)
            Slider(value: $value, in: range).accessibilityLabel(title)
            TextField(title, value: Binding(get: { suffix == "%" ? value*100 : value }, set: { if $0.isFinite { let raw=suffix == "%" ? $0/100 : $0;value = min(range.upperBound,max(range.lowerBound,raw)) } }), format: .number.precision(.fractionLength(2)))
                .textFieldStyle(.roundedBorder).frame(width: 75)
            Text(suffix).foregroundStyle(.secondary).frame(width: 24)
        }.padding(.vertical, 6)
    }
}
struct SoundEditor: View {
    @EnvironmentObject var store: PerformanceStore
    @Environment(\.dismiss) var dismiss
    let index: Int
    @State private var draft: Layer
    @State private var tab = "FX A: Equalizer"
    @State private var plugin = false
    @State private var editingName = false
    @State private var processingPreview:MainStageProcessing.Draft?
    @State private var processingIssue:String?
    @State private var librarySaveMessage:String?
    @State private var auditionToken: UUID?
    @State private var gainMatchTrimDraft=InstrumentGainMatch.TrimDraft()
    private var draftForCommit:Layer {
        var committed=draft
        committed.channelSettings.outputTrimDB=gainMatchTrimDraft.committedValue(current:draft.channelSettings.outputTrimDB)
        return committed
    }
    init(index: Int, initial: Layer) { self.index = index; _draft = State(initialValue: initial); if initial.midiDestinationID != nil { _tab = State(initialValue: "Settings") } }
    private var tabs: [String] { draft.midiDestinationID != nil ? ["Settings"] : ["FX A: Equalizer", "FX B: Compressor", "Settings"] }
    var body: some View {
        EditorFrame(title: "Sound Settings", width:800, height:560, showsHeader:false) {
            HStack(spacing:12) {
                Button { store.removeSound(index); dismiss() } label: { Label("Remove Sound",systemImage:"trash") }.buttonStyle(StageButtonStyle())
                RoundedRectangle(cornerRadius: 3).fill(StageTheme.accentText(index))
                    .frame(width: 8, height: 24).accessibilityHidden(true)
                Button { editingName=true } label: { HStack { Text(draft.name).lineLimit(1).font(StageTheme.font(16,weight:.bold)); Image(systemName:"pencil").foregroundStyle(.secondary) } }.buttonStyle(.plain).frame(maxWidth:.infinity).accessibilityLabel("Edit Sound Name")
            }.padding(16).background(StageTheme.header)
            Rectangle().fill(StageTheme.line).frame(height: 1).accessibilityHidden(true)
            HStack(spacing:6) { ForEach(tabs,id:\.self) { name in Button { tab=name } label: { Text(name).frame(maxWidth:.infinity) }.buttonStyle(StageButtonStyle(selected:tab==name)) } }.padding(.horizontal, 12).padding(.vertical, 10).background(StageTheme.toolbar)
            ScrollView {
                if tab == "FX A: Equalizer" {
                    ChannelEqualizerControls(bands:$draft.channelSettings.equalizer,enabled:$draft.channelSettings.eqEnabled).padding(.top,12).padding(.horizontal,12)
                } else if tab == "FX B: Compressor" {
                    GeometryReader { geometry in
                        ScrollView(.horizontal,showsIndicators:false) {
                            ChannelCompressorControls(settings:$draft.channelSettings).frame(width:max(720,geometry.size.width-24)).padding(12)
                        }
                    }.frame(height:368)

                } else {
                    VStack(spacing:12) {
                        ScrollView(.horizontal,showsIndicators:false) { SoundSettingsControls(layer:$draft).frame(minWidth:700) }
                        if draft.loaded && draft.midiDestinationID == nil {InstrumentGainMatchControls(layer:$draft,trimDraft:$gainMatchTrimDraft,index:index)}
                        if draft.external != nil && draft.midiDestinationID == nil {StripRoutingControls(settings:$draft.channelSettings)}
                        if draft.external?.kind == .samplerPreset {StageKeysSamplerControls(sound:draft.external!,settings:$draft.channelSettings)}
                        if let report=store.mainStageImportReport {
                            Menu("Preview MainStage Processing") {
                                ForEach(Array(report.channels.enumerated()),id:\.offset) {position,channel in
                                    Button(channel.name) {do{processingPreview=try store.mainStageProcessing(position);processingIssue=nil}catch{processingIssue=error.localizedDescription}}
                                }
                            }.buttonStyle(StageButtonStyle()).popover(item:$processingPreview) {preview in
                                VStack(alignment:.leading,spacing:12) {
                                    Text("Supported MainStage Processing").font(.headline)
                                    Text("This appends supported effects and macros, and applies the source fader, pan, key range, transpose and sustain filter to the draft. It does not convert the complete patch.").font(.caption)
                                    ScrollView {VStack(alignment:.leading,spacing:8) {
                                        ForEach(Array(preview.effects.enumerated()),id:\.offset){index,effect in
                                            VStack(alignment:.leading,spacing:4) {
                                                Text("\(index+1). \(effect.title)").font(.subheadline.bold())
                                                Text(preview.sourceNames.indices.contains(index) ? preview.sourceNames[index]:effect.title).font(.caption).foregroundStyle(.secondary)
                                                ForEach(AudioEffectCatalog.descriptors(for:effect.kind).filter{_ in effect.importedDelay==nil}){parameter in
                                                    let value=effect.values[parameter.index]*(parameter.unit == "%" ? 100:1)
                                                    Text("\(parameter.name): \(value,specifier: "%.2f") \(parameter.unit)").font(.caption).monospacedDigit()
                                                }
                                                if let delay=effect.importedDelay {
                                                    Text("Left \(delay.left,specifier: "%.3f") \(delay.leftSynced ? "beats":"s") · Right \(delay.right,specifier: "%.3f") \(delay.rightSynced ? "beats":"s")").font(.caption)
                                                    if let left=delay.leftChannel,let right=delay.rightChannel {
                                                        Text("Left · Feedback \(left.feedback*100,specifier: "%.1f")% · Crossfeed \(left.crossFeedback*100,specifier: "%.1f")% · Mix \(left.mix*100,specifier: "%.1f")%").font(.caption)
                                                        Text("Right · Feedback \(right.feedback*100,specifier: "%.1f")% · Crossfeed \(right.crossFeedback*100,specifier: "%.1f")% · Mix \(right.mix*100,specifier: "%.1f")%").font(.caption)
                                                    }
                                                }
                                            }.frame(maxWidth:.infinity,alignment:.leading).padding(10).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:6))
                                        }
                                        if let low=preview.low,let high=preview.high {Text("Note Range: \(low)–\(high)").font(.caption)}
                                        if let gain=preview.gain {
                                            if gain==0 {Text("Source Fader: −∞ dB").font(.caption)}
                                            else {Text("Source Fader: \(20*log10(gain)+(preview.faderBoostDB ?? 0),specifier: "%.2f") dB").font(.caption)}
                                            if preview.faderBoostDB != nil {Text("Source boost is applied after effects using Output Trim; existing trim is retained.").font(.caption).foregroundStyle(.secondary)}
                                        }
                                        if let curve=preview.amplitudeVelocityCurve {Text("Source amplitude velocity curve: \(curve)").font(.caption)}
                                        if let transpose=preview.transpose {Text("MIDI Transpose: \(transpose)").font(.caption)}
                                        ForEach(preview.macros){macro in Text(macro.name+(macro.midiCC.map{" · CC\($0)"} ?? "")).font(.caption)}
                                        ForEach(Array(preview.issues.enumerated()),id:\.offset){_,issue in Text(issue).font(.caption).foregroundStyle(.secondary)}
                                    }}
                                    Button("Apply Supported Processing") {
                                        do {
                                            draft=try preview.applying(to:draft)
                                            processingPreview=nil
                                        }
                                        catch{processingIssue=error.localizedDescription;processingPreview=nil}
                                    }.buttonStyle(StageButtonStyle()).disabled(!preview.hasChanges)
                                }.padding(20).frame(width:480,height:360)
                            }
                            if let processingIssue {Text(processingIssue).font(.caption).foregroundStyle(.secondary)}
                        }
                        if draft.importedRack != nil { ImportedRackControls(layer:$draft) }
                        if draft.name.hasPrefix("SK App Felt Piano") || draft.name == "SK Felt Piano | Room" {
                            Button("Use Felt Piano | Room Voicing") {
                                if let source=store.librarySounds.first(where:{$0.sound?.fileName==draft.external?.fileName && $0.name.hasPrefix("SK App Felt Piano")}),let voiced=SundayFactoryVoicing.feltRoom(from:source)?.layer {
                                    draft.name=voiced.name;draft.channelSettings=voiced.channelSettings;draft.effects=voiced.effects
                                }
                            }.buttonStyle(StageButtonStyle()).help("Apply the observed EQ, compressor and room settings; Discard restores your previous sound")
                        }
                        DisclosureGroup("More Sound Controls") {
                            VStack(spacing:10) {
                                if draft.external?.kind == .samplerPreset {
                                    ChannelSlider(title:"Attack Smoothing",value:Binding(get:{draft.samplerAttackMinimum*1000},set:{draft.channelSettings.samplerAttackMinimum=$0/1000}),range:0...100,suffix:"ms")
                                }
                                if draft.external?.kind == .audioUnit { Button("Open Instrument Interface") { plugin=true }.buttonStyle(StageButtonStyle()) }
                                if draft.external == nil && draft.midiDestinationID == nil {
                                    ChannelSlider(title:"Attack",value:$draft.channelSettings.attack,range:0.001...10,suffix:"sec")
                                    ChannelSlider(title:"Decay",value:$draft.channelSettings.decay,range:0.001...10,suffix:"sec")
                                    ChannelSlider(title:"Sustain",value:$draft.channelSettings.sustain,range:0...1)
                                    ChannelSlider(title:"Release",value:$draft.channelSettings.release,range:0.001...30,suffix:"sec")
                                }
                                if draft.midiDestinationID == nil {
                                    ChannelSlider(title:"Minimum Cutoff",value:$draft.channelSettings.filterMin,range:20...draft.channelSettings.filterMax,suffix:"Hz")
                                    ChannelSlider(title:"Maximum Cutoff",value:$draft.channelSettings.filterMax,range:draft.channelSettings.filterMin...20000,suffix:"Hz")
                                    ChannelSlider(title:"Resonance",value:$draft.channelSettings.resonance,range:0.1...10)
                                }
                                Stepper("Lowest note: \(draft.low)",value:$draft.low,in:0...draft.high)
                                Stepper("Highest note: \(draft.high)",value:$draft.high,in:draft.low...127)
                                if draft.external?.kind == .soundBank { Stepper("Program: \(Int(draft.external!.program)+1)",value:Binding(get:{Int(draft.external!.program)},set:{draft.external!.program=UInt8($0)}),in:0...127) }
                                if draft.midiDestinationID != nil { Stepper("Output MIDI Channel: \(draft.midiOutputChannel+1)",value:$draft.midiOutputChannel,in:0...15) }
                            }.padding(.top,12)
                        }
                    }.padding(16)
                }
            }
            Rectangle().fill(StageTheme.line).frame(height: 1).accessibilityHidden(true)
            HStack {
                if tab == "FX A: Equalizer" { Toggle("Effect ON",isOn:$draft.channelSettings.eqEnabled).toggleStyle(.switch) }
                if tab == "FX B: Compressor" { Toggle("Effect ON",isOn:$draft.channelSettings.compressorEnabled).toggleStyle(.switch) }
                if draft.loaded {
                    Button("Save Sound to Library") {
                        librarySaveMessage = store.saveSoundToLibrary(draftForCommit, index: index) ? "Saved to My Sounds." : (store.message ?? "Could not save this sound.")
                    }.buttonStyle(StageButtonStyle())
                }
                if let librarySaveMessage { Text(librarySaveMessage).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Discard Changes") { dismiss() }.buttonStyle(StageButtonStyle())
                Button("Confirm") {
                    guard !draft.name.isEmpty, draft.name.count <= 200, draft.channelSettings.validate() else { store.message="Channel values are outside the supported range."; return }
                    store.confirmAudition(auditionToken,index:index,layer:draftForCommit); dismiss()
                }.buttonStyle(StageButtonStyle(selected:true))
            }.padding(16).background(StageTheme.toolbar)
        }.sheet(isPresented:$plugin) { PluginInterface(index:index).environmentObject(store) }.onAppear { auditionToken=store.beginAudition(index) }.onDisappear { store.endAudition(auditionToken) }.onChange(of:draft) { layer in if let token=auditionToken { store.previewLayer(index,layer,token:token) } }.alert("Sound Name",isPresented:$editingName) { TextField("Name",text:$draft.name); Button("Done") { editingName=false } }
    }
    private func channelKnob(_ name:String,value:Binding<Float>,min:Float,max:Float,unit:String) -> some View {
        EffectKnob(descriptor:.init(index:0,name:name,minimum:min,maximum:max,defaultValue:min,unit:unit),value:value).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:8))
    }
}
struct EffectKnob: View {
    var compact = false
    var inline = false
    let descriptor: AudioEffectParameterDescriptor
    @Binding var value: Float
    @State private var initial: Float?
    private var logarithmic: Bool { descriptor.unit == "Hz" && descriptor.minimum > 0 && descriptor.maximum / descriptor.minimum > 100 }
    private var wholeSteps: Bool { descriptor.unit == "bits" || descriptor.unit == "semitones" }
    private var position: Float {
        logarithmic ? log(max(descriptor.minimum,value)/descriptor.minimum)/log(descriptor.maximum/descriptor.minimum) : (value-descriptor.minimum)/(descriptor.maximum-descriptor.minimum)
    }
    private func set(_ p: Float) {
        let unit = min(1,max(0,p))
        let next = logarithmic ? descriptor.minimum * pow(descriptor.maximum/descriptor.minimum,unit) : descriptor.minimum + unit*(descriptor.maximum-descriptor.minimum)
        value = wholeSteps ? next.rounded() : next
    }
    private func adjust(_ direction: Float, fraction: Float) {
        if wholeSteps {
            value = min(descriptor.maximum, max(descriptor.minimum, value.rounded() + direction))
        } else {
            set(position + direction * fraction)
        }
    }
    private var dial:some View {
            ZStack {
                Circle().trim(from:0.13,to:0.87).stroke(.white.opacity(0.14),lineWidth:3).rotationEffect(.degrees(90))
                Circle().trim(from:0.13,to:0.13 + 0.74*CGFloat(position)).stroke(StageTheme.selected,lineWidth:3).rotationEffect(.degrees(90))
                Circle().fill(LinearGradient(colors:[StageTheme.raised,StageTheme.base],startPoint:.topLeading,endPoint:.bottomTrailing)).padding(7).shadow(color:.black.opacity(0.5),radius:4,y:3)
                Capsule().fill(StageTheme.selected).frame(width:3,height:inline ? 12:16).offset(y:inline ? -12:compact ? -17:-23).rotationEffect(.degrees(-133+Double(position)*266))
            }.frame(width:inline ? 44:compact ? 56:84,height:inline ? 44:compact ? 56:84).contentShape(Circle())
                .gesture(DragGesture(minimumDistance:0).onChanged { v in if initial == nil { initial = position }; set(initial! - Float(v.translation.height)/180) }.onEnded { _ in initial=nil })
                .accessibilityElement().accessibilityLabel(descriptor.name).accessibilityValue("\(descriptor.unit == "%" ? value*100:value) \(descriptor.unit)")
                .accessibilityAdjustableAction { adjust($0 == .increment ? 1 : -1, fraction: 0.02) }
                #if os(macOS)
                .focusable()
                .onMoveCommand { direction in
                    switch direction {
                    case .up, .right: adjust(1, fraction: 0.01)
                    case .down, .left: adjust(-1, fraction: 0.01)
                    default: break
                    }
                }
                #endif
    }
    private var valueField:some View {
            HStack(spacing:4) {
                TextField(descriptor.name,value:Binding(get:{descriptor.unit == "%" ? value*100 : value},set:{ if $0.isFinite { let raw=descriptor.unit == "%" ? $0/100 : $0; value=min(descriptor.maximum,max(descriptor.minimum,raw)) } }),format:.number.precision(.fractionLength(0...2))).textFieldStyle(.plain)
                    .multilineTextAlignment(.center).monospacedDigit()
                    .padding(.vertical, 4).frame(width: inline ? 50 : 65)
                    .background(StageTheme.raised, in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityLabel("\(descriptor.name) value")
                if !descriptor.unit.isEmpty {
                    Text(descriptor.unit).font(StageTheme.font(11)).foregroundStyle(StageTheme.muted)
                }
            }
    }
    var body:some View {
        Group {
            if inline {
                HStack(spacing:6){dial;VStack(alignment:.leading,spacing:4){Text(descriptor.name).font(StageTheme.font(11)).foregroundStyle(.secondary).lineLimit(2);valueField}}.frame(maxWidth:.infinity,alignment:.leading).padding(4)
            } else {
                VStack(spacing:compact ? 6:10){Text(descriptor.name).font(StageTheme.font(13,weight:.semibold)).lineLimit(2).frame(height:compact ? 24:32);dial;valueField}.frame(maxWidth:.infinity).padding(compact ? 6:10)
            }
        }
    }
}
private struct EffectPanel<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(StageTheme.font(13, weight: .semibold))
                .foregroundStyle(StageTheme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(StageTheme.header)
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(StageTheme.line).frame(height: 1).accessibilityHidden(true)
            content().padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(StageTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(StageTheme.line, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// Shared settings/output organization for native and imported rack effects.
struct GroupedEffectControls:View {
    let kind:Int
    @Binding var values:[Float]
    private var groups:[(String,[Int])] {
        switch kind {
        case 10:return [("Shimmer",[0,1,2,3]),("Character",[4,9,5,6])]
        case 15:return [("Settings",[0,1,2]),("Character",[10,3,4]),("Modulation",[5,6,7])]
        case 16:return [("Room",[0,1,2,3]),("Character",[6,7,8,4,5])]
        case 5:return [("Settings",[0,1,2,3])]
        case 11:return [("Overdrive",[0,1,2,4])]
        default:return [("Settings",[0,1])]
        }
    }
    private var outputs:[Int] {switch kind {case 10:return [7,8];case 15:return [8,9];case 16:return [9,10];case 5:return [4];case 11:return [3];default:return [2]}}
    private func parameter(_ index:Int)->Binding<Float> {
        Binding(get:{index<values.count ? values[index]:AudioEffectCatalog.defaults(for:kind)[index]},set:{v in var next=values;if next.count != AudioEffectCatalog.defaults(for:kind).count {next=AudioEffectCatalog.defaults(for:kind)};next[index]=v;values=next})
    }
    private func descriptor(_ index:Int)->AudioEffectParameterDescriptor {
        let d=AudioEffectCatalog.descriptors(for:kind).first{$0.index==index}!
        let label=kind==10 ? (index==1 ? "FDBK":index==4 ? "Mod":d.name):kind==15 ? (index==6 ? "Chorus AMT":index==7 ? "Chorus Rate":d.name):d.name
        return .init(index:d.index,name:label,minimum:d.minimum,maximum:d.maximum,defaultValue:d.defaultValue,unit:d.unit)
    }
    private var settings: some View {
        VStack(spacing: 12) {
            ForEach(groups.indices, id: \.self) { index in
                EffectPanel(title: groups[index].0) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                        ForEach(groups[index].1, id: \.self) { parameterIndex in
                            EffectKnob(compact: true, descriptor: descriptor(parameterIndex), value: parameter(parameterIndex))
                        }
                    }
                }
            }
        }
    }

    private var output: some View {
        EffectPanel(title: "Output") {
            HStack(spacing: 12) {
                ForEach(outputs, id: \.self) { parameterIndex in
                    EffectParameterFader(descriptor: descriptor(parameterIndex), value: parameter(parameterIndex))
                }
            }.frame(height: groups.count > 1 ? 228 : 140)
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                settings.frame(minWidth: 330)
                output.frame(width: outputs.count > 1 ? 156 : 112)
            }
            VStack(spacing: 12) { settings; output }
        }.padding(.horizontal, 20).padding(.vertical, 8)
    }
}
struct EffectParameterFader:View {
    let descriptor:AudioEffectParameterDescriptor
    @Binding var value:Float
    private var logarithmic:Bool {descriptor.minimum>0 && descriptor.maximum/descriptor.minimum>100}
    private var position:Float {let v=min(descriptor.maximum,max(descriptor.minimum,value));return logarithmic ? log(v/descriptor.minimum)/log(descriptor.maximum/descriptor.minimum):(v-descriptor.minimum)/(descriptor.maximum-descriptor.minimum)}
    private func set(_ p:Float){let p=min(1,max(0,p));value=logarithmic ? descriptor.minimum*pow(descriptor.maximum/descriptor.minimum,p):descriptor.minimum+p*(descriptor.maximum-descriptor.minimum)}
    var body:some View {
        VStack(spacing:12){Text(descriptor.name).font(StageTheme.font(12)).foregroundStyle(.secondary)
            GeometryReader {g in let travel=max(1,g.size.height-38)
                ZStack {
                    RoundedRectangle(cornerRadius:5).fill(StageTheme.raised).frame(width:17).overlay{RoundedRectangle(cornerRadius:5).stroke(.white.opacity(0.13))}
                    Capsule().fill(StageTheme.selected.opacity(0.6)).frame(width:3).padding(.vertical,8)
                    RoundedRectangle(cornerRadius:3).fill(LinearGradient(colors:[StageTheme.raised,Color(white:0.48),StageTheme.raised],startPoint:.top,endPoint:.bottom)).frame(width:31,height:38).shadow(color:.black.opacity(0.6),radius:3,y:3).overlay{Rectangle().fill(StageTheme.selected).frame(width:22,height:2)}.offset(y:travel*(0.5-CGFloat(position)))
                }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged{set(Float(1-($0.location.y-19)/travel))})
            }.accessibilityElement().accessibilityLabel(descriptor.name).accessibilityValue("\(descriptor.unit == "%" ? value*100:value) \(descriptor.unit)").accessibilityAdjustableAction{set(position+($0 == .increment ? 0.01 : -0.01))}
            #if os(macOS)
            .focusable()
            .onMoveCommand { direction in
                switch direction {case .up,.right:set(position+0.01);case .down,.left:set(position-0.01);default:break}
            }
            #endif
            Text("\(descriptor.unit == "%" ? value*100:value,specifier:"%.0f") \(descriptor.unit)").font(StageTheme.font(12,weight:.semibold)).monospacedDigit().foregroundStyle(StageTheme.selected)
        }.frame(maxWidth:.infinity)
    }
}
struct DelayEffectControls:View {
    @Binding var effect:AudioEffect
    var stereoAvailable:Bool
    private func parameter(_ index:Int)->Binding<Float> {Binding(get:{effect.values[index]},set:{v in var values=effect.values;values[index]=v;effect.parameters=values})}
    private func descriptor(_ index:Int)->AudioEffectParameterDescriptor {AudioEffectCatalog.descriptors(for:3)[index]}
    private var timing: some View {
        EffectPanel(title: "Timing") {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Feedback").font(StageTheme.font(13, weight: .semibold))
                    Spacer()
                    Text("\(effect.values[0] * 100, specifier: "%.0f") %").monospacedDigit().foregroundStyle(StageTheme.selected)
                }
                Slider(value: parameter(0), in: 0...0.95)
                    .tint(StageTheme.selected).accessibilityLabel("Feedback")
                Text("Subdivision").font(StageTheme.font(13, weight: .semibold))
                HStack(spacing: 5) {
                    ForEach([Float(1), 0.75, 0.5, 0.25, 0.125], id: \.self) { beats in
                        Button([Float(1): "1/4", 0.75: "1/8 ·", 0.5: "1/8", 0.25: "1/16", 0.125: "1/32"][beats]!) {
                            parameter(1).wrappedValue = beats
                        }.buttonStyle(StageButtonStyle(selected: effect.values[1] == beats, horizontalPadding: 8))
                    }
                }
                Toggle("Ping-Pong mode", isOn: Binding(get: { effect.delayPingPong ?? false }, set: { effect.delayPingPong = $0 }))
                    .toggleStyle(.switch).tint(StageTheme.selected).disabled(!stereoAvailable)
                    .help(stereoAvailable ? "Alternate echoes between the stereo channels" : "Stereo ping-pong is available for imported instruments")
            }
        }
    }

    private var output: some View {
        EffectPanel(title: "Output") {
            HStack(spacing: 12) {
                EffectParameterFader(descriptor: descriptor(2), value: parameter(2))
                EffectParameterFader(descriptor: descriptor(3), value: parameter(3))
            }.frame(height: 194)
        }
    }

    var body:some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                timing.frame(minWidth: 325)
                output.frame(width: 168)
            }
            VStack(spacing: 12) { timing; output }
        }.padding(.horizontal, 20).padding(.vertical, 8)
    }
}
struct EffectEditor: View {
    @EnvironmentObject var store: PerformanceStore
    @Environment(\.stageMIDILearning) private var learningMode
    @Environment(\.dismiss) var dismiss
    let index: Int
    let slot: Int
    @State private var draft: AudioEffect
    @State private var replacing = false
    @State private var showPresets=false
    @State private var selectedPreset:String?
    @State private var namingPreset=false
    @State private var presetName=""
    @State private var auditionToken: UUID?
    init(index: Int, slot: Int, initial: AudioEffect) { self.index=index; self.slot=slot; var effect=initial;if initial.usesCreamCoat {effect.reverbCore="creamcoat"};_draft=State(initialValue:effect); _replacing=State(initialValue:initial.kind==0) }
    private var imported: Bool { store.patch.layers[index].external != nil }
    private var controls: [AudioEffectParameterDescriptor] { AudioEffectCatalog.descriptors(for:draft.kind) }
    private func parameter(_ descriptor: AudioEffectParameterDescriptor) -> Binding<Float> {
        Binding(get:{ draft.values[descriptor.index] },set:{ v in var values=draft.values; values[descriptor.index]=v; draft.parameters=values })
    }
    private var equalizerBands: Binding<[EQBand]> {
        Binding(get: { (0..<8).map { EQBand(frequency:draft.values[$0*3],gain:draft.values[$0*3+1],q:draft.values[$0*3+2]) } }, set: { bands in
            guard bands.count == 8 else { return }; var values = draft.values
            for i in 0..<8 { values[i*3]=bands[i].frequency; values[i*3+1]=bands[i].gain; values[i*3+2]=bands[i].q }; draft.parameters=values
        })
    }
    var body: some View {
        if learningMode {
            midiLearnEditor
        } else {
            editor
        }
    }
    private var midiLearnEditor: some View {
        let effect = store.patch.layers[index].effects[slot]
        return EditorFrame(title: "\(effect.title) · MIDI Learn", width: 680, height: 550) {
            if effect.kind == 0 {
                Text("Load an effect to map its parameters.").foregroundStyle(StageTheme.muted).padding(20)
            } else {
                Text(store.learningTarget.map { "Listening for \($0.title)" } ?? "Select a parameter to map a MIDI CC.")
                    .font(StageTheme.font(13, weight: .semibold)).padding(12)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 12) {
                        Text(effect.enabled ? "Effect On" : "Effect Bypassed")
                            .frame(maxWidth: .infinity, minHeight: 58)
                            .midiLearnControl(.effectEnabled(index, slot, effect.kind))
                        ForEach(AudioEffectCatalog.descriptors(for: effect.kind)) { descriptor in
                            EffectKnob(compact: true, descriptor: descriptor, value: .constant(effect.values[descriptor.index]))
                                .midiLearnControl(.effectParameter(index, slot, effect.kind, descriptor.index))
                        }
                    }.padding(20)
                }
            }
        }.onDisappear { store.learningTarget = nil }
    }
    private var editor: some View {
        EditorFrame(title: "", width: draft.kind == 7 ? 840 : 760, height: editorHeight, showsHeader: false) {
            HStack(spacing: 12) {
                Image(systemName: "waveform")
                    .font(StageTheme.font(18, weight: .semibold))
                    .foregroundStyle(StageTheme.accentText(index))
                    .frame(width: 44, height: 44)
                    .background(StageTheme.panel, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(replacing ? "Select Effect" : draft.title)
                        .font(StageTheme.font(20, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("\(store.patch.layers[index].name) · Audio \(slot + 1)")
                        .font(StageTheme.font(12)).foregroundStyle(StageTheme.muted).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 40, height: 40)
                }.buttonStyle(StageButtonStyle(horizontalPadding: 0, verticalPadding: 0))
                    .accessibilityLabel("Close")
            }.padding(.horizontal, 20).padding(.vertical, 12)
                .background(StageTheme.header)
            Rectangle().fill(StageTheme.line).frame(height: 1).accessibilityHidden(true)
            if store.patch.layers[index].midiDestinationID != nil {
                Text("This channel sends MIDI to an external host. Configure audio effects in that host.").padding(24); Spacer()
                Button("Done") { dismiss() }.buttonStyle(StageButtonStyle()).padding()
            } else {
                HStack {
                    Button(replacing ? "Back to Effect" : (draft.kind == 0 ? "Choose Effect" : "Replace Effect")) { replacing.toggle() }
                        .buttonStyle(StageButtonStyle())
                    Button {selectedPreset=nil;showPresets.toggle()}label:{HStack(spacing:12){Text("Presets");Image(systemName:showPresets ? "chevron.up":"chevron.down")}}.buttonStyle(StageButtonStyle(selected:showPresets)).disabled(draft.kind==0).popover(isPresented:$showPresets,arrowEdge:.bottom){
                        VStack(spacing:0){
                            ScrollView {VStack(spacing:0){presetRow("Default",id:"default",effect:defaultEffect)
                                ForEach(store.effectPresets.filter{$0.effect.kind==draft.kind}){preset in presetRow(preset.name,id:preset.id.uuidString,effect:preset.effect)}
                            }}.frame(maxHeight:240)
                            Divider()
                            Button {showPresets=false;presetName="";namingPreset=true}label:{Label("Save Preset as",systemImage:"plus").frame(maxWidth:.infinity,alignment:.leading).padding(14)}.buttonStyle(.plain)
                        }.frame(width:284).background(StageTheme.panel)
                    }
                    Spacer()
                    Text(draft.enabled ? "Enabled" : "Bypassed").font(StageTheme.font(12, weight: .semibold))
                        .foregroundStyle(draft.enabled ? StageTheme.selected : StageTheme.muted)
                    Button { draft.enabled.toggle() } label: {
                        Image(systemName: "power").frame(width: 22, height: 22)
                    }.buttonStyle(StageButtonStyle(selected: draft.enabled))
                        .accessibilityLabel("Effect power")
                        .accessibilityValue(draft.enabled ? "On" : "Off")
                }.padding(.horizontal, 20).padding(.vertical, 10)
                    .background(StageTheme.toolbar)
                Rectangle().fill(StageTheme.line).frame(height: 1).accessibilityHidden(true)
                ScrollView {
                    if replacing {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Confirming updates this effect slot in existing snapshots.")
                                .font(StageTheme.font(12)).foregroundStyle(StageTheme.muted)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), spacing: 10)], spacing: 10) {
                                ForEach(AudioEffectCatalog.pickerOrder, id: \.self) { kind in
                                    Button {
                                        draft = AudioEffect.factoryDefault(kind: kind)
                                        replacing = false
                                    } label: {
                                        HStack(spacing: 8) {
                                            Text(AudioEffectCatalog.names[kind])
                                            Spacer(minLength: 2)
                                            Image(systemName: "chevron.right").accessibilityHidden(true)
                                        }.frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                                    }.buttonStyle(StageButtonStyle(selected: draft.kind == kind))
                                }
                            }
                            Button { draft = AudioEffect(); replacing = false } label: {
                                Label("No Effect", systemImage: "nosign")
                            }.buttonStyle(StageButtonStyle())
                        }.padding(20)
                    } else if draft.kind == 0 {
                        Text("This slot has no effect.")
                            .font(StageTheme.font(14)).foregroundStyle(StageTheme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    } else {
                        if draft.kind==2 {
                            modeOptions("Frequency", options: [("Hz", false), ("Tempo", true)], selected: draft.syncBeats != nil) {
                                draft.syncBeats = $0 ? 0.5 : nil
                            }
                            if draft.syncBeats != nil { subdivision }
                        }
                        if draft.kind==14 {
                            modeOptions("Rotor Speed", options: [("Brake", 0), ("Slow", 1), ("Fast", 2)], selected: Int(draft.values[0])) { speed in
                                var values = draft.values
                                values[0] = Float(speed)
                                draft.parameters = values
                            }
                        }
                        if draft.kind == 8 {
                            VStack(spacing:6) {
                                HStack {Text(draft.effectCore == "stage-flanger-v1" ? "Stage Flanger · Through-zero":"Legacy Flanger").font(.caption).foregroundStyle(.secondary);Spacer();if draft.effectCore != "stage-flanger-v1" {Button("Use Stage Flanger"){draft.effectCore="stage-flanger-v1"}.buttonStyle(StageButtonStyle())}}.padding(.horizontal,20)
                            }
                        }
                        if draft.kind == 3 {
                            VStack(spacing:8) {
                                HStack {Text(draft.effectCore == "stage-delay-v1" ? "Stage Delay · Cubic":"Legacy Delay · Linear").font(.caption).foregroundStyle(.secondary);Spacer();if draft.effectCore != "stage-delay-v1" {Button("Use Stage Delay"){draft.effectCore="stage-delay-v1"}.buttonStyle(StageButtonStyle())}}.padding(.horizontal,20)
                                DelayEffectControls(effect:$draft,stereoAvailable:store.patch.layers[index].external != nil)
                            }
                        } else if draft.kind == 7 {
                            ChannelEqualizerControls(bands:equalizerBands,enabled:$draft.enabled).padding(.top,12)
                        } else if draft.kind == 13 {
                            VStack(spacing:8) {
                                if draft.stageReverbMode != nil {
                                    modeOptions("Algorithm", options: StageReverbMode.allCases.map { ($0.title, $0) },
                                                selected: draft.stageReverbMode ?? .hall) { draft.stageReverbMode = $0 }
                                } else {
                                    HStack {Text("Legacy reverb algorithm").font(.caption).foregroundStyle(.secondary);Spacer();Button("Use Stage Reverb"){draft.reverbCore=StageReverbMode.hall.coreID}.buttonStyle(StageButtonStyle())}.padding(.horizontal,20)
                                }
                                ViewThatFits(in: .horizontal) {
                                    reverbControls.frame(minWidth: 600, maxWidth: .infinity)
                                    ScrollView(.horizontal) { reverbControls.frame(minWidth: 600) }
                                }.padding(.horizontal, 20).padding(.vertical, 8)
                            }
                        } else if draft.kind == 5 {
                            VStack(spacing:8) {
                                HStack {Text(draft.effectCore == "stage-chorus-v1" ? "Stage Chorus · Stereo":"Legacy Chorus").font(.caption).foregroundStyle(.secondary);Spacer();if draft.effectCore != "stage-chorus-v1" {Button("Use Stage Chorus"){draft.effectCore="stage-chorus-v1"}.buttonStyle(StageButtonStyle())}}.padding(.horizontal,20)
                                GroupedEffectControls(kind:draft.kind,values:Binding(get:{draft.values},set:{draft.parameters=$0}))
                            }
                        } else if [4,10,11,15,16].contains(draft.kind) {
                            VStack(spacing:8) {
                                if draft.kind == 10 {
                                    HStack {Text(draft.effectCore == "stage-shimmer-v1" ? "Stage Shimmer · Decoupled":"Legacy Halo Shimmer").font(.caption).foregroundStyle(.secondary);Spacer();if draft.effectCore != "stage-shimmer-v1" {Button("Use Stage Shimmer"){draft.effectCore="stage-shimmer-v1"}.buttonStyle(StageButtonStyle())}}.padding(.horizontal,20)
                                }
                                if draft.kind == 11 {
                                    HStack {Text(draft.effectCore == "stage-overdrive-v1" ? "Stage Overdrive · Antialiased":"Legacy Overdrive").font(.caption).foregroundStyle(.secondary);Spacer();if draft.effectCore != "stage-overdrive-v1" {Button("Use Stage Overdrive"){draft.effectCore="stage-overdrive-v1"}.buttonStyle(StageButtonStyle())}}.padding(.horizontal,20)
                                }
                                GroupedEffectControls(kind:draft.kind,values:Binding(get:{draft.values},set:{draft.parameters=$0}))
                            }
                        } else {
                            VStack(spacing:8) {
                                if draft.kind == 12 {
                                    HStack {Text(draft.effectCore == "stage-pitch-v1" ? "Stage Pitch · Cubic":"Legacy Pitch Shifter").font(.caption).foregroundStyle(.secondary);Spacer();if draft.effectCore != "stage-pitch-v1" {Button("Use Stage Pitch"){draft.effectCore="stage-pitch-v1"}.buttonStyle(StageButtonStyle())}}.padding(.horizontal,20)
                                }
                                if draft.kind == 17 {
                                    HStack {Text(draft.effectCore == "stage-clip-v1" ? "Stage Clip · Antialiased":"Legacy Clip Distortion").font(.caption).foregroundStyle(.secondary);Spacer();if draft.effectCore != "stage-clip-v1" {Button("Use Stage Clip"){draft.effectCore="stage-clip-v1"}.buttonStyle(StageButtonStyle())}}.padding(.horizontal,20)
                                }
                                EffectPanel(title: "Parameters") {
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 12)], spacing: 12) {
                                        ForEach(controls.filter { !(draft.kind == 2 && draft.syncBeats != nil && $0.index == 1) && !(draft.kind == 14 && $0.index == 0) }) { descriptor in
                                            EffectKnob(compact: true, descriptor: descriptor, value: parameter(descriptor))
                                        }
                                    }
                                }.padding(.horizontal, 20).padding(.vertical, 8)
                            }
                        }
                    }
                }
                Rectangle().fill(StageTheme.line).frame(height: 1).accessibilityHidden(true)
                HStack(spacing: 10) {
                    Spacer()
                    Button("Discard Changes") { dismiss() }.buttonStyle(StageButtonStyle())
                    Button("Confirm") {
                        var layer = store.patch.layers[index]
                        layer.effects[slot] = draft
                        store.confirmAudition(auditionToken, index: index, layer: layer)
                        dismiss()
                    }.buttonStyle(StageButtonStyle(selected: true))
                }.padding(.horizontal, 20).padding(.vertical, 12).background(StageTheme.toolbar)
            }
        }.alert("Save Preset as",isPresented:$namingPreset){TextField("Preset name",text:$presetName);Button("Cancel",role:.cancel){};Button("Save"){store.saveEffectPreset(draft,name:presetName)}.disabled(presetName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || presetName.count>80)}.onAppear { auditionToken=store.beginAudition(index) }.onDisappear { store.endAudition(auditionToken) }.onChange(of:draft) { effect in
            if let token=auditionToken { var layer=store.patch.layers[index]; layer.effects[slot]=effect; store.previewLayer(index,layer,token:token) }
        }
    }
    private func modeOptions<Value: Hashable>(_ label: String, options: [(String, Value)],
                                               selected: Value, select: @escaping (Value) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(label).font(StageTheme.font(12, weight: .semibold)).foregroundStyle(StageTheme.muted)
                .padding(.trailing, 6)
            ForEach(options.indices, id: \.self) { index in
                let (title, value) = options[index]
                Button(title) {
                    if selected != value { select(value) }
                }
                    .buttonStyle(StageButtonStyle(selected: selected == value, verticalPadding: 7))
                    .accessibilityAddTraits(selected == value ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 20).padding(.top, 10)
    }

    private var reverbControls: some View {
        PrimaVerbControls(
            sourceCore: draft.usesCreamCoat,
            denseCore: draft.reverbCore == "dense-v1" || draft.reverbCore == "prima-felt-room-v1" || draft.stageReverbMode != nil,
            values: Binding(get: { draft.primaVerbEditableValues }, set: { draft.editPrimaVerbValues($0) })
        )
    }

    private var editorHeight: CGFloat {
        if replacing { return 540 }
        switch draft.kind {
        case 7, 13, 15, 16: return 700
        case 10: return 625
        case 14, 17: return 590
        case 0: return 320
        default: return 500
        }
    }

    private var defaultEffect:AudioEffect {
        var effect=AudioEffect.factoryDefault(kind:draft.kind);effect.enabled=draft.enabled;return effect
    }
    private func presetRow(_ title:String,id:String,effect:AudioEffect)->some View {
        HStack {Button{selectedPreset=id}label:{Text(title).frame(maxWidth:.infinity,alignment:.leading).padding(14)}.buttonStyle(.plain)
            if selectedPreset==id {Button("Apply"){var applied=effect;applied.enabled=draft.enabled;draft=applied;showPresets=false}.buttonStyle(StageButtonStyle()).padding(.trailing,10)}
        }.background(selectedPreset==id ? StageTheme.raised:StageTheme.panel)
    }
    private var subdivision: some View {
        HStack(spacing:5) {
            Text("Subdivision").font(StageTheme.font(12)); Spacer()
            ForEach([Float(1),0.75,0.5,0.25,0.125],id:\.self) { beats in
                Button([Float(1):"1/4",0.75:"1/8 ·",0.5:"1/8",0.25:"1/16",0.125:"1/32"][beats]!) {
                    if draft.kind==2 { draft.syncBeats=beats }
                    else { var values=draft.values;values[1]=beats;draft.parameters=values }
                }.buttonStyle(StageButtonStyle(selected:(draft.kind==2 ? draft.syncBeats : draft.values[1])==beats))
            }
        }.padding(.horizontal,20).padding(.vertical,10)
    }
}
struct PatchEditor: View {
    @EnvironmentObject var store: PerformanceStore
    var body: some View {
        EditorFrame(title:"Patch Settings",width:800,height:550) {
            ScrollView {
                VStack(spacing:16) {
                    row("Patch Volume Adjustments","Increase/decrease the overall volume of the entire Patch. Useful to quickly balance the volume of all the Patches in your Setlist.") {
                        HStack { Button("−"){store.setPatchVolume(store.patch.volumeDB-1)}.accessibilityLabel("Decrease patch volume");Text(String(format:"%.0f dB",store.patch.volumeDB)).frame(width:64);Button("+"){store.setPatchVolume(store.patch.volumeDB+1)}.accessibilityLabel("Increase patch volume") }.buttonStyle(StageButtonStyle())
                    }
                    row("Instantly Silence Previous Patch","") { Toggle("Instantly Silence Previous Patch",isOn:$store.setlist.patches[store.selected].silencePrevious).labelsHidden().toggleStyle(.switch) }
                    row("Respond to Program Change","Optional. Only the number set here selects this Patch; connecting or powering on a keyboard selects nothing.") {
                        VStack(alignment:.trailing,spacing:6) {
                            Toggle("Respond to Program Change",isOn:Binding(get:{store.patch.programChangeEnabled == true},set:{store.setProgramChangeEnabled($0)})).labelsHidden().toggleStyle(.switch)
                            if store.patch.programChangeEnabled == true {
                                Stepper(ProgramChangeMapping.title(store.patch.programChangeNumber ?? store.selected),value:Binding(get:{store.patch.programChangeNumber ?? store.selected},set:{store.setProgramChangeNumber($0)}),in:ProgramChangeMapping.values)
                                Text(ProgramChangeMapping.explanation(store.patch.programChangeNumber ?? store.selected)).font(StageTheme.font(11)).foregroundStyle(.secondary).multilineTextAlignment(.trailing).fixedSize(horizontal:false,vertical:true)
                            }
                        }.frame(width:250)
                    }
                    row("Visual state when Patch is selected","Have this Patch recall a specific visual state when it is selected") {
                        Picker("Visual state",selection:$store.setlist.patches[store.selected].visualMode){Text("Don't change").tag(0);Text("Show Effects").tag(1);Text("Show Notes").tag(2)}.pickerStyle(.segmented).labelsHidden().frame(width:335)
                    }
                    SharedProcessingGraphControls().id(store.patch.id)
                    if let imported=store.patch.deconstruction {
                        DisclosureGroup("Imported Sources · "+imported.name) {
                            Text("Original import report. Replacements and edits use the current strips; archived source settings remain available for future translation.").font(.caption)
                            SavedSharedHallImportReport(report:imported,layers:store.patch.layers)
                            SavedSharedGraphImportReport(report:imported,layers:store.patch.layers,current:store.patch.effectiveSharedProcessing)
                            ForEach(imported.sources) {source in
                                VStack(alignment:.leading,spacing:3) {
                                    let destination=source.destinationLayerID.flatMap{id in store.patch.layers.firstIndex{$0.id==id}}
                                    Text(source.name+" · "+source.role.rawValue+" · "+(destination.map{"Strip \($0+1)"} ?? "Not assigned")).font(.headline)
                                    Text(source.compatibilityTitle).font(.caption)
                                    SourceComponentReport(source:source,report:imported)
                                    ForEach(Array(source.findings.enumerated()),id:\.offset){_,note in Text(note).font(.caption).textSelection(.enabled)}
                                }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4)
                            }
                            ForEach(Array(imported.findings.enumerated()),id:\.offset){_,note in Text(note).font(.caption).textSelection(.enabled)}
                        }.padding(16)
                    }
                    if let notes=store.patch.conversionNotes,!notes.isEmpty {
                        VStack(alignment:.leading,spacing:8) {
                            Text("Conversion Notes").font(.headline)
                            ForEach(Array(notes.enumerated()),id:\.offset){_,note in Text(note).font(.caption).textSelection(.enabled)}
                        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:8))
                    }
                }.padding(32)
            }
        }.onDisappear{store.save()}
    }
    private func row<Content:View>(_ title:String,_ description:String,@ViewBuilder content:()->Content)->some View {
        HStack(spacing:20){VStack(alignment:.leading,spacing:6){Text(title).font(StageTheme.font(15,weight:.semibold));if !description.isEmpty {Text(description).font(StageTheme.font(12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)}};Spacer();content()}.padding(16).frame(minHeight:80).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:8))
    }
}
struct TransposeEditor: View {
    @EnvironmentObject var store: PerformanceStore
    var body: some View {
        EditorFrame(title: "Transpose") {
            ScrollView {
                VStack(spacing: 24) {
                    HStack(alignment: .top, spacing: 15) { keyGrid("Play In", play: true); keyGrid("Hear In", play: false) }
                    Picker("Direction", selection: Binding(get: { store.patch.keyDirectionResolved }, set: { store.setKeyDirection($0) })) { ForEach(KeyDirection.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
                    Stepper("Octave shift: \(store.patch.octaveShiftResolved > 0 ? "+" : "")\(store.patch.octaveShiftResolved)", value: Binding(get: { store.patch.octaveShiftResolved }, set: { store.setOctaveShift($0) }), in: PatchTransposition.minimumOctave...PatchTransposition.maximumOctave)
                    Text("\(StageTheme.notes[store.patch.playIn]) → \(StageTheme.notes[store.patch.hearIn]) sounds \(store.patch.transpose >= 0 ? "+" : "")\(store.patch.transpose) semitones. Direction decides whether a key change moves up or down; the octave shift moves the sounding key without changing either key.").font(.caption).foregroundStyle(.secondary)
                }.padding(20)
            }.onDisappear { store.save() }
        }
    }
    private func keyGrid(_ title: String, play: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                ForEach(0..<12) { key in Button(StageTheme.notes[key]) { play ? store.setPlayKey(key) : store.setHearKey(key) }.buttonStyle(StageButtonStyle(selected: (play ? store.patch.playIn : store.patch.hearIn) == key)) }
            }
        }
    }
}
struct TempoEditor: View {
    @EnvironmentObject var store: PerformanceStore
    var body: some View {
        EditorFrame(title: "Tempo") {
            VStack(spacing: 25) {
                Button("TAP TEMPO") { store.tapTempo() }.font(.title).frame(maxWidth: .infinity).frame(height: 150).background(StageTheme.raised, in: RoundedRectangle(cornerRadius: 10)).buttonStyle(.plain)
                Stepper("\(Int(store.performedTempo)) BPM", value: Binding(get: { store.performedTempo }, set: { store.updateTempo($0) }), in: 20...300)
                HStack { Text("Enter BPM"); TextField("\(Int(store.performedTempo))", value: Binding(get: { store.performedTempo }, set: { store.updateTempo($0) }), format: .number).frame(width: 90).textFieldStyle(.roundedBorder) }
                Toggle("Tempo lock (recall this patch’s tempo)", isOn: Binding(get: { store.patch.recallsPatchTempo }, set: { store.setTempoLocked($0) }))
                Toggle("Metronome", isOn: $store.metronome)
                Text(store.patch.recallsPatchTempo ? "4/4 · Tempo lock is on: this patch stores and recalls its own tempo. Sound, accents and level are in Settings → Metronome." : "4/4 · Tempo lock is off: one live tempo carries across patches and is restored at launch. The click follows it. Sound, accents and level are in Settings → Metronome.").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }.padding(25).onDisappear { store.save() }
        }
    }
}
struct SnapshotEditor: View {
    @EnvironmentObject var store: PerformanceStore
    @Environment(\.dismiss) var dismiss
    let index: Int
    @State private var draft: Snapshot
    @State private var custom: Bool
    @State private var beatMode: Bool
    init(index: Int, initial: Snapshot) {
        self.index = index; _draft = State(initialValue: initial)
        _custom = State(initialValue: initial.seconds != nil || initial.beats != nil)
        _beatMode = State(initialValue: initial.beats != nil)
    }
    var body: some View {
        EditorFrame(title: "Snapshot · Customize") {
            Form {
                TextField("Name", text: $draft.name)
                Toggle("Use Custom Transition", isOn: $custom)
                if custom {
                    Picker("Measure transition in", selection: $beatMode) { Text("Time").tag(false); Text("Beats").tag(true) }.pickerStyle(.segmented)
                    if beatMode { Stepper("\(draft.beats ?? 4, specifier: "%.1f") beats", value: Binding(get: { draft.beats ?? 4 }, set: { draft.beats = $0 }), in: 0.25...32, step: 0.25) }
                    else { Slider(value: Binding(get: { draft.seconds ?? store.transition }, set: { draft.seconds = $0 }), in: 0...15); Text("\(draft.seconds ?? store.transition, specifier: "%.1f") seconds") }
                }
                Section("Snapshot Note") { TextEditor(text: Binding(get: { draft.noteText }, set: { draft.note = $0 })).frame(minHeight: 100) }
                Text("Captured snapshots store levels, effect parameters, MIDI effect state, pan, tonic and modulation. Replacing an effect updates that slot across existing snapshots.").font(.caption).foregroundStyle(.secondary)
            }.formStyle(.grouped)
            HStack {
                Button("Discard Changes") { dismiss() }; Spacer()
                Button("Confirm") {
                    if !custom { draft.seconds = nil; draft.beats = nil }
                    else if beatMode { draft.beats = draft.beats ?? 4; draft.seconds = nil }
                    else { draft.seconds = draft.seconds ?? store.transition; draft.beats = nil }
                    store.setlist.patches[store.selected].snapshots[index] = draft; store.save(); dismiss()
                }.buttonStyle(StageButtonStyle(selected: true))
            }.padding(16)
        }
    }
}

struct MIDIEffectEditor: View {
    @EnvironmentObject var store: PerformanceStore
    @Environment(\.dismiss) var dismiss
    let index:Int
    @State private var program=MIDIProgram()
    @State private var enabled=true
    @State private var mapping=0
    @State private var step=0
    @State private var auditionToken: UUID?
    private var chord: Bool { program.kind == .easyChord }
    private var mappingsCount:Int { chord ? (program.chordMappings?.count ?? 0) : (program.sequenceMappings?.count ?? 0) }
    private var sequenceSteps:[MIDISequenceStep] { guard let maps=program.sequenceMappings,maps.indices.contains(mapping) else { return [] };return maps[mapping].steps }
    var body:some View {
        EditorFrame(title:program.kind.title) {
            HStack {
                Menu("Replace Effect") { ForEach(MIDIFXKind.allCases,id:\.self) { kind in Button(kind.title) { select(kind) } } }
                Spacer();Toggle("Effect ON",isOn:$enabled).toggleStyle(.switch)
            }.padding(20)
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    if program.kind == .arpeggiator || program.kind == .sequencer { rateControls }
                    if program.kind == .arpeggiator { arpControls }
                    if program.kind == .octaveUp {
                        Text("Blend controls the velocity of the additional octave note.").font(.caption)
                        ChannelSlider(title:"Blend",value:Binding(get:{program.octaveBlend ?? 1},set:{program.octaveBlend=$0}),range:0...1,suffix:"%")
                    }
                    if chord || program.kind == .sequencer { mappingControls }
                }.padding(20)
            }
            HStack { Button("Discard Changes") { dismiss() };Spacer();Button("Confirm") { var l=store.patch.layers[index];l.midiProgram=program.validated;l.midiEffectEnabled=enabled;l.octaveEffect=false;store.confirmAudition(auditionToken,index:index,layer:l);dismiss() }.buttonStyle(StageButtonStyle(selected:true)) }.padding(16)
        }.onAppear { program=store.patch.layers[index].midiProgram ?? MIDIProgram();enabled=store.patch.layers[index].midiEffectEnabled; auditionToken=store.beginAudition(index) }.onDisappear { store.endAudition(auditionToken) }.onChange(of:program) { _ in preview() }.onChange(of:enabled) { _ in preview() }
    }
    private func preview() { if let token=auditionToken { var layer=store.patch.layers[index]; layer.midiProgram=program.validated; layer.midiEffectEnabled=enabled; layer.octaveEffect=false; store.previewLayer(index,layer,token:token) } }
    private func select(_ kind:MIDIFXKind) {
        program=MIDIProgram();program.kind=kind;program.subdivision=0.5;mapping=0;step=0
        if kind == .arpeggiator { program.arpVelocities=Array(repeating:1,count:16) }
        if kind == .easyChord { program.chordMappings=[MIDIChordMapping(input:60,output:[60,64,67])] }
        if kind == .sequencer { program.sequenceMappings=[MIDISequenceMapping(input:60,steps:Array(repeating:MIDISequenceStep(pitch:60),count:16))] }
    }
    private var rateControls:some View {
        VStack(spacing:12) {
            Toggle("Tempo Sync",isOn:Binding(get:{program.freeRateSeconds == nil},set:{program.freeRateSeconds=$0 ? nil:0.1}))
            if program.freeRateSeconds == nil {
                Picker("Subdivision",selection:$program.subdivision) {
                    ForEach([128,96,64,48,32,24,16,12,8,6,4,3,2,1],id:\.self) { division in Text("1/\(division)").tag(4.0/Double(division)) }
                }
            } else {
                HStack {Text("Rate");Slider(value:Binding(get:{program.freeRateSeconds ?? 0.1},set:{program.freeRateSeconds=$0}),in:0.01...1);Text("\(Int((program.freeRateSeconds ?? 0.1)*1000)) ms").monospacedDigit()}
            }
            HStack { Text("Gate");Slider(value:$program.gate,in:0.01...2);Text("\(Int(program.gate*100)) %").monospacedDigit() }
            if program.kind == .arpeggiator {
                Picker("Groove",selection:Binding(get:{program.swingGridBeats == 0.5 ? 1:program.swingGridBeats == 0.25 ? 2:program.swingGridBeats == 0.125 ? 3:0},set:{value in program.swingGridBeats=value==0 ? nil:[0.5,0.25,0.125][value-1];program.swingAmount=program.swingAmount ?? 0})) {Text("Straight").tag(0);Text("Swing 8").tag(1);Text("Swing 16").tag(2);Text("Swing 32").tag(3)}
                if program.swingGridBeats != nil {HStack{Text("Swing Amount");Slider(value:Binding(get:{program.swingAmount ?? 0},set:{program.swingAmount=$0}),in:0...1);Text("\(Int((program.swingAmount ?? 0)*100)) %")}}
                Toggle("Hold",isOn:Binding(get:{program.hold ?? false},set:{program.hold=$0}))
                Toggle("Retrigger on Note",isOn:Binding(get:{program.retriggerOnNote ?? false},set:{program.retriggerOnNote=$0}))
                DisclosureGroup("Pattern Controls") {
                    Stepper("Offset: \(program.patternOffset ?? 0)",value:Binding(get:{program.patternOffset ?? 0},set:{program.patternOffset=$0}),in:0...127)
                    Toggle("Infinite Repeats",isOn:Binding(get:{program.repeatCount == nil},set:{program.repeatCount=$0 ? nil:1}))
                    if program.repeatCount != nil {Stepper("Repeats: \(program.repeatCount ?? 1)",value:Binding(get:{program.repeatCount ?? 1},set:{program.repeatCount=$0}),in:1...128)}
                    Toggle("Beat Retrigger",isOn:Binding(get:{program.retriggerBeats != nil},set:{program.retriggerBeats=$0 ? 4:nil}))
                    if program.retriggerBeats != nil {HStack{Text("Retrigger Beats");Slider(value:Binding(get:{program.retriggerBeats ?? 4},set:{program.retriggerBeats=$0}),in:0.03125...128);Text("\(program.retriggerBeats ?? 4,specifier:"%.2f")")}}
                    Toggle("Velocity Decay",isOn:Binding(get:{program.velocityTarget != nil},set:{program.velocityTarget=$0 ? 0.5:nil;program.velocityDecaySeconds=$0 ? 1:nil}))
                    if program.velocityTarget != nil {
                        ChannelSlider(title:"Target Velocity",value:Binding(get:{program.velocityTarget ?? 0.5},set:{program.velocityTarget=$0}),range:0...1)
                        HStack{Text("Decay Seconds");Slider(value:Binding(get:{program.velocityDecaySeconds ?? 1},set:{program.velocityDecaySeconds=$0}),in:0.001...60);Text("\(program.velocityDecaySeconds ?? 1,specifier:"%.2f")")}
                        Toggle("Retrigger Velocity",isOn:Binding(get:{program.retriggerVelocity ?? false},set:{program.retriggerVelocity=$0}))
                    }
                    Stepper("Transpose Steps: \(program.transposeSteps ?? 0)",value:Binding(get:{program.transposeSteps ?? 0},set:{program.transposeSteps=$0}),in:0...8)
                    Stepper("Transpose Distance: \(program.transposeDistance ?? 12)",value:Binding(get:{program.transposeDistance ?? 12},set:{program.transposeDistance=$0}),in:-48...48)
                }
            }
        }
    }
    private var arpControls:some View {
        VStack(alignment:.leading,spacing:18) {
            Picker("Style",selection:$program.style) { ForEach(MIDIArpStyle.allCases,id:\.self) { style in Text(style.title).tag(style) } }
            Stepper("Octaves: \(program.octaves)",value:$program.octaves,in:1...4)
            Stepper("Steps: \(program.arpVelocities?.count ?? 16)",value:Binding(get:{program.arpVelocities?.count ?? 16},set:{count in var values=program.arpVelocities ?? Array(repeating:1,count:16);if count>values.count {values += Array(repeating:1,count:count-values.count)} else {values=Array(values.prefix(count))};program.arpVelocities=values}),in:1...128)
            ScrollView(.horizontal) {
                HStack(spacing:8) { ForEach(0..<(program.arpVelocities?.count ?? 16),id:\.self) { i in
                    VStack { Text("\(i+1)");VerticalFader(gain:Binding(get:{program.arpVelocities?[i] ?? 1},set:{var values=program.arpVelocities ?? Array(repeating:1,count:16);values[i]=$0;program.arpVelocities=values}),color:StageTheme.selected,label:"Step \(i+1) velocity",decibels:false).frame(width:32,height:110);Text("\(Int((program.arpVelocities?[i] ?? 1)*100))").font(.caption) }
                } }
            }
        }
    }
    @ViewBuilder private var mappingControls:some View {
        if chord && program.chordMappings == nil {
            Picker("Chord",selection:$program.chordIntervals) {Text("Major").tag([0,4,7]);Text("Minor").tag([0,3,7]);Text("Power").tag([0,7,12]);Text("Octaves").tag([0,12])}
            Button("Use Input → Output Mappings") {program.chordMappings=[MIDIChordMapping(input:60,output:program.chordIntervals.map{60+$0})]}
        } else if !chord && program.sequenceMappings == nil {
            ForEach(program.steps.indices,id:\.self) { i in HStack {Toggle("Step \(i+1)",isOn:$program.steps[i].enabled);Stepper("\(program.steps[i].pitch) st",value:$program.steps[i].pitch,in:-48...48)} }
            Button("Use Input → Output Mappings") {program.sequenceMappings=[MIDISequenceMapping(input:60,steps:program.steps.map{MIDISequenceStep(pitch:min(127,max(0,60+$0.pitch)),velocity:$0.velocity,enabled:$0.enabled)})]}
        } else {
            HStack { Text("Input → Output").font(StageTheme.font(17,weight:.bold));Spacer();Button(chord ? "Add Chord" : "Add Sequence") { addMapping() }.disabled(mappingsCount>=128) }
            if mappingsCount>0 {
                ScrollView(.horizontal) { HStack {ForEach(0..<mappingsCount,id:\.self) { i in Button("\(i+1)") {mapping=i;step=0}.buttonStyle(StageButtonStyle(selected:mapping==i))}} }
                Stepper("Input: \(mappedInput + 1) · \(noteName(mappedInput))",value:Binding(get:{mappedInput},set:{value in if chord {guard !program.chordMappings!.enumerated().contains(where:{$0.offset != mapping && $0.element.input==value}) else {return};program.chordMappings![mapping].input=value} else {guard !program.sequenceMappings!.enumerated().contains(where:{$0.offset != mapping && $0.element.input==value}) else {return};program.sequenceMappings![mapping].input=value}}),in:0...127)
                Button("Delete Mapping",role:.destructive) {if chord {program.chordMappings!.remove(at:mapping)} else {program.sequenceMappings!.remove(at:mapping)};mapping=max(0,min(mapping,mappingsCount-1));step=0}
                if !chord { sequenceControls }
                noteGrid
            }
        }
    }
    private var mappedInput:Int {
        if chord,let maps=program.chordMappings,maps.indices.contains(mapping) {return maps[mapping].input}
        if let maps=program.sequenceMappings,maps.indices.contains(mapping) {return maps[mapping].input}
        return 60
    }
    private func addMapping() {
        let used = chord ? Set(program.chordMappings?.map(\.input) ?? []) : Set(program.sequenceMappings?.map(\.input) ?? [])
        guard let note=(0...127).first(where:{!used.contains($0)}) else {return}
        if chord {program.chordMappings!.append(MIDIChordMapping(input:note,output:[note]))}
        else {program.sequenceMappings!.append(MIDISequenceMapping(input:note,steps:Array(repeating:MIDISequenceStep(pitch:note),count:16)))}
        mapping=mappingsCount-1;step=0
    }
    private var sequenceControls:some View {
        VStack(alignment:.leading,spacing:15) {
            ChannelSlider(title:"Velocity",value:Binding(get:{program.sequenceVelocity ?? 1},set:{program.sequenceVelocity=$0}),range:0...1,suffix:"%")
            Stepper("Steps: \(sequenceSteps.count)",value:Binding(get:{sequenceSteps.count},set:{count in var steps=sequenceSteps;if count>steps.count {steps += Array(repeating:MIDISequenceStep(pitch:mappedInput),count:count-steps.count)} else {steps=Array(steps.prefix(count))};program.sequenceMappings![mapping].steps=steps;step=min(step,max(0,count-1))}),in:1...128)
            ScrollView(.horizontal) { HStack(spacing:7) {ForEach(sequenceSteps.indices,id:\.self) { i in
                Button {step=i} label:{VStack(spacing:6) {Text("\(i+1)");Text(sequenceSteps[i].enabled ? noteName(sequenceSteps[i].pitch) : "Rest").font(.caption);Text("\(Int(sequenceSteps[i].velocity*100)) %").font(.caption2)}}.buttonStyle(StageButtonStyle(selected:step==i))
            }} }
            if sequenceSteps.indices.contains(step) {
                Toggle("Step \(step+1) On",isOn:Binding(get:{sequenceSteps[step].enabled},set:{program.sequenceMappings![mapping].steps[step].enabled=$0}))
                ChannelSlider(title:"Step Velocity",value:Binding(get:{sequenceSteps[step].velocity},set:{program.sequenceMappings![mapping].steps[step].velocity=$0}),range:0...1,suffix:"%")
                HStack {Button("Move Left") {program.sequenceMappings![mapping].steps.swapAt(step,step-1);step-=1}.disabled(step==0);Button("Move Right") {program.sequenceMappings![mapping].steps.swapAt(step,step+1);step+=1}.disabled(step>=sequenceSteps.count-1)}
            }
        }
    }
    private var noteGrid:some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:3),count:16),spacing:3) {
            ForEach(0...127,id:\.self) { note in
                let selected=chord ? (program.chordMappings?[mapping].output.contains(note) ?? false) : (sequenceSteps.indices.contains(step) && sequenceSteps[step].pitch==note)
                Button("\(note+1)") {
                    if chord {var notes=program.chordMappings![mapping].output;if notes.contains(note) {notes.removeAll{$0==note}} else {notes.append(note)};program.chordMappings![mapping].output=notes.sorted()}
                    else if sequenceSteps.indices.contains(step) {program.sequenceMappings![mapping].steps[step].pitch=note}
                }.font(StageTheme.font(11)).frame(maxWidth:.infinity).frame(height:24).buttonStyle(.plain).background(selected ? StageTheme.selected : StageTheme.raised,in:RoundedRectangle(cornerRadius:3)).foregroundStyle(selected ? StageTheme.base : .white).accessibilityLabel("Output note \(noteName(note))")
            }
        }
    }
    private func noteName(_ note:Int)->String { "\(StageTheme.notes[note%12])\(note/12-1)" }
}
extension MIDIArpStyle {
    var title:String {switch self {case .up:return "Up";case .down:return "Down";case .upDown:return "Up-Down";case .downUp:return "Down-Up";case .random:return "Random";case .chord:return "Chord";case .asPlayed:return "As Played"}}
}
extension MIDIFXKind {
    var title: String { switch self { case .bypass: return "No Effect"; case .arpeggiator: return "Arpeggiator"; case .easyChord: return "Easy Chord"; case .octaveUp: return "Octave Up"; case .sequencer: return "Sequencer" } }
}

struct SharedProcessingGraphControls:View {
    @EnvironmentObject var store:PerformanceStore
    @State private var from:UUID?
    @State private var to:UUID?
    @State private var newLevel:Float=1
    private var plan:SharedProcessingGraphPlan {store.patch.effectiveSharedProcessing ?? SharedProcessingGraphPlan(stages:[])}
    private var proposed:SharedProcessingGraphPlan? {
        guard let from,let to else{return nil}
        var next=plan;next.connections.append(.init(fromStageID:from,toStageID:to,level:newLevel));return next
    }
    private func commit(_ stage:SharedProcessingStage?,replacing id:UUID)->Bool {
        var next=plan
        if let stage {
            if let i=next.stages.firstIndex(where:{$0.id==id}) {next.stages[i]=stage}
        } else {
            next.stages.removeAll{$0.id==id}
            next.connections.removeAll{$0.fromStageID==id || $0.toStageID==id}
        }
        return store.setSharedProcessingGraph(next.stages.isEmpty ? nil:next)
    }
    private func linkLevel(_ index:Int)->Binding<Float> {
        Binding(get:{plan.connections.indices.contains(index) ? plan.connections[index].level:0},set:{value in
            var next=plan;guard next.connections.indices.contains(index) else{return};next.connections[index].level=value
            _ = store.setSharedProcessingGraph(next)
        })
    }
    private func name(_ id:UUID)->String {plan.stages.first{$0.id==id}?.name ?? "Unavailable bus"}
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Shared Buses").font(.headline)
            Text("Each bus owns one processor chain. Strip sends enter that bus directly; bus connections carry audio after its return level. Tonic stays independent. Imported source buses are not translated automatically.").font(.caption).foregroundStyle(.secondary)
            ForEach(plan.stages) {stage in
                DisclosureGroup(stage.name) {
                    SharedProcessingPatchControls(initial:stage,onCommit:{commit($0,replacing:stage.id)}).id(stage.id)
                }
            }
            Button("Add Shared Bus") {
                var next=plan
                next.stages.append(SharedProcessingStage(name:"Shared Bus \(next.stages.count+1)",rack:ImportedRack(effects:[AudioEffect.factoryDefault(kind:9)]),inputs:[]))
                _ = store.setSharedProcessingGraph(next)
            }.disabled(plan.stages.count>=8 || store.patchLock)
            if !plan.stages.isEmpty {Text("Removing a bus also removes its incoming and outgoing connections.").font(.caption).foregroundStyle(.secondary)}
            if plan.stages.count>1 {
                Text("Bus Connections").font(.subheadline.bold())
                ForEach(Array(plan.connections.enumerated()),id:\.offset) {index,link in
                    VStack(alignment:.leading) {
                        Text(name(link.fromStageID)+" → "+name(link.toStageID))
                        HStack {
                            Slider(value:linkLevel(index),in:0...1).accessibilityLabel("Bus Connection · \(name(link.fromStageID)) to \(name(link.toStageID))")
                            Text("\(Int(link.level*100))%").monospacedDigit().frame(width:45)
                            Button("Remove Connection") {var next=plan;next.connections.remove(at:index);_ = store.setSharedProcessingGraph(next)}
                        }.disabled(store.patchLock)
                    }
                }
                Text("Connection level edits apply immediately. Feedback loops and duplicate connections are refused.").font(.caption).foregroundStyle(.secondary)
                Picker("From Bus",selection:$from) {Text("Choose source").tag(Optional<UUID>.none);ForEach(plan.stages){Text($0.name).tag(Optional($0.id))}}
                Picker("To Bus",selection:$to) {Text("Choose destination").tag(Optional<UUID>.none);ForEach(plan.stages){Text($0.name).tag(Optional($0.id))}}
                Slider(value:$newLevel,in:0...1).accessibilityLabel("New Bus Connection Level")
                Button("Connect Buses") {if let proposed,store.setSharedProcessingGraph(proposed) {from=nil;to=nil}}.disabled(proposed?.valid(layers:store.patch.layers) != true || store.patchLock)
            }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:8))
    }
}

/// Edits an authored shared chain. Draft controls do not alter playback until
/// Confirm succeeds; dismissing Patch Settings discards the unconfirmed draft.
struct SharedProcessingPatchControls:View {
    @EnvironmentObject var store:PerformanceStore
    @State private var draft:SharedProcessingStage
    @State private var editing=false
    let initial:SharedProcessingStage?
    let onCommit:(SharedProcessingStage?)->Bool
    init(initial:SharedProcessingStage?,onCommit:@escaping(SharedProcessingStage?)->Bool) {
        self.initial=initial;self.onCommit=onCommit
        _draft=State(initialValue:initial ?? Self.empty())
    }
    private static func empty()->SharedProcessingStage {
        SharedProcessingStage(name:"Shared Chain",rack:ImportedRack(effects:[AudioEffect.factoryDefault(kind:9)]),inputs:[])
    }
    private func effect(_ index:Int)->Binding<AudioEffect> {
        Binding(get:{draft.rack.effects.indices.contains(index) ? draft.rack.effects[index]:AudioEffect()},set:{value in
            guard draft.rack.effects.indices.contains(index) else{return};draft.rack.effects[index]=value
        })
    }
    private func parameter(_ index:Int,_ descriptor:AudioEffectParameterDescriptor)->Binding<Float> {
        Binding(get:{effect(index).wrappedValue.values[descriptor.index]},set:{value in
            var fx=effect(index).wrappedValue,values=fx.values;values[descriptor.index]=value;fx.parameters=values;effect(index).wrappedValue=fx
        })
    }
    private func send(_ layer:Layer)->Binding<Float> {
        Binding(get:{draft.inputs.first{$0.layerID==layer.id}?.level ?? 0},set:{value in
            if let index=draft.inputs.firstIndex(where:{$0.layerID==layer.id}) {draft.inputs[index].level=value}
            else {draft.inputs.append(.init(layerID:layer.id,level:value))}
        })
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(initial?.name ?? "Shared Bus").font(.headline)
            if editing {
                Text("Changes apply on Confirm. Closing Patch Settings discards this draft.").font(.caption).foregroundStyle(.secondary)
                TextField("Chain name",text:$draft.name)
                HStack {Text("Return Level");Slider(value:$draft.returnLevel,in:0...1).accessibilityLabel("Shared Chain Return");Text("\(Int(draft.returnLevel*100))%").monospacedDigit()}
                Toggle("Send Bus to Main Output",isOn:Binding(get:{draft.mainOutput != false},set:{draft.mainOutput=$0}))
                Text("Post-fader Sends").font(.subheadline.bold())
                ForEach(Array(store.patch.layers.enumerated()),id:\.element.id) {index,layer in
                    HStack {
                        Text("\(index+1) · \(layer.name)").frame(width:220,alignment:.leading)
                        Slider(value:send(layer),in:0...1).accessibilityLabel("Shared Chain Send · \(layer.name)")
                        Text("\(Int(send(layer).wrappedValue*100))%").monospacedDigit().frame(width:45)
                    }.disabled(layer.external==nil || layer.midiDestinationID != nil)
                }
                Text("Sends follow each strip's fader and pan. Direct output is controlled in the strip's Routing settings. Tonic stays independent. This chain is saved with the patch; source buses are not replaced automatically.").font(.caption).foregroundStyle(.secondary)
                Text("Processor Order").font(.subheadline.bold())
                ForEach(draft.rack.effects.indices,id:\.self) {index in
                    DisclosureGroup("\(index+1) · \(draft.rack.effects[index].title)") {
                        VStack(alignment:.leading,spacing:10) {
                            Picker("Processor \(index+1)",selection:Binding(get:{effect(index).wrappedValue.kind},set:{kind in effect(index).wrappedValue=AudioEffect.factoryDefault(kind:kind)})) {
                                ForEach(AudioEffectCatalog.pickerOrder,id:\.self){kind in Text(AudioEffectCatalog.names[kind]).tag(kind)}
                            }
                            Toggle("Processor Enabled",isOn:effect(index).enabled)
                            ForEach(AudioEffectCatalog.descriptors(for:effect(index).wrappedValue.kind)) {descriptor in
                                HStack {Text(descriptor.name).frame(width:170,alignment:.leading);Slider(value:parameter(index,descriptor),in:descriptor.minimum...descriptor.maximum).accessibilityLabel("Shared Processor \(index+1) · \(descriptor.name)");Text(String(format:"%.2f %@",parameter(index,descriptor).wrappedValue,descriptor.unit)).monospacedDigit().frame(width:90)}
                            }
                            HStack {
                                Button("Move Earlier"){draft.rack.effects.swapAt(index,index-1)}.disabled(index==0)
                                Button("Move Later"){draft.rack.effects.swapAt(index,index+1)}.disabled(index+1==draft.rack.effects.count)
                                Spacer()
                                Button("Remove Processor"){draft.rack.effects.remove(at:index)}.disabled(draft.rack.effects.count==1)
                            }
                        }.padding(.vertical,8)
                    }
                }
                if draft.rack.audioRacks?.isEmpty == false {Text("This chain also contains nested audio routing. It is retained while editing these top-level processors.").font(.caption)}
                Button("Add Processor"){draft.rack.effects.append(AudioEffect.factoryDefault(kind:9))}.disabled(draft.rack.effects.count>=12)
                HStack {
                    Button("Discard Chain Changes"){draft=initial ?? Self.empty();editing=false}
                    Spacer()
                    Button("Confirm Shared Chain") {if onCommit(draft) {editing=false}}.disabled(!draft.valid(layers:store.patch.layers) || store.patchLock)
                }
            } else if let stage=initial {
                Text(stage.name+" · \(stage.rack.effectCount) processors · \(stage.inputs.filter{$0.level>0}.count) sends")
                HStack {
                    Button("Edit Shared Chain"){draft=stage;editing=true}
                    Spacer()
                    Button("Remove Shared Bus"){if onCommit(nil) {draft=Self.empty()}}
                }.disabled(store.patchLock)
            } else {
                Text("This shared bus processes audio from selected sound strips. Imported source effects remain in their compatibility report until explicitly translated.").font(.caption).foregroundStyle(.secondary)
                Button("Create Shared Chain"){draft=Self.empty();editing=true}.disabled(store.patchLock)
            }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:8))
    }
}

struct SnapshotNoteEditor: View {
    @EnvironmentObject var store: PerformanceStore
    @Environment(\.dismiss) var dismiss
    let index: Int
    @State var draft: Snapshot
    init(index: Int, initial: Snapshot) { self.index = index; _draft = State(initialValue: initial) }
    var body: some View {
        EditorFrame(title: "Snapshot Note · Five Lines",height:360) {
            Picker("Alignment", selection: Binding(get: { draft.alignment ?? 0 }, set: { draft.alignment = $0 })) { Text("Left").tag(0); Text("Center").tag(1); Text("Right").tag(2) }.pickerStyle(.segmented).padding(.horizontal,20)
            TextEditor(text: Binding(get: { draft.noteText }, set: { draft.note = $0.components(separatedBy: "\n").prefix(5).joined(separator: "\n") })).font(StageTheme.font(22)).padding(20).frame(minHeight: 150)
            HStack { Button("Discard Changes") { dismiss() }; Spacer(); Button("Confirm") { store.setlist.patches[store.selected].snapshots[index] = draft; store.save(); dismiss() }.buttonStyle(StageButtonStyle(selected: true)) }.padding(20)
        }
    }
}

/// Predelay retains the serialized 0–200 scale. Source core interprets it as
/// normalized CreamCoat predelay; legacy reverbs retain literal milliseconds.
struct PrimaVerbControls: View {
    var sourceCore=false
    var denseCore=false
    @Binding var values:[Float]
    private var sizes:[String] {denseCore ? ["Studio","Medium Room","Large Room","Medium Hall","Large Hall","Ambient Hall","Cathedral"]:["Small Room","Medium Room","Large Room","Medium Hall","Large Hall","Ambient Hall","Cathedral"]}
    private func value(_ index:Int)->Binding<Float> {Binding(get:{values[index]},set:{values[index]=$0})}
    private var sizeIndex:Int {min(6,max(0,Int((values[0]*6).rounded())))}
    private func section<Content:View>(_ title:String,@ViewBuilder content:()->Content)->some View {
        let panelContent = content()
        return EffectPanel(title: title) {
            panelContent.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private func knob(_ index:Int,_ name:String?=nil)->some View {
        let descriptor=AudioEffectCatalog.descriptors(for:13)[index]
        return InlineEffectKnob(descriptor:.init(index:index,name:name ?? descriptor.name,minimum:descriptor.minimum,maximum:descriptor.maximum,defaultValue:descriptor.defaultValue,unit:descriptor.unit),value:value(index))
    }
    private func fader(_ index:Int,_ title:String)->some View {
        VStack(spacing:8){Text(title).font(.caption);VerticalFader(gain:value(index),color:StageTheme.selected,label:title,decibels:false).frame(width:48,height:286);Text("\(Int((values[index]*100).rounded())) %").font(StageTheme.font(13,weight:.semibold))}.frame(maxWidth:.infinity)
    }
    var body:some View {
        HStack(spacing:5){
            VStack(spacing:5){
                section("Settings") {
                    HStack(spacing:18){
                        VStack(alignment:.leading,spacing:7){Text("Reverb Size").font(.caption).foregroundStyle(.secondary)
                            HStack(spacing:6){Button{values[0]=Float(sizeIndex-1)/6}label:{Image(systemName:"chevron.left")}.disabled(sizeIndex==0).accessibilityLabel("Previous reverb size");Text(sizes[sizeIndex]).font(StageTheme.font(14,weight:.semibold)).frame(minWidth:112);Button{values[0]=Float(sizeIndex+1)/6}label:{Image(systemName:"chevron.right")}.disabled(sizeIndex==6).accessibilityLabel("Next reverb size")}.buttonStyle(.plain).padding(12).background(StageTheme.raised,in:RoundedRectangle(cornerRadius:6))
                        }
                        if denseCore {knob(1).help("Wet-only predelay in milliseconds; the dry signal has no added delay")}
                        else {InlineEffectKnob(descriptor:.init(index:1,name:"Predelay",minimum:0,maximum:1,defaultValue:0,unit:"%"),value:Binding(get:{values[1]/200},set:{values[1]=$0*200})).help(sourceCore ? "Normalized reverb predelay; 100% is the processor’s full predelay range" : "Legacy predelay: 100% is 200 ms")}
                    }
                }
                section("Character"){HStack(spacing:8){knob(2);knob(3);knob(4)}}
                section("Modulation"){HStack(spacing:8){knob(9);knob(5,"Chorus AMT");knob(6,"Chorus Rate")}}
            }
            section("Output"){HStack(spacing:12){fader(7,"Dry");fader(8,"Wet")}}.frame(width:180)
        }.frame(height:444)
    }
}

struct InlineEffectKnob:View {
    let descriptor:AudioEffectParameterDescriptor
    @Binding var value:Float
    @State private var initial:Float?
    private var logarithmic:Bool {descriptor.unit=="Hz" && descriptor.minimum>0 && descriptor.maximum/descriptor.minimum>10}
    private var position:Float {let v=min(descriptor.maximum,max(descriptor.minimum,value));return logarithmic ? log(v/descriptor.minimum)/log(descriptor.maximum/descriptor.minimum):(v-descriptor.minimum)/(descriptor.maximum-descriptor.minimum)}
    private func set(_ p:Float){let x=min(1,max(0,p));value=logarithmic ? descriptor.minimum*pow(descriptor.maximum/descriptor.minimum,x):descriptor.minimum+x*(descriptor.maximum-descriptor.minimum)}
    var body:some View {
        HStack(spacing:7){
            ZStack{
                Circle().trim(from:0.13,to:0.87).stroke(.white.opacity(0.14),lineWidth:2).rotationEffect(.degrees(90))
                Circle().trim(from:0.13,to:0.13+0.74*CGFloat(position)).stroke(StageTheme.selected,lineWidth:2).rotationEffect(.degrees(90))
                Circle().fill(LinearGradient(colors:[StageTheme.raised,StageTheme.base],startPoint:.topLeading,endPoint:.bottomTrailing)).padding(5).shadow(color:.black.opacity(0.4),radius:3,y:2)
                Capsule().fill(StageTheme.selected).frame(width:2,height:11).offset(y:-13).rotationEffect(.degrees(-133+Double(position)*266))
            }.frame(width:44,height:44).contentShape(Circle()).gesture(DragGesture(minimumDistance:0).onChanged{v in if initial==nil{initial=position};set(initial!-Float(v.translation.height)/180)}.onEnded{_ in initial=nil})
                .accessibilityElement().accessibilityLabel(descriptor.name).accessibilityValue("\(descriptor.unit == "%" ? value*100:value) \(descriptor.unit)").accessibilityAdjustableAction{set(position+($0 == .increment ? 0.02 : -0.02))}
            VStack(alignment:.leading,spacing:3){Text(descriptor.name).font(StageTheme.font(11)).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing:3){TextField(descriptor.name,value:Binding(get:{descriptor.unit=="%" ? value*100:value},set:{v in guard v.isFinite else{return};let raw=descriptor.unit=="%" ? v/100:v;value=min(descriptor.maximum,max(descriptor.minimum,raw))}),format:.number.precision(.fractionLength(0))).textFieldStyle(.plain).font(StageTheme.font(13,weight:.semibold)).frame(minWidth:25,maxWidth:55).accessibilityLabel("\(descriptor.name) value");Text(descriptor.unit).font(StageTheme.font(11)).foregroundStyle(StageTheme.selected)}
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

/// The import binding is historical provenance; current routes can be edited independently.
private struct SavedSharedHallImportReport:View {
    let report:PerformanceDeconstruction
    let layers:[Layer]
    var body:some View {
        if let binding=report.reviewedSharedHall {
            VStack(alignment:.leading,spacing:8) {
                Text("Reviewed Shared Hall Replacement").font(.headline)
                Text((report.sources.first{$0.id==binding.sourceBusID}?.name ?? "Unknown source bus")+" → Native Large Hall").font(.caption)
                Text("Manual approximation accepted at import. Original effects remain archived. Current configuration is shown below; audio readiness is checked separately.").font(.caption).foregroundStyle(.secondary)
                ForEach(report.sharedHallInputReviews(in:layers)) {input in
                    VStack(alignment:.leading,spacing:3) {
                        Text(input.sourceName+" · reviewed send "+String(format:"%.2f",input.reviewedSend)).font(.caption.weight(.semibold))
                        if let index=input.stripIndex {Text("Current strip \(index+1): "+(input.stripName ?? "")).font(.caption)}
                        switch input.assignment {
                        case .omitted:Text("No assigned strip; source metadata retained.").font(.caption)
                        case .removed:Text("Assigned strip was removed; no current route.").font(.caption)
                        case .unavailable:Text("Assigned strip has no internal audio instrument; no current hall send.").font(.caption)
                        case .configured,.changed:
                            if let route=input.currentRoute {
                                Text("Current native send "+String(format:"%.2f",route.sharedHallSend)+" · Main output "+(route.mainOutput ? "on":"off")).font(.caption)
                            }
                            if input.instrumentChanged {Text("Instrument changed since import; original source identity is retained above.").font(.caption)}
                            Text(input.assignment == .configured ? "Configured route matches the import review.":"Current configuration differs from the import review.").font(.caption)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,8)
        }
    }
}
