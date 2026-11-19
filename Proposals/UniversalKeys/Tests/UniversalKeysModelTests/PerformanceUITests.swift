import XCTest
@testable import UniversalKeysModel

final class PerformanceUITests: XCTestCase {
    func pipelineWithFx() -> Pipeline {
        let comp = Processor(identifier: "comp.opto.v1",
            parameters: ["thresholdDb": -18, "ratio": 4, "attackMs": 10, "releaseMs": 200, "makeupDb": 0, "mix": 1])
        let eq = Processor(identifier: "eq.parametric.v1",
            parameters: ["band1gainDb": 0, "band1freqHz": 800])
        let chorus = Processor(identifier: "fx.chorus.v1", parameters: ["rateHz": 0.8, "depth": 0.4])
        return Pipeline(compressor: comp, eq: eq, effects: [chorus, nil, nil])
    }

    // MARK: - Strip window

    func testSelectionRepairsWindow() throws {
        var window = StripWindow()
        XCTAssertEqual(window.visibleIndices, [0, 1, 2, 3, 4])
        try window.select(14)
        XCTAssertEqual(window.selected, 14)
        XCTAssertEqual(window.visibleIndices, [10, 11, 12, 13, 14])
        XCTAssertNoThrow(try window.validate())
        try window.select(0)
        XCTAssertEqual(window.visibleIndices, [0, 1, 2, 3, 4])
        XCTAssertThrowsError(try window.select(15))
        XCTAssertThrowsError(try window.select(-1))
    }

    func testPagingMovesAWindowAtATime() throws {
        var window = StripWindow()
        try window.pageForward()
        XCTAssertEqual(window.selected, 5)
        XCTAssertEqual(window.visibleIndices, [5, 6, 7, 8, 9])
        try window.pageForward()
        try window.pageForward()
        XCTAssertEqual(window.selected, 14, "paging clamps at the last position")
        try window.pageBackward()
        XCTAssertEqual(window.selected, 9)
        var start = StripWindow(selected: 14, windowStart: 0)
        XCTAssertThrowsError(try start.validate(), "window must contain the selection")
    }

    // MARK: - Edit/undo/discard

    func testConfirmDiscardUndo() throws {
        var stack = UndoStack<String>()
        var draft = EditDraft(original: "A", draft: "B")
        XCTAssertTrue(draft.isDirty)

        stack.confirm(draft: &draft)
        XCTAssertEqual(draft.original, "B", "confirm publishes the draft")
        XCTAssertEqual(stack.depth, 1)

        var quiet = EditDraft(original: "B", draft: "B")
        stack.confirm(draft: &quiet)
        XCTAssertEqual(stack.depth, 1, "clean confirm records nothing")

        var discarded = EditDraft(original: "B", draft: "C")
        stack.discard(draft: &discarded)
        XCTAssertEqual(discarded.draft, "B")
        XCTAssertEqual(stack.depth, 1, "discard leaves the undo stack alone")

        var committed = "B"
        XCTAssertTrue(stack.undo(into: &committed))
        XCTAssertEqual(committed, "A")
        XCTAssertFalse(stack.canUndo)
        XCTAssertFalse(stack.undo(into: &committed), "empty undo reports failure, keeps state")
        XCTAssertEqual(committed, "A")
    }

    func testUndoDepthIsBounded() throws {
        var stack = UndoStack<Int>()
        for i in 1...20 {
            var draft = EditDraft(original: i - 1, draft: i)
            stack.confirm(draft: &draft)
        }
        XCTAssertEqual(stack.depth, UndoStack<Int>.maxDepth)
        var committed = 20
        var count = 0
        while stack.undo(into: &committed) { count += 1 }
        XCTAssertEqual(count, UndoStack<Int>.maxDepth)
    }

    // MARK: - Macro migration

