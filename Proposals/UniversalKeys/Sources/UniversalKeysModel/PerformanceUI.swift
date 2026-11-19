import Foundation

// Universal Worship Keys performance UI state contract — F09 review prototype.
// Foundation-only contract for the performance surface: mode selection,
// the five-visible-strip window over fifteen reachable positions, bounded
// edit/undo/discard semantics, legacy macro and program-change cue migration,
// and stable accessibility identifiers. This carries no SwiftUI views — the
// views stay in the platform UI layer — so the package keeps compiling
// anywhere Foundation does. It performs no audio rendering and claims no
// latency or VoiceOver behavior; those need device qualification. See
// Docs/UNIVERSAL-KEYS-FOUNDATION.md.

// MARK: - Modes and strip window

enum PerformanceMode: String, Codable, Equatable {
    case perform
    case edit
    case library
}

/// Five visible strips over fifteen reachable positions. The window always
/// contains the selection; selecting outside the window re-pages it.
struct StripWindow: Codable, Equatable {
    static let positionCount = 15
    static let visibleCount = 5

    var selected: Int
    var windowStart: Int

    enum CodingKeys: String, CodingKey { case selected, windowStart }

    init(selected: Int = 0, windowStart: Int = 0) {
        self.selected = selected; self.windowStart = windowStart
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try strictKeys(c.allKeys.map(\.stringValue),
                       allowed: ["selected", "windowStart"], context: "stripWindow")
        selected = try c.decode(Int.self, forKey: .selected)
        windowStart = try c.decode(Int.self, forKey: .windowStart)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(selected, forKey: .selected)
        try c.encode(windowStart, forKey: .windowStart)
    }

    var visibleIndices: [Int] {
        (windowStart..<(windowStart + Self.visibleCount)).map { $0 }
    }

    func validate() throws {
        guard (0..<Self.positionCount).contains(selected),
              (0...(Self.positionCount - Self.visibleCount)).contains(windowStart),
              visibleIndices.contains(selected) else { throw ModelError.invalid }
    }

    mutating func select(_ index: Int) throws {
        guard (0..<Self.positionCount).contains(index) else { throw ModelError.invalid }
        selected = index
        if !visibleIndices.contains(index) {
            // Page the smallest distance that shows the selection.
            windowStart = min(max(index - Self.visibleCount + 1, 0),
                              Self.positionCount - Self.visibleCount)
            if index < windowStart { windowStart = index }
        }
        try validate()
    }

    mutating func pageForward() throws {
        // A full page advances the window first; select() keeps it when the
        // landing selection already shows (for example clamping at the end).
        windowStart = min(windowStart + Self.visibleCount, Self.positionCount - Self.visibleCount)
        try select(min(selected + Self.visibleCount, Self.positionCount - 1))
    }

    mutating func pageBackward() throws {
        windowStart = max(windowStart - Self.visibleCount, 0)
        try select(max(selected - Self.visibleCount, 0))
    }
}

// MARK: - Bounded edit/undo/discard

/// One edit draft over committed state. Confirm publishes the draft and
/// records the previous state on the undo stack; discard restores the
/// original without touching committed state or the undo stack.
struct EditDraft<State: Equatable>: Equatable {
    var original: State
    var draft: State

    var isDirty: Bool { draft != original }
}

struct UndoStack<State: Equatable>: Equatable {
    static var maxDepth: Int { 16 }

    private var entries: [State] = []

    var depth: Int { entries.count }
    var canUndo: Bool { !entries.isEmpty }

    mutating func confirm(draft: inout EditDraft<State>) {
        if draft.isDirty {
            entries.append(draft.original)
            if entries.count > Self.maxDepth { entries.removeFirst() }
            draft.original = draft.draft
        }
    }

    mutating func discard(draft: inout EditDraft<State>) {
        draft.draft = draft.original
    }

    mutating func undo(into committed: inout State) -> Bool {
        guard let previous = entries.popLast() else { return false }
        committed = previous
        return true
    }
}

// MARK: - Macro migration

/// A legacy macro assignment naming a pipeline stage by slot.
struct LegacyMacroAssignment: Equatable {
    /// "compressor", "eq", "fx1"..."fx3", or "midi".
    var stage: String
    var parameter: String
    var min: Double
    var max: Double
    var inverted: Bool

    func validate() throws {
        guard !parameter.isEmpty, parameter.count <= 128,
              min.isFinite, max.isFinite else { throw ModelError.invalid }
    }
}

enum MacroMigration {
    /// Resolves one legacy assignment against the pipeline. Unknown stages
    /// or parameters become explicit omission findings and are dropped; a
    /// macro left with no resolvable targets is refused, never voiced empty.
    /// Swapped min/max normalizes with a finding; min/max stay as authored
    /// (processor family range tables belong to the engine, not this contract).
    static func resolve(_ assignment: LegacyMacroAssignment, name: String,
                        against pipeline: Pipeline) throws -> (targets: [MacroTarget], omitted: [Finding]) {
        try assignment.validate()
        let processors: [String: Processor?] = [
            "compressor": pipeline.compressor, "eq": pipeline.eq,
            "fx1": pipeline.effects.count > 0 ? pipeline.effects[0] : nil,
            "fx2": pipeline.effects.count > 1 ? pipeline.effects[1] : nil,
            "fx3": pipeline.effects.count > 2 ? pipeline.effects[2] : nil,
            "midi": pipeline.midiEffect,
        ]
        guard processors.keys.contains(assignment.stage) else {
            throw ModelError.invalid
        }
        guard let processor = processors[assignment.stage] ?? nil else {
            return ([], [Finding(feature: name, disposition: "missing",
                explanation: "Macro target stage \(assignment.stage) has no processor in this pipeline; assignment kept as an explicit omission.",
                evidence: nil)])
        }
        guard processor.parameters.keys.contains(assignment.parameter) else {
            return ([], [Finding(feature: name, disposition: "missing",
                explanation: "Parameter \(assignment.parameter) is not on \(processor.identifier); assignment kept as an explicit omission.",
                evidence: nil)])
        }
        var omitted: [Finding] = []
        var lo = assignment.min, hi = assignment.max
        if lo > hi {
            swap(&lo, &hi)
            omitted.append(Finding(feature: name, disposition: "approximated",
                explanation: "Macro range endpoints were swapped; normalized to min \(lo) max \(hi) without changing intent.",
                evidence: nil))
        }
        let target = MacroTarget(processor: processor.identifier,
                                 parameter: assignment.parameter,
                                 min: lo, max: hi, inverted: assignment.inverted)
        try target.validate()
        return ([target], omitted)
    }

