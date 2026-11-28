import SwiftUI

private struct StageMIDILearningKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    var stageMIDILearning: Bool {
        get { self[StageMIDILearningKey.self] }
        set { self[StageMIDILearningKey.self] = newValue }
    }
}
extension View {
    func midiLearnControl(_ target: MIDIControlTarget?) -> some View {
        modifier(StageMIDILearnControl(target: target))
    }
}
private struct StageMIDILearnControl: ViewModifier {
    @Environment(\.stageMIDILearning) private var active
    @EnvironmentObject private var store: PerformanceStore
    let target: MIDIControlTarget?

    func body(content: Content) -> some View {
        if active {
            content
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .opacity(target == nil ? 0.34 : 0.78)
                .overlay {
                    if let target {
                        let listening = store.learningTarget == target
                        Button { store.beginMIDILearn(target) } label: {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(listening ? StageTheme.focus.opacity(0.22) : StageTheme.focus.opacity(0.05))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(StageTheme.focus, style: StrokeStyle(lineWidth: listening ? 3 : 1.5, dash: listening ? [] : [2, 3]))
                                }
                                .overlay(alignment: .topTrailing) {
                                    if let cc = store.assignedCC(target) {
                                        Text("CC \(cc)").font(StageTheme.font(11, weight: .semibold))
                                            .padding(4).background(StageTheme.base, in: RoundedRectangle(cornerRadius: 4))
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Learn \(target.title)")
                        .accessibilityValue(listening ? "Listening" : store.assignedCC(target).map { "CC \($0)" } ?? "Unassigned")
                        .accessibilityAddTraits(listening ? .isSelected : [])
                    }
                }
        } else {
            content
        }
    }
}

struct MIDIControlLearnView: View {
    @EnvironmentObject private var store: PerformanceStore
    @Environment(\.dismiss) private var dismiss
    private let general: [MIDIControlTarget] = [.master, .modulation, .sustain, .previousPatch, .nextPatch, .panic]
    /// Builds learnable bypass and parameter targets for effects in loaded sounds.
    private var effectTargets: [MIDIControlTarget] {
        var targets: [MIDIControlTarget] = []
        for layer in store.patch.layers.indices where store.patch.layers[layer].loaded {
            for slot in store.patch.layers[layer].effects.indices {
                let effect = store.patch.layers[layer].effects[slot]
                guard effect.kind > 0 else { continue }
                targets.append(.effectEnabled(layer, slot, effect.kind))
                targets += AudioEffectCatalog.descriptors(for: effect.kind).map {
                    MIDIControlTarget.effectParameter(layer, slot, effect.kind, $0.index)
                }
                if effect.importedDelay?.dryGain != nil {
                    targets += [MIDIControlTarget.effectParameter(layer, slot, effect.kind, 4),
                                MIDIControlTarget.effectParameter(layer, slot, effect.kind, 5)]
                }
                if effect.importedDelay != nil {
                    targets += [MIDIControlTarget.effectParameter(layer, slot, effect.kind, 26),
                                MIDIControlTarget.effectParameter(layer, slot, effect.kind, 27)]
                }
            }
        }
        return targets
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("MIDI Learn").font(StageTheme.font(20, weight: .bold))
                    Text("\(store.deviceCount) MIDI input\(store.deviceCount == 1 ? "" : "s") connected").font(StageTheme.font(12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reset All") { store.resetMIDILearn() }.buttonStyle(StageButtonStyle()).help("Remove every learned controller assignment; fixed modulation, sustain, panic and program-change routes remain")
                Button { store.learningTarget = nil; dismiss() } label: { Image(systemName: "xmark").font(.system(size: 18)).frame(width: CGFloat(StageA11y.denseWidth(.midiLearnClose)), height: CGFloat(StageA11y.denseHeight(.midiLearnClose))) }.buttonStyle(.plain).accessibilityLabel("Close MIDI Learn")
            }.padding(20).background(StageTheme.base)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(store.learningTarget.map { "Listening for \($0.title)…" } ?? "Select a control, then move a hardware knob, fader or button.").font(StageTheme.font(14, weight: .semibold))
                        Text("CC 1 (modulation), 64 (sustain), 120 and 123 (panic) keep their fixed routes. Use another CC to learn an assignment.").font(StageTheme.font(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if store.learningTarget != nil {
                            Button("Cancel Listening") { store.learningTarget = nil }.buttonStyle(StageButtonStyle())
                        }
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(StageTheme.raised.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                    section("GENERAL CONTROLS", targets: general)
                    section("TONIC PAD", targets: [.tonicLevel, .tonicBrightness, .tonicShimmer])
                    section("SOUND LEVELS", targets: (0..<min(15, store.patch.layers.count)).map { .soundLevel($0) })
                    let snapshots = Array(store.patch.snapshots.indices.prefix(16)).map { MIDIControlTarget.snapshot($0) }
                    if !snapshots.isEmpty { section("PATCH SNAPSHOTS", targets: snapshots) }
                    if !effectTargets.isEmpty { section("SOUND EFFECTS", targets: effectTargets) }
                }.padding(20)
            }
        }.background(StageTheme.panel).frame(minWidth: 340, idealWidth: 760, minHeight: 500, idealHeight: 650)
            #if os(macOS)
            .frame(width: 760, height: 650)
            #endif
            .onDisappear { store.learningTarget = nil }
    }
    private func section(_ title: String, targets: [MIDIControlTarget]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(StageTheme.font(11, weight: .semibold)).foregroundStyle(StageTheme.selected)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 8)], spacing: 8) {
                ForEach(targets) { target in targetCard(target) }
            }
        }
    }
    private func label(_ target: MIDIControlTarget) -> String {
        switch target {
        case .soundLevel(let index):
            return store.patch.layers.indices.contains(index) && store.patch.layers[index].loaded ? store.patch.layers[index].name : target.title
        case .snapshot(let index):
            return store.patch.snapshots.indices.contains(index) ? store.patch.snapshots[index].name : target.title
        default: return target.title
        }
    }
    private func targetCard(_ target: MIDIControlTarget) -> some View {
        let listening = store.learningTarget == target
        let cc = store.assignedCC(target)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label(target)).font(StageTheme.font(13, weight: .semibold)).lineLimit(2)
                    if label(target) != target.title { Text(target.title).font(StageTheme.font(11)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 4)
                Text(listening ? "Listening" : cc.map { "CC \($0)" } ?? "Unassigned").font(StageTheme.font(11, weight: .semibold)).foregroundStyle(listening ? StageTheme.selected : .secondary)
            }.frame(minHeight: 32, alignment: .topLeading)

        }.padding(12).background(StageTheme.base, in: RoundedRectangle(cornerRadius: 6))
            .midiLearnControl(target)
            .environment(\.stageMIDILearning, true)
            .contextMenu {
                if cc != nil { Button("Clear MIDI Assignment") { store.clearMIDILearn(target) } }
            }
    }
}