    func testMacroResolvesAgainstPipeline() throws {
        let assignment = LegacyMacroAssignment(stage: "fx1", parameter: "depth",
                                               min: 0, max: 1, inverted: false)
        let resolved = try MacroMigration.resolve(assignment, name: "Swell", against: pipelineWithFx())
        XCTAssertEqual(resolved.targets.count, 1)
        XCTAssertEqual(resolved.targets[0].processor, "fx.chorus.v1")
        XCTAssertTrue(resolved.omitted.isEmpty)

        let swapped = LegacyMacroAssignment(stage: "eq", parameter: "band1freqHz",
                                             min: 4000, max: 200, inverted: true)
        let fixed = try MacroMigration.resolve(swapped, name: "Tone", against: pipelineWithFx())
        XCTAssertEqual(fixed.targets[0].min, 200)
        XCTAssertEqual(fixed.targets[0].max, 4000)
        XCTAssertTrue(fixed.targets[0].inverted)
        XCTAssertEqual(fixed.omitted.count, 1)
    }

    func testMacroDropsMissingStagesExplicitly() throws {
        // fx2 is empty in this pipeline: omission, not silence.
        let missing = LegacyMacroAssignment(stage: "fx2", parameter: "depth", min: 0, max: 1, inverted: false)
        let dropped = try MacroMigration.resolve(missing, name: "Ghost", against: pipelineWithFx())
        XCTAssertTrue(dropped.targets.isEmpty)
        XCTAssertEqual(dropped.omitted.first?.disposition, "missing")

        // Unknown parameter on a present processor: omission as well.
        let wrongParam = LegacyMacroAssignment(stage: "eq", parameter: "nope", min: 0, max: 1, inverted: false)
        let droppedParam = try MacroMigration.resolve(wrongParam, name: "Ghost", against: pipelineWithFx())
        XCTAssertTrue(droppedParam.targets.isEmpty)

        // Unknown stage and empty macro are refused outright.
        let badStage = LegacyMacroAssignment(stage: "bus", parameter: "depth", min: 0, max: 1, inverted: false)
        XCTAssertThrowsError(try MacroMigration.resolve(badStage, name: "Ghost", against: pipelineWithFx()))
        XCTAssertThrowsError(try MacroMigration.migrate(name: "Empty", assignments: [missing], against: pipelineWithFx()),
                              "a macro with no resolvable targets is refused, not created empty")
    }

    // MARK: - Cue migration

    func testCuesReassignDuplicatesAudibly() throws {
        let (cues, findings) = try CueMigration.migrate(
            [(program: 0, patchIndex: 0), (program: 0, patchIndex: 1), (program: 5, patchIndex: 2)],
            patchCount: 3)
        XCTAssertEqual(cues.map(\.program), [0, 1, 5], "second claimant takes the lowest unclaimed program")
        XCTAssertEqual(cues.map(\.patchIndex), [0, 1, 2])
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(findings[0].disposition, "approximated")

        XCTAssertThrowsError(try CueMigration.migrate([(program: 128, patchIndex: 0)], patchCount: 1))
        XCTAssertThrowsError(try CueMigration.migrate([(program: 0, patchIndex: 3)], patchCount: 3))
        XCTAssertEqual(CueMigration.defaultProgram(preferring: 2, taken: [0, 1, 2]), 3)
        XCTAssertEqual(CueMigration.defaultProgram(preferring: 2, taken: [0, 1]), 2)
    }

    // MARK: - Accessibility identifiers

    func testAccessibilityIDsAreStable() throws {
        XCTAssertEqual(PerformanceAccessibilityIDs.strip(0), "strip-1")
        XCTAssertEqual(PerformanceAccessibilityIDs.strip(14), "strip-15")
        XCTAssertEqual(PerformanceAccessibilityIDs.snapshot(0), "snapshot-1")
        // The full contract table is pinned: renaming an identifier breaks this.
        XCTAssertEqual(PerformanceAccessibilityIDs.all.count, 12 + 15 + 16)
        XCTAssertEqual(Set(PerformanceAccessibilityIDs.all).count, PerformanceAccessibilityIDs.all.count,
                       "identifiers must be unique")
        XCTAssertTrue(PerformanceAccessibilityIDs.all.contains("sustain-pedal"))
        XCTAssertTrue(PerformanceAccessibilityIDs.all.contains("snapshot-undo"))
    }
}