    /// Migrates a macro: every assignment resolves or is reported; a macro
    /// with no resolvable targets is refused rather than created empty.
    static func migrate(name: String, assignments: [LegacyMacroAssignment],
                        against pipeline: Pipeline) throws -> (macro: Macro, omitted: [Finding]) {
        guard !assignments.isEmpty, assignments.count <= 32 else { throw ModelError.invalid }
        var targets: [MacroTarget] = []
        var omitted: [Finding] = []
        for assignment in assignments {
            let resolved = try resolve(assignment, name: name, against: pipeline)
            targets += resolved.targets
            omitted += resolved.omitted
        }
        guard !targets.isEmpty else { throw ModelError.invalid }
        let macro = Macro(name: name, targets: targets)
        try macro.validate()
        return (macro, omitted)
    }
}

// MARK: - Program-change cue migration

struct PerformanceCue: Codable, Equatable {
    /// MIDI program number, 0...127 wire value.
    var program: Int
    var patchIndex: Int

    enum CodingKeys: String, CodingKey { case program, patchIndex }
}

enum CueMigration {
    static let programRange = 0...127
    static let maxPatches = 128

    /// Migrates legacy program-change cues. Out-of-range programs and patch
    /// indices outside the setlist are refused; a program claimed twice keeps
    /// the first claimant and reassigns later ones to the lowest unclaimed
    /// value with an explicit finding — never silently dropped or double-bound.
    static func migrate(_ cues: [(program: Int, patchIndex: Int)],
                        patchCount: Int) throws ->
        (cues: [PerformanceCue], findings: [Finding]) {
        guard patchCount >= 1, patchCount <= maxPatches,
              cues.count <= maxPatches else { throw ModelError.invalid }
        var taken = Set<Int>()
        var result: [PerformanceCue] = []
        var findings: [Finding] = []
        for (index, cue) in cues.enumerated() {
            guard programRange.contains(cue.program),
                  (0..<patchCount).contains(cue.patchIndex) else {
                throw ModelError.invalid
            }
            if taken.contains(cue.program) {
                guard let free = programRange.first(where: { !taken.contains($0) }) else {
                    throw ModelError.quotaExceeded("no unclaimed program number for cue \(index)")
                }
                taken.insert(free)
                result.append(PerformanceCue(program: free, patchIndex: cue.patchIndex))
                findings.append(Finding(feature: "cue \(index)",
                    disposition: "approximated",
                    explanation: "Program \(cue.program) was already claimed; cue reassigned to program \(free) (label \(free + 1)).",
                    evidence: nil))
            } else {
                taken.insert(cue.program)
                result.append(PerformanceCue(program: cue.program, patchIndex: cue.patchIndex))
            }
        }
        return (result, findings)
    }

    /// The lowest unclaimed program for a newly enabled patch, preferring its
    /// own position — the same rule the app editor uses.
    static func defaultProgram(preferring position: Int, taken: Set<Int>) -> Int {
        if programRange.contains(position), !taken.contains(position) { return position }
        return programRange.first { !taken.contains($0) } ?? position
    }
}

// MARK: - Stable accessibility identifiers

/// Stable accessibility identifiers for the performance surface. Identifiers
/// (not labels) are the contract: views may reword labels, but these strings
/// never change, so UI tests and assistive-technology workflows keep working.
enum PerformanceAccessibilityIDs {
    static let modePerform = "mode-perform"
    static let modeEdit = "mode-edit"
    static let modeLibrary = "mode-library"
    static let stripPrefix = "strip-"
    static let pagePrevious = "strips-page-previous"
    static let pageNext = "strips-page-next"
    static let snapshotPrefix = "snapshot-"
    static let snapshotCapture = "snapshot-capture"
    static let snapshotUndo = "snapshot-undo"
    static let sustainPedal = "sustain-pedal"
    static let tonicPower = "tonic-power"
    static let tonicPatchLock = "tonic-patch-lock"
    static let patchLock = "patch-lock"
    static let metronome = "metronome"

    static func strip(_ index: Int) -> String { "\(stripPrefix)\(index + 1)" }
    static func snapshot(_ index: Int) -> String { "\(snapshotPrefix)\(index + 1)" }

    /// Every stable identifier in the contract, pinned by test.
    static var all: [String] {
        [modePerform, modeEdit, modeLibrary, pagePrevious, pageNext,
         snapshotCapture, snapshotUndo, sustainPedal, tonicPower,
         tonicPatchLock, patchLock, metronome]
        + (0..<StripWindow.positionCount).map(strip)
        + (0..<16).map(snapshot)
    }
}
