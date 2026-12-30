import Foundation
import Combine

public enum NoteStoreError: Error, LocalizedError {
    case corruptState(String)

    public var errorDescription: String? {
        switch self {
        case .corruptState(let message):
            return "状态文件无法读取：\(message)"
        }
    }
}

public final class NoteStore: ObservableObject {
    @Published public private(set) var state: StickyState
    @Published public private(set) var results: [UUID: LineResult] = [:]
    @Published public private(set) var engineError: String?
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var lastDeletedName: String?

    public let engine: FormulaEngine
    public let storageURL: URL

    public static let paletteCount = 6
    public static let undoWindow: TimeInterval = 30

    private var saveWorkItem: DispatchWorkItem?
    private var undoExpiryTimer: Timer?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(storageURL: URL? = nil, engine: FormulaEngine? = nil) throws {
        self.storageURL = storageURL ?? Self.defaultStorageURL()
        self.engine = try engine ?? FormulaEngine()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        if FileManager.default.fileExists(atPath: self.storageURL.path) {
            let data = try Data(contentsOf: self.storageURL)
            if data.isEmpty {
                self.state = StickyState()
            } else {
                do {
                    self.state = try decoder.decode(StickyState.self, from: data)
                } catch {
                    throw NoteStoreError.corruptState(error.localizedDescription)
                }
            }
        } else {
            self.state = StickyState()
        }
        let migrated = migrateFreeformIfNeeded()
        recalculate()
        if migrated {
            scheduleSave()
        }
    }

    public static func defaultStorageURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["SMARTSTICKY_STATE_PATH"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: false)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("SmartSticky", isDirectory: true)
            .appendingPathComponent("state.json", isDirectory: false)
    }

    // MARK: - Lookup

    public func note(_ noteID: UUID) -> StickyNote? {
        state.notes.first { $0.id == noteID }
    }

    public func line(noteID: UUID, lineID: UUID) -> CalcLine? {
        note(noteID)?.lines.first { $0.id == lineID }
    }

    public func expression(noteID: UUID, lineID: UUID) -> String {
        line(noteID: noteID, lineID: lineID)?.expression ?? ""
    }

    public func result(lineID: UUID) -> LineResult? {
        results[lineID]
    }

    public var canUndoDelete: Bool {
        guard let entry = state.deletedUndo else { return false }
        return Date().timeIntervalSince(entry.deletedAt) <= Self.undoWindow
    }

    // MARK: - Creating and editing

    @discardableResult
    public func createNote(
        kind: NoteKind = .desktop,
        frame: WindowFrame = WindowFrame()
    ) -> UUID {
        let ordinal = state.nextOrdinal
        state.nextOrdinal += 1
        let note = StickyNote(
            ordinal: ordinal,
            kind: kind,
            frame: frame,
            colorIndex: (ordinal - 1) % Self.paletteCount,
            lines: [CalcLine()]
        )
        state.notes.append(note)
        commit()
        return note.id
    }

    @discardableResult
    public func createExcelNote(
        table: TableData,
        frame: WindowFrame = WindowFrame(),
        mode: ExcelSourceMode = .paste,
        fileName: String? = nil,
        sheetName: String? = nil,
        range: String? = nil
    ) -> UUID {
        let ordinal = state.nextOrdinal
        state.nextOrdinal += 1
        let binding = ExcelBinding(
            mode: mode,
            fileName: fileName,
            sheetName: sheetName,
            range: range,
            capturedAt: table.capturedAt,
            table: table
        )
        let note = StickyNote(
            ordinal: ordinal,
            kind: .excel,
            frame: frame,
            colorIndex: (ordinal - 1) % Self.paletteCount,
            lines: [CalcLine()],
            excel: binding
        )
        state.notes.append(note)
        commit()
        return note.id
    }

    @discardableResult
    public func addLine(noteID: UUID) -> UUID? {
        guard let noteIndex = index(of: noteID) else { return nil }
        let line = CalcLine()
        state.notes[noteIndex].lines.append(line)
        commit()
        return line.id
    }

    public func updateExpression(noteID: UUID, lineID: UUID, expression: String) {
        guard let noteIndex = index(of: noteID),
              let lineIndex = state.notes[noteIndex].lines.firstIndex(where: { $0.id == lineID }) else {
            return
        }
        let normalized = Self.normalizedExpression(expression)
        guard state.notes[noteIndex].lines[lineIndex].expression != normalized else { return }
        state.notes[noteIndex].lines[lineIndex].expression = normalized
        commit()
    }

    // MARK: - Free-form note body and inline numbers

    /// Replaces a note's visible document. Text edits are reconciled against
    /// the previous document so an anchor keeps its id while its digits are
    /// edited or while new numbers are typed before it.
    @discardableResult
    public func updateBodyRuns(noteID: UUID, runs: [BodyRun]) -> Bool {
        guard let noteIndex = index(of: noteID) else { return false }
        let normalized = Self.normalizedRuns(runs)
        var note = state.notes[noteIndex]
        guard normalized != note.bodyRuns else { return false }
        let previousText = note.bodyViewText
        let previousAnchors = note.numberAnchors
        let previousCalculations = note.calculationAnchors
        note.bodyRuns = normalized
        let newText = note.bodyViewText
        let tokens = InlineNumberScanner.scan(runs: normalized)
        note.numberAnchors = Self.reconcileAnchors(
            previousViewText: previousText,
            newViewText: newText,
            previousAnchors: previousAnchors,
            tokens: tokens
        )
        note.calculationAnchors = Self.reconcileCalculationAnchors(
            previousViewText: previousText,
            newViewText: newText,
            previousAnchors: previousCalculations,
            candidates: InlineCalculationDetector.candidates(inRuns: normalized)
        )
        state.notes[noteIndex] = note
        commit(recalculate: false)
        return true
    }

    @discardableResult
    public func setBodyText(noteID: UUID, text: String) -> Bool {
        updateBodyRuns(noteID: noteID, runs: [.literal(text)])
    }

    /// Inserts a live reference into a target note at an NSTextView UTF-16
    /// insertion point. Returns the reference's occurrence id.
    @discardableResult
    public func insertInlineReference(
        targetNoteID: UUID,
        atViewIndex viewIndex: Int,
        sourceNoteID: UUID,
        sourceAnchorID: UUID
    ) -> UUID? {
        guard let target = note(targetNoteID),
              let sourceNote = note(sourceNoteID),
              sourceNote.numberAnchors.contains(where: { $0.id == sourceAnchorID }) else {
            return nil
        }
        guard viewIndex >= 0, viewIndex <= target.bodyViewLength else { return nil }
        if targetNoteID == sourceNoteID,
           let anchor = target.numberAnchors.first(where: { $0.id == sourceAnchorID }),
           viewIndex > anchor.utf16Location,
           viewIndex < anchor.utf16Location + anchor.utf16Length {
            return nil
        }
        let reference = InlineReference(
            sourceNoteID: sourceNoteID,
            sourceAnchorID: sourceAnchorID
        )
        return insertReferenceRun(targetNoteID: targetNoteID, atViewIndex: viewIndex, reference: reference)
    }

    /// Inserts a live reference to a line-end calculation result. The result
    /// must be a valid calculation anchor; dragging a result into its own
    /// calculation line is rejected (a direct self-dependency).
    @discardableResult
    public func insertInlineCalculationReference(
        targetNoteID: UUID,
        atViewIndex viewIndex: Int,
        sourceNoteID: UUID,
        sourceCalculationID: UUID
    ) -> UUID? {
        guard let target = note(targetNoteID),
              let source = note(sourceNoteID),
              let calculation = source.calculationAnchors.first(where: { $0.id == sourceCalculationID }) else {
            return nil
        }
        guard viewIndex >= 0, viewIndex <= target.bodyViewLength else { return nil }
        if targetNoteID == sourceNoteID {
            let nsText = source.bodyViewText as NSString
            guard calculation.equalsUTF16Location >= 0,
                  calculation.equalsUTF16Location < nsText.length else { return nil }
            let rawLineRange = nsText.lineRange(
                for: NSRange(location: calculation.equalsUTF16Location, length: 1)
            )
            var lineEnd = NSMaxRange(rawLineRange)
            if lineEnd > rawLineRange.location, nsText.character(at: lineEnd - 1) == 0x0A {
                lineEnd -= 1
            }
            if lineEnd > rawLineRange.location, nsText.character(at: lineEnd - 1) == 0x0D {
                lineEnd -= 1
            }
            if viewIndex >= rawLineRange.location, viewIndex <= lineEnd {
                return nil
            }
        }
        let reference = InlineReference(
            sourceNoteID: sourceNoteID,
            sourceAnchorID: sourceCalculationID,
            sourceCalculationID: sourceCalculationID
        )
        return insertReferenceRun(targetNoteID: targetNoteID, atViewIndex: viewIndex, reference: reference)
    }

    @discardableResult
    private func insertReferenceRun(
        targetNoteID: UUID,
        atViewIndex viewIndex: Int,
        reference: InlineReference
    ) -> UUID? {
        guard let targetIndex = index(of: targetNoteID) else { return nil }
        var target = state.notes[targetIndex]
        guard viewIndex >= 0, viewIndex <= target.bodyViewLength else { return nil }
        guard let newRuns = Self.insertingReference(
            into: target.bodyRuns,
            atViewIndex: viewIndex,
            reference: reference
        ) else {
            return nil
        }
        let previousText = target.bodyViewText
        let previousAnchors = target.numberAnchors
        let previousCalculations = target.calculationAnchors
        target.bodyRuns = newRuns
        let newText = target.bodyViewText
        target.numberAnchors = Self.reconcileAnchors(
            previousViewText: previousText,
            newViewText: newText,
            previousAnchors: previousAnchors,
            tokens: InlineNumberScanner.scan(runs: newRuns)
        )
        target.calculationAnchors = Self.reconcileCalculationAnchors(
            previousViewText: previousText,
            newViewText: newText,
            previousAnchors: previousCalculations,
            candidates: InlineCalculationDetector.candidates(inRuns: newRuns)
        )
        state.notes[targetIndex] = target
        commit(recalculate: false)
        return reference.id
    }

    /// Resolves a reference to its current source text. A deleted source note
    /// or deleted/rewritten numeric token yields a visible broken state.
    public func inlineValue(for reference: InlineReference) -> InlineValue {
        if let calculationID = reference.sourceCalculationID {
            return inlineCalculationValue(
                sourceNoteID: reference.sourceNoteID,
                sourceCalculationID: calculationID,
                visiting: CalculationVisitState()
            )
        }
        return inlineValue(sourceNoteID: reference.sourceNoteID, sourceAnchorID: reference.sourceAnchorID)
    }

    public func inlineValue(sourceNoteID: UUID, sourceAnchorID: UUID) -> InlineValue {
        guard let source = note(sourceNoteID) else {
            return InlineValue(display: "已失效", isBroken: true)
        }
        guard let anchor = source.numberAnchors.first(where: { $0.id == sourceAnchorID }) else {
            return InlineValue(display: "已失效", isBroken: true, sourceNoteName: source.displayName)
        }
        return InlineValue(
            display: anchor.rawText,
            isBroken: false,
            sourceNoteName: source.displayName
        )
    }

    public func anchor(noteID: UUID, anchorID: UUID) -> NumberAnchor? {
        note(noteID)?.numberAnchors.first { $0.id == anchorID }
    }

    /// Evaluates arithmetic typed directly into free-form prose. Results are
    /// derived for the editor overlay and are never persisted.
    public func inlineCalculations(noteID: UUID) -> [InlineCalculation] {
        guard let note = note(noteID) else { return [] }
        let shapes = InlineCalculationDetector.candidates(inRuns: note.bodyRuns)
        return shapes.map { shape in
            let anchor = note.calculationAnchors.first {
                $0.equalsUTF16Location == shape.equalsUTF16Location
            }
            let visiting = CalculationVisitState()
            if let anchor {
                visiting.keys.insert(
                    CalculationVisitKey(noteID: note.id, calculationID: anchor.id)
                )
            }
            let candidates = InlineCalculationDetector.candidates(
                inRuns: note.bodyRuns,
                referenceValue: { reference in
                    let value = self.inlineValue(for: reference, visiting: visiting)
                    return value.isBroken ? nil : value.display
                },
                onlyEqualsUTF16Location: shape.equalsUTF16Location
            )
            let resolved = candidates.first {
                $0.equalsUTF16Location == shape.equalsUTF16Location
            } ?? shape
            return InlineCalculation(
                id: anchor?.id ?? UUID(),
                equalsUTF16Location: shape.equalsUTF16Location,
                expression: resolved.expression,
                result: evaluateInlineExpression(resolved.normalizedExpression)
            )
        }
    }

    private struct CalculationVisitKey: Hashable {
        let noteID: UUID
        let calculationID: UUID
    }

    private final class CalculationVisitState {
        var keys: Set<CalculationVisitKey> = []
    }

    private func inlineValue(
        for reference: InlineReference,
        visiting: CalculationVisitState
    ) -> InlineValue {
        if let calculationID = reference.sourceCalculationID {
            return inlineCalculationValue(
                sourceNoteID: reference.sourceNoteID,
                sourceCalculationID: calculationID,
                visiting: visiting
            )
        }
        return inlineValue(sourceNoteID: reference.sourceNoteID, sourceAnchorID: reference.sourceAnchorID)
    }

    private func inlineCalculationValue(
        sourceNoteID: UUID,
        sourceCalculationID: UUID,
        visiting: CalculationVisitState
    ) -> InlineValue {
        guard let source = note(sourceNoteID) else {
            return InlineValue(display: "已失效", isBroken: true)
        }
        let key = CalculationVisitKey(noteID: sourceNoteID, calculationID: sourceCalculationID)
        if visiting.keys.contains(key) {
            return InlineValue(display: "循环引用", isBroken: true, sourceNoteName: source.displayName)
        }
        guard let anchor = source.calculationAnchors.first(where: { $0.id == sourceCalculationID }) else {
            return InlineValue(display: "已失效", isBroken: true, sourceNoteName: source.displayName)
        }
        visiting.keys.insert(key)
        defer { visiting.keys.remove(key) }
        var brokenSource: InlineValue?
        let candidates = InlineCalculationDetector.candidates(
            inRuns: source.bodyRuns,
            referenceValue: { reference in
                let value = self.inlineValue(for: reference, visiting: visiting)
                if value.isBroken {
                    if brokenSource == nil || value.display == "循环引用" {
                        brokenSource = value
                    }
                    return nil
                }
                return value.display
            },
            onlyEqualsUTF16Location: anchor.equalsUTF16Location
        )
        guard let candidate = candidates.first(where: {
            $0.equalsUTF16Location == anchor.equalsUTF16Location
        }) else {
            return InlineValue(display: "已失效", isBroken: true, sourceNoteName: source.displayName)
        }
        if let brokenSource {
            return InlineValue(
                display: brokenSource.display == "循环引用" ? "循环引用" : "算式有误",
                isBroken: true,
                sourceNoteName: source.displayName
            )
        }
        let result = evaluateInlineExpression(candidate.normalizedExpression)
        if result.error != nil || !result.isUsableValue {
            return InlineValue(display: "算式有误", isBroken: true, sourceNoteName: source.displayName)
        }
        return InlineValue(
            display: result.display,
            isBroken: false,
            sourceNoteName: source.displayName
        )
    }

    public func evaluateInlineExpression(_ expression: String) -> LineResult {
        let lineID = "__inline_calculation__"
        let noteID = "__inline_note__"
        let input = EngineInput(
            notes: [
                EngineNote(
                    id: noteID,
                    columns: [],
                    lines: [
                        EngineLine(
                            id: lineID,
                            expression: expression,
                            refs: []
                        )
                    ]
                )
            ]
        )
        do {
            let raw = try engine.evaluate(input)
            guard let value = raw[lineID] else {
                return LineResult(display: "", error: "没有算出结果", kind: "error")
            }
            return LineResult(display: value.display, error: value.error, kind: value.kind)
        } catch {
            return LineResult(
                display: "",
                error: "计算引擎错误：\(error.localizedDescription)",
                kind: "error"
            )
        }
    }

    /// Smart punctuation and full-width math symbols are common when typing in
    /// a Chinese input method; normalize them so mathjs sees valid ASCII.
    public static func normalizedExpression(_ expression: String) -> String {
        let map: [Character: Character] = [
            "“": "\"", "”": "\"", "‘": "'", "’": "'",
            "（": "(", "）": ")", "，": ",", "；": ";", "：": ":",
            "％": "%", "＋": "+", "－": "-", "—": "-", "–": "-",
            "×": "*", "÷": "/", "＝": "=", "\u{00A0}": " "
        ]
        return String(expression.map { map[$0] ?? $0 })
    }

    public func deleteLine(noteID: UUID, lineID: UUID) {
        guard let noteIndex = index(of: noteID),
              let lineIndex = state.notes[noteIndex].lines.firstIndex(where: { $0.id == lineID }) else {
            return
        }
        state.notes[noteIndex].lines.remove(at: lineIndex)
        commit()
    }

    // MARK: - Excel sources

    /// Replaces the whole Excel source (clipboard snapshot, xlsx binding, or
    /// live capture) while keeping the note's formulas and outgoing references.
    @discardableResult
    public func updateExcelSnapshot(
        noteID: UUID,
        table: TableData,
        mode: ExcelSourceMode,
        fileName: String? = nil,
        filePath: String? = nil,
        sheetName: String? = nil,
        range: String? = nil
    ) -> Bool {
        guard let noteIndex = index(of: noteID) else { return false }
        let binding = ExcelBinding(
            mode: mode,
            fileName: fileName,
            filePath: filePath,
            sheetName: sheetName,
            range: range,
            capturedAt: table.capturedAt,
            table: table,
            lastError: nil
        )
        state.notes[noteIndex].kind = .excel
        state.notes[noteIndex].excel = binding
        commit()
        return true
    }

    /// Replaces only the table snapshot of an existing Excel binding. Used by
    /// manual refresh and by the live polling loop after it detects a change.
    @discardableResult
    public func updateExcelData(noteID: UUID, table: TableData) -> Bool {
        guard let noteIndex = index(of: noteID),
              var binding = state.notes[noteIndex].excel else {
            return false
        }
        binding.table = table
        binding.capturedAt = table.capturedAt
        binding.lastError = nil
        state.notes[noteIndex].excel = binding
        commit()
        return true
    }

    /// Records a source error without touching the last successful snapshot.
    @discardableResult
    public func setExcelError(noteID: UUID, message: String?) -> Bool {
        guard let noteIndex = index(of: noteID),
              var binding = state.notes[noteIndex].excel,
              binding.lastError != message else {
            return false
        }
        binding.lastError = message
        state.notes[noteIndex].excel = binding
        scheduleSave()
        return true
    }

    public func updateFrame(noteID: UUID, frame: WindowFrame) {
        guard let noteIndex = index(of: noteID) else { return }
        guard state.notes[noteIndex].frame != frame else { return }
        state.notes[noteIndex].frame = frame
        scheduleSave()
    }

    /// Pins only this note above other windows. Unpinned is the default so
    /// ordinary desktop notes behave like normal windows.
    public func setPinned(noteID: UUID, isPinned: Bool) {
        guard let noteIndex = index(of: noteID) else { return }
        guard state.notes[noteIndex].isPinned != isPinned else { return }
        state.notes[noteIndex].isPinned = isPinned
        commit(recalculate: false)
    }

    // MARK: - References

    /// Adds a value reference to a target line, reusing an existing reference to
    /// the same source when possible. Returns the zero-based reference index.
    @discardableResult
    public func addReference(
        targetNoteID: UUID,
        targetLineID: UUID,
        sourceNoteID: UUID,
        sourceLineID: UUID
    ) -> Int? {
        guard targetNoteID != sourceNoteID || targetLineID != sourceLineID else { return nil }
        guard let targetNoteIndex = index(of: targetNoteID),
              let targetLineIndex = state.notes[targetNoteIndex].lines.firstIndex(where: { $0.id == targetLineID }),
              let sourceNote = note(sourceNoteID),
              let sourceLine = sourceNote.lines.first(where: { $0.id == sourceLineID }) else {
            return nil
        }

        let valueRef = ValueRef(noteID: sourceNoteID, lineID: sourceLine.id)
        var targetLine = state.notes[targetNoteIndex].lines[targetLineIndex]
        let refIndex: Int
        if let existing = targetLine.refs.firstIndex(of: valueRef) {
            refIndex = existing
        } else {
            targetLine.refs.append(valueRef)
            refIndex = targetLine.refs.count - 1
        }
        let token = "$\(refIndex + 1)"
        targetLine.expression = Self.expressionByAppendingReference(targetLine.expression, token: token)
        state.notes[targetNoteIndex].lines[targetLineIndex] = targetLine
        commit()
        return refIndex
    }

    /// Adds a new line to a note that references a value from another line.
    @discardableResult
    public func addLineReferencing(
        noteID: UUID,
        sourceNoteID: UUID,
        sourceLineID: UUID
    ) -> UUID? {
        guard let noteIndex = index(of: noteID),
              let sourceNote = note(sourceNoteID),
              sourceNote.lines.contains(where: { $0.id == sourceLineID }) else {
            return nil
        }
        let line = CalcLine(
            expression: "$1",
            refs: [ValueRef(noteID: sourceNoteID, lineID: sourceLineID)]
        )
        state.notes[noteIndex].lines.append(line)
        commit()
        return line.id
    }

    static func expressionByAppendingReference(_ expression: String, token: String) -> String {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return token }
        guard let last = trimmed.last else { return token }
        if "+-*/^(,".contains(last) {
            return trimmed + " " + token
        }
        return trimmed + " + " + token
    }

    // MARK: - Deleting and undo

    public func deleteNote(noteID: UUID) {
        guard let noteIndex = index(of: noteID) else { return }
        let note = state.notes.remove(at: noteIndex)
        state.deletedUndo = DeletedEntry(note: note, index: noteIndex)
        lastDeletedName = note.displayName
        commit()
        scheduleUndoExpiry()
    }

    @discardableResult
    public func undoDelete() -> Bool {
        guard let entry = state.deletedUndo,
              Date().timeIntervalSince(entry.deletedAt) <= Self.undoWindow else {
            state.deletedUndo = nil
            lastDeletedName = nil
            undoExpiryTimer?.invalidate()
            undoExpiryTimer = nil
            scheduleSave()
            return false
        }
        let index = min(max(entry.index, 0), state.notes.count)
        state.notes.insert(entry.note, at: index)
        state.deletedUndo = nil
        lastDeletedName = nil
        undoExpiryTimer?.invalidate()
        undoExpiryTimer = nil
        commit()
        return true
    }

    public func discardUndo() {
        guard state.deletedUndo != nil else { return }
        state.deletedUndo = nil
        lastDeletedName = nil
        undoExpiryTimer?.invalidate()
        undoExpiryTimer = nil
        scheduleSave()
    }

    /// Drops the deleted-note snapshot once its undo window has passed, so a
    /// torn-off note no longer lingers in memory or in the state file.
    @discardableResult
    public func expireUndoIfNeeded(now: Date = Date()) -> Bool {
        guard let entry = state.deletedUndo,
              now.timeIntervalSince(entry.deletedAt) > Self.undoWindow else {
            return false
        }
        state.deletedUndo = nil
        lastDeletedName = nil
        undoExpiryTimer?.invalidate()
        undoExpiryTimer = nil
        scheduleSave()
        return true
    }

    private func scheduleUndoExpiry() {
        undoExpiryTimer?.invalidate()
        let timer = Timer(timeInterval: Self.undoWindow + 0.25, repeats: false) { [weak self] _ in
            self?.expireUndoIfNeeded()
        }
        RunLoop.main.add(timer, forMode: .common)
        undoExpiryTimer = timer
    }

    // MARK: - Recalculation

    public func recalculate() {
        let input = makeEngineInput()
        do {
            let raw = try engine.evaluate(input)
            var newResults: [UUID: LineResult] = [:]
            newResults.reserveCapacity(raw.count)
            for (key, value) in raw {
                guard let lineID = UUID(uuidString: key) else { continue }
                newResults[lineID] = LineResult(
                    display: value.display,
                    error: value.error,
                    kind: value.kind
                )
            }
            results = newResults
            engineError = nil
        } catch {
            engineError = error.localizedDescription
        }
    }

    private func makeEngineInput(
        candidateNoteID: UUID? = nil,
        candidateLineID: UUID? = nil,
        candidateExpression: String? = nil
    ) -> EngineInput {
        let notes = state.notes.map { note in
            EngineNote(
                id: note.id.uuidString,
                columns: note.excel?.table?.engineColumns() ?? [],
                lines: note.lines.map { line in
                    EngineLine(
                        id: line.id.uuidString,
                        expression: (note.id == candidateNoteID && line.id == candidateLineID)
                            ? (candidateExpression ?? line.expression)
                            : line.expression,
                        refs: line.refs.map {
                            EngineRef(noteID: $0.noteID.uuidString, lineID: $0.lineID.uuidString)
                        }
                    )
                }
            )
        }
        return EngineInput(notes: notes)
    }

    /// Evaluates a candidate expression without changing the note, so the AI
    /// suggestion can show a deterministic preview before the user adopts it.
    public func evaluateCandidate(
        noteID: UUID,
        lineID: UUID,
        candidateExpression: String
    ) -> LineResult? {
        guard line(noteID: noteID, lineID: lineID) != nil else { return nil }
        let input = makeEngineInput(
            candidateNoteID: noteID,
            candidateLineID: lineID,
            candidateExpression: Self.normalizedExpression(candidateExpression)
        )
        do {
            let raw = try engine.evaluate(input)
            guard let value = raw[lineID.uuidString] else { return nil }
            return LineResult(display: value.display, error: value.error, kind: value.kind)
        } catch {
            return LineResult(display: "", error: "计算引擎错误：\(error.localizedDescription)", kind: "error")
        }
    }

    /// The line's natural-language request plus the exact context the AI is
    /// allowed to use: this note's columns and existing value references.
    public func makeAIRequest(
        noteID: UUID,
        lineID: UUID,
        instruction: String
    ) -> AIFormulaRequest? {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let note = note(noteID),
              let line = line(noteID: noteID, lineID: lineID) else {
            return nil
        }

        let columns: [AIColumnInfo]
        if let table = note.excel?.table {
            columns = table.headers.enumerated().map { index, name in
                Self.columnInfo(name: name, values: table.columnValues(at: index))
            }
        } else {
            columns = []
        }

        let references: [AIReferenceInfo] = line.refs.enumerated().map { index, ref in
            let sourceNote = self.note(ref.noteID)
            let sourceLineIndex = sourceNote?.lines.firstIndex(where: { $0.id == ref.lineID })
            let result = self.result(lineID: ref.lineID)
            let value = result?.display.trimmingCharacters(in: .whitespacesAndNewlines)
            return AIReferenceInfo(
                token: "$\(index + 1)",
                source: sourceNote?.displayName ?? "来源已删除",
                lineNumber: sourceLineIndex.map { $0 + 1 },
                value: (value?.isEmpty == false) ? value : nil,
                error: result?.error
            )
        }

        return AIFormulaRequest(
            instruction: trimmed,
            noteKind: note.kind,
            columns: columns,
            references: references
        )
    }

    private static func columnInfo(name: String, values: [TableCell]) -> AIColumnInfo {
        var numericCount = 0
        var textCount = 0
        var samples: [String] = []
        var seen = Set<String>()
        for cell in values {
            switch cell {
            case .number:
                numericCount += 1
            case .text(let raw):
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                textCount += 1
                if samples.count < 12, seen.insert(text).inserted {
                    var display = text.replacingOccurrences(of: "\n", with: " ")
                    if display.count > 28 { display = String(display.prefix(28)) + "…" }
                    samples.append(display)
                }
            case .empty:
                break
            }
        }
        let kind: String
        if numericCount == 0 && textCount == 0 {
            kind = "empty"
        } else if textCount == 0 {
            kind = "numeric"
        } else if numericCount == 0 {
            kind = "text"
        } else {
            kind = "mixed"
        }
        return AIColumnInfo(
            name: name,
            kind: kind,
            samples: (kind == "text" || kind == "mixed") ? samples : []
        )
    }

    // MARK: - Free-form migration and anchor reconciliation

    private func migrateFreeformIfNeeded() -> Bool {
        var changed = false
        if state.schemaVersion < 4 {
            state.schemaVersion = 4
            changed = true
        }
        for index in state.notes.indices {
            var note = state.notes[index]
            if note.bodyRuns.isEmpty {
                let expressions = note.lines
                    .map { $0.expression.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !expressions.isEmpty {
                    note.bodyRuns = [.literal(expressions.joined(separator: "\n"))]
                    changed = true
                }
            }
            let text = note.bodyViewText
            let reconciled = Self.reconcileAnchors(
                previousViewText: text,
                newViewText: text,
                previousAnchors: note.numberAnchors,
                tokens: InlineNumberScanner.scan(runs: note.bodyRuns)
            )
            if reconciled != note.numberAnchors {
                note.numberAnchors = reconciled
                changed = true
            }
            let reconciledCalculations = Self.reconcileCalculationAnchors(
                previousViewText: text,
                newViewText: text,
                previousAnchors: note.calculationAnchors,
                candidates: InlineCalculationDetector.candidates(inRuns: note.bodyRuns)
            )
            if reconciledCalculations != note.calculationAnchors {
                note.calculationAnchors = reconciledCalculations
                changed = true
            }
            state.notes[index] = note
        }
        return changed
    }

    static func normalizedRuns(_ runs: [BodyRun]) -> [BodyRun] {
        var result: [BodyRun] = []
        for run in runs {
            switch run.kind {
            case .text:
                guard !run.text.isEmpty else { continue }
                if let last = result.last, last.kind == .text {
                    result[result.count - 1].text += run.text
                } else {
                    result.append(.literal(run.text))
                }
            case .reference:
                guard let reference = run.reference else { continue }
                result.append(.link(reference))
            }
        }
        return result
    }

    static func insertingReference(
        into runs: [BodyRun],
        atViewIndex viewIndex: Int,
        reference: InlineReference
    ) -> [BodyRun]? {
        let normalized = normalizedRuns(runs)
        let total = normalized.reduce(0) { $0 + Self.viewLength(of: $1) }
        guard viewIndex >= 0, viewIndex <= total else { return nil }
        var result: [BodyRun] = []
        var offset = 0
        var inserted = false
        for run in normalized {
            let length = Self.viewLength(of: run)
            if !inserted, viewIndex < offset + length {
                if run.kind == .text {
                    let local = viewIndex - offset
                    let nsText = run.text as NSString
                    let prefix = nsText.substring(to: local)
                    let suffix = nsText.substring(from: local)
                    if !prefix.isEmpty { result.append(.literal(prefix)) }
                    result.append(.link(reference))
                    if !suffix.isEmpty { result.append(.literal(suffix)) }
                    inserted = true
                } else {
                    result.append(.link(reference))
                    result.append(run)
                    inserted = true
                }
            } else {
                result.append(run)
            }
            offset += length
        }
        if !inserted {
            result.append(.link(reference))
        }
        return normalizedRuns(result)
    }

    private static func viewLength(of run: BodyRun) -> Int {
        switch run.kind {
        case .text:
            return (run.text as NSString).length
        case .reference:
            return 1
        }
    }

    private struct TextEditMap {
        let oldLength: Int
        let newLength: Int
        let prefix: Int
        let suffix: Int

        init(old: String, new: String) {
            let oldNS = old as NSString
            let newNS = new as NSString
            oldLength = oldNS.length
            newLength = newNS.length
            let minimum = min(oldLength, newLength)
            var forward = 0
            while forward < minimum,
                  oldNS.character(at: forward) == newNS.character(at: forward) {
                forward += 1
            }
            var backward = 0
            while backward < minimum - forward,
                  oldNS.character(at: oldLength - 1 - backward)
                    == newNS.character(at: newLength - 1 - backward) {
                backward += 1
            }
            prefix = forward
            suffix = backward
        }

        private var delta: Int { newLength - oldLength }
        private var oldSuffixStart: Int { oldLength - suffix }
        private var newSuffixStart: Int { newLength - suffix }

        /// Maps the location of an existing character (for example the `=` of
        /// a line-end calculation). Suffix affinity matters when an insertion
        /// happens immediately before that character.
        func mappedCharacterLocation(_ location: Int) -> Int {
            if location < prefix { return location }
            if location >= oldSuffixStart { return location + delta }
            return min(prefix, newLength)
        }

        func project(_ range: NSRange) -> NSRange {
            let rawStart = range.location
            let rawEnd = range.location + range.length

            let start: Int
            if rawStart <= prefix {
                start = rawStart
            } else if rawStart >= oldSuffixStart {
                start = rawStart + delta
            } else {
                start = prefix
            }

            let end: Int
            if rawEnd <= prefix {
                end = rawEnd
            } else if rawEnd >= oldSuffixStart {
                end = rawEnd + delta
            } else {
                end = newSuffixStart
            }
            return NSRange(location: start, length: max(0, end - start))
        }
    }

    static func reconcileAnchors(
        previousViewText: String,
        newViewText: String,
        previousAnchors: [NumberAnchor],
        tokens: [InlineNumberToken]
    ) -> [NumberAnchor] {
        let map = TextEditMap(old: previousViewText, new: newViewText)
        let projected = previousAnchors.map { anchor -> (NumberAnchor, NSRange) in
            (
                anchor,
                map.project(
                    NSRange(location: anchor.utf16Location, length: anchor.utf16Length)
                )
            )
        }
        var used = Set<UUID>()
        var result: [NumberAnchor] = []
        result.reserveCapacity(tokens.count)

        for token in tokens {
            let tokenRange = NSRange(location: token.utf16Location, length: token.utf16Length)
            var best: (anchor: NumberAnchor, overlap: Int, distance: Int)?
            for candidate in projected where !used.contains(candidate.0.id) {
                let overlapRange = NSIntersectionRange(tokenRange, candidate.1)
                if overlapRange.length > 0 {
                    let score = (
                        anchor: candidate.0,
                        overlap: overlapRange.length,
                        distance: abs(candidate.1.location - token.utf16Location)
                    )
                    if best == nil
                        || score.overlap > best!.overlap
                        || (score.overlap == best!.overlap && score.distance < best!.distance) {
                        best = score
                    }
                }
            }
            if best == nil {
                // Helps when an edit replaced a broad range but the same
                // literal number was retyped in one operation.
                best = projected
                    .filter { !used.contains($0.0.id) && $0.0.rawText == token.rawText }
                    .map { candidate in
                        (
                            anchor: candidate.0,
                            overlap: 0,
                            distance: abs(candidate.1.location - token.utf16Location)
                        )
                    }
                    .min { $0.distance < $1.distance }
            }
            let anchorID: UUID
            if let best {
                anchorID = best.anchor.id
                used.insert(anchorID)
            } else {
                anchorID = UUID()
            }
            result.append(
                NumberAnchor(
                    id: anchorID,
                    rawText: token.rawText,
                    utf16Location: token.utf16Location,
                    utf16Length: token.utf16Length
                )
            )
        }
        return result
    }

    static func reconcileCalculationAnchors(
        previousViewText: String,
        newViewText: String,
        previousAnchors: [InlineCalculationAnchor],
        candidates: [InlineCalculationCandidate]
    ) -> [InlineCalculationAnchor] {
        let map = TextEditMap(old: previousViewText, new: newViewText)
        var used = Set<UUID>()
        var result: [InlineCalculationAnchor] = []
        result.reserveCapacity(candidates.count)
        for candidate in candidates {
            let old = previousAnchors.first { anchor in
                !used.contains(anchor.id)
                    && map.mappedCharacterLocation(anchor.equalsUTF16Location)
                        == candidate.equalsUTF16Location
            }
            if let old {
                used.insert(old.id)
                result.append(
                    InlineCalculationAnchor(
                        id: old.id,
                        equalsUTF16Location: candidate.equalsUTF16Location
                    )
                )
            } else {
                result.append(
                    InlineCalculationAnchor(
                        equalsUTF16Location: candidate.equalsUTF16Location
                    )
                )
            }
        }
        return result
    }

    // MARK: - Persistence

    private func index(of noteID: UUID) -> Int? {
        state.notes.firstIndex { $0.id == noteID }
    }

    private func commit(recalculate: Bool = true) {
        if recalculate {
            self.recalculate()
        }
        scheduleSave()
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.saveNow()
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    public func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        if let entry = state.deletedUndo,
           Date().timeIntervalSince(entry.deletedAt) > Self.undoWindow {
            state.deletedUndo = nil
            lastDeletedName = nil
            undoExpiryTimer?.invalidate()
            undoExpiryTimer = nil
        }
        do {
            let directory = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let data = try encoder.encode(state)
            try data.write(to: storageURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
            errorMessage = nil
        } catch {
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}
