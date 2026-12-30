import Foundation
import Darwin
import Security
import SmartStickyCore

struct CheckFailure: Error {
    let message: String
}

var totalChecks = 0
var failedChecks = 0
var totalSuites = 0
var failedSuites = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) {
    totalChecks += 1
    if !condition() {
        failedChecks += 1
        print("  ❌ \(message) [\(file):\(line)]")
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String = "", file: String = #fileID, line: Int = #line) {
    totalChecks += 1
    if actual != expected {
        failedChecks += 1
        print("  ❌ \(label.isEmpty ? "值不相等" : label): got \(actual), expected \(expected) [\(file):\(line)]")
    }
}

func require<T>(_ value: T?, _ message: String, file: String = #fileID, line: Int = #line) throws -> T {
    guard let value else {
        totalChecks += 1
        failedChecks += 1
        print("  ❌ \(message) [\(file):\(line)]")
        throw CheckFailure(message: message)
    }
    return value
}

func makeStore() throws -> NoteStore {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SmartStickyChecks-\(UUID().uuidString)", isDirectory: true)
    let url = dir.appendingPathComponent("state.json")
    return try NoteStore(storageURL: url)
}

func suite(_ name: String, _ body: () throws -> Void) {
    totalSuites += 1
    let before = failedChecks
    print("▶︎ \(name)")
    do {
        try body()
    } catch {
        failedChecks += 1
        print("  ❌ suite aborted: \(error)")
    }
    if failedChecks > before {
        failedSuites += 1
        print("  ↳ FAILED")
    } else {
        print("  ↳ ok")
    }
}

func checkTSVParser() {
    let tsv = "车型\t备注\nSUV\t\"第一行\n第二行\"\nMPV\t\"他说\t你好\"\n"
    let rows = TableParser.parseTSV(tsv)
    checkEqual(rows.count, 3, "rows")
    checkEqual(rows[0], ["车型", "备注"], "header")
    checkEqual(rows[1], ["SUV", "第一行\n第二行"], "quoted newline")
    checkEqual(rows[2], ["MPV", "他说\t你好"], "quoted tab")
}

func checkHeaderDetection() throws {
    let tsv = "车型\t样本量\t转化率\nSUV\t10\t20%\nMPV\t\t30%\nSUV\t1,200\t\"\"\n"
    let table = try require(TableParser.table(fromTSV: tsv), "表格应解析成功")
    checkEqual(table.headers, ["车型", "样本量", "转化率"], "headers")
    checkEqual(table.rowCount, 3, "row count")
    checkEqual(table.rows[0][1], .number(10), "numeric with header")
    checkEqual(table.rows[0][2], .number(0.2), "percent")
    checkEqual(table.rows[1][1], .empty, "empty")
    checkEqual(table.rows[2][1], .number(1200), "thousands separator")
    checkEqual(table.rows[2][2], .empty, "empty quoted")
}

func checkNumericFirstRow() throws {
    let table = try require(TableParser.table(fromTSV: "1\t2\n3\t4\n"), "表格应解析成功")
    checkEqual(table.headers, ["列1", "列2"], "generated headers")
    checkEqual(table.rowCount, 2, "first row remains data")
    checkEqual(table.rows[0][0], .number(1), "first cell")
    checkEqual(table.rows[1][1], .number(4), "last cell")
}

func checkDuplicateHeaders() throws {
    let table = try require(TableParser.table(fromTSV: "\t样本量\t样本量\nA\t1\t2\n"), "表格应解析成功")
    checkEqual(table.headers, ["列1", "样本量", "样本量 (2)"], "dedupe")
}

func checkArithmetic() throws {
    let store = try makeStore()
    let noteID = store.createNote()
    let lineID = try require(store.note(noteID)?.lines.first?.id, "first line")
    store.updateExpression(noteID: noteID, lineID: lineID, expression: "2 + 3 * 4")
    checkEqual(store.results[lineID]?.display, "14", "arithmetic")
    check(store.results[lineID]?.error == nil, "no error")
    store.updateExpression(noteID: noteID, lineID: lineID, expression: "2 + 2")
    checkEqual(store.results[lineID]?.display, "4", "live edit")
}

func checkUnitsAndDates() throws {
    let store = try makeStore()
    let noteID = store.createNote()
    let firstID = try require(store.note(noteID)?.lines.first?.id, "first line")
    store.updateExpression(noteID: noteID, lineID: firstID, expression: "65 kg to lb")
    let unitResult = try require(store.results[firstID], "unit result")
    check(unitResult.display.hasSuffix(" lb"), "unit display: \(unitResult.display)")
    check(unitResult.error == nil, "unit no error")

    let secondID = try require(store.addLine(noteID: noteID), "second line")
    store.updateExpression(noteID: noteID, lineID: secondID,
                           expression: "daysBetween(\"2026-12-29\", \"2026-12-31\")")
    checkEqual(store.results[secondID]?.display, "2", "daysBetween")
    store.updateExpression(noteID: noteID, lineID: secondID,
                           expression: "dateAdd(\"2026-12-29\", 3)")
    checkEqual(store.results[secondID]?.display, "2027-01-01", "dateAdd string result")
}

func checkCrossNoteReferences() throws {
    let store = try makeStore()
    let noteA = store.createNote()
    let lineA = try require(store.note(noteA)?.lines.first?.id, "lineA")
    store.updateExpression(noteID: noteA, lineID: lineA, expression: "93")

    let noteB = store.createNote()
    let lineB = try require(store.note(noteB)?.lines.first?.id, "lineB")
    store.updateExpression(noteID: noteB, lineID: lineB, expression: "0")
    let index = try require(store.addReference(
        targetNoteID: noteB, targetLineID: lineB,
        sourceNoteID: noteA, sourceLineID: lineA
    ), "add reference")
    checkEqual(index, 0, "ref index")
    checkEqual(store.line(noteID: noteB, lineID: lineB)?.expression, "0 + $1", "appended token")
    checkEqual(store.results[lineB]?.display, "93", "reference result")

    store.updateExpression(noteID: noteB, lineID: lineB, expression: "$1 * 0.2")
    checkEqual(store.results[lineB]?.display, "18.6", "user edited reference formula")
    store.updateExpression(noteID: noteA, lineID: lineA, expression: "100")
    checkEqual(store.results[lineB]?.display, "20", "source update propagates")

    let noteC = store.createNote()
    let lineC = try require(store.note(noteC)?.lines.first?.id, "lineC")
    store.updateExpression(noteID: noteC, lineID: lineC, expression: "0")
    _ = try require(store.addReference(
        targetNoteID: noteC, targetLineID: lineC,
        sourceNoteID: noteB, sourceLineID: lineB
    ), "chain reference")
    store.updateExpression(noteID: noteC, lineID: lineC, expression: "$1 + 5")
    checkEqual(store.results[lineC]?.display, "25", "chain result")
    store.updateExpression(noteID: noteA, lineID: lineA, expression: "200")
    checkEqual(store.results[lineB]?.display, "40", "chain propagation B")
    checkEqual(store.results[lineC]?.display, "45", "chain propagation C")
}

func checkSameNoteReference() throws {
    let store = try makeStore()
    let noteID = store.createNote()
    let firstID = try require(store.note(noteID)?.lines.first?.id, "first line")
    store.updateExpression(noteID: noteID, lineID: firstID, expression: "10")
    let secondID = try require(store.addLine(noteID: noteID), "second line")
    _ = try require(store.addReference(
        targetNoteID: noteID, targetLineID: secondID,
        sourceNoteID: noteID, sourceLineID: firstID
    ), "same note reference")
    checkEqual(store.line(noteID: noteID, lineID: secondID)?.expression, "$1", "same note token")
    checkEqual(store.results[secondID]?.display, "10", "same note result")
    store.updateExpression(noteID: noteID, lineID: secondID, expression: "$1 * 2")
    checkEqual(store.results[secondID]?.display, "20", "same note edited")
}

func checkDormantReference() throws {
    let store = try makeStore()
    let sourceNote = store.createNote()
    let sourceLine = try require(store.note(sourceNote)?.lines.first?.id, "source line")
    store.updateExpression(noteID: sourceNote, lineID: sourceLine, expression: "9")

    let targetNote = store.createNote()
    let targetLine = try require(store.note(targetNote)?.lines.first?.id, "target line")
    store.updateExpression(noteID: targetNote, lineID: targetLine, expression: "1 + 1")
    _ = try require(store.addReference(
        targetNoteID: targetNote, targetLineID: targetLine,
        sourceNoteID: sourceNote, sourceLineID: sourceLine
    ), "reference created")
    checkEqual(store.line(noteID: targetNote, lineID: targetLine)?.expression,
               "1 + 1 + $1", "reference appended")

    // The user deletes $1 from the formula but the row still lists the source
    // chip. Deleting the source must not break the now-unused row.
    store.updateExpression(noteID: targetNote, lineID: targetLine, expression: "1 + 1")
    store.deleteNote(noteID: sourceNote)
    checkEqual(store.results[targetLine]?.display, "2", "dormant reference does not affect result")
    check(store.results[targetLine]?.error == nil, "dormant reference does not error")
    checkEqual(store.line(noteID: targetNote, lineID: targetLine)?.refs.count, 1, "chip metadata remains")
}

func checkCycleAndBrokenReference() throws {
    let store = try makeStore()
    let noteID = store.createNote()
    let firstID = try require(store.note(noteID)?.lines.first?.id, "first line")
    let secondID = try require(store.addLine(noteID: noteID), "second line")
    _ = try require(store.addReference(
        targetNoteID: noteID, targetLineID: firstID,
        sourceNoteID: noteID, sourceLineID: secondID
    ), "cycle edge 1")
    _ = try require(store.addReference(
        targetNoteID: noteID, targetLineID: secondID,
        sourceNoteID: noteID, sourceLineID: firstID
    ), "cycle edge 2")
    checkEqual(store.results[firstID]?.error, "循环引用", "cycle first")
    checkEqual(store.results[secondID]?.error, "循环引用", "cycle second")
    check(store.addReference(
        targetNoteID: noteID, targetLineID: firstID,
        sourceNoteID: noteID, sourceLineID: firstID
    ) == nil, "self reference rejected")

    let noteA = store.createNote()
    let lineA = try require(store.note(noteA)?.lines.first?.id, "lineA")
    store.updateExpression(noteID: noteA, lineID: lineA, expression: "5")
    let noteB = store.createNote()
    let lineB = try require(store.note(noteB)?.lines.first?.id, "lineB")
    _ = try require(store.addReference(
        targetNoteID: noteB, targetLineID: lineB,
        sourceNoteID: noteA, sourceLineID: lineA
    ), "broken ref setup")
    checkEqual(store.results[lineB]?.display, "5", "pre-delete ref")
    store.deleteNote(noteID: noteA)
    check(store.results[lineB]?.error?.contains("引用失效") == true, "broken ref error")
}

func checkPersistence() throws {
    let store = try makeStore()
    let noteA = store.createNote()
    let lineA = try require(store.note(noteA)?.lines.first?.id, "lineA")
    store.updateExpression(noteID: noteA, lineID: lineA, expression: "93")
    let noteB = store.createNote()
    let lineB = try require(store.note(noteB)?.lines.first?.id, "lineB")
    _ = try require(store.addReference(
        targetNoteID: noteB, targetLineID: lineB,
        sourceNoteID: noteA, sourceLineID: lineA
    ), "persisted reference")
    store.updateExpression(noteID: noteB, lineID: lineB, expression: "$1 * 2")
    store.setPinned(noteID: noteB, isPinned: true)
    store.saveNow()

    let fileAttributes = try FileManager.default.attributesOfItem(atPath: store.storageURL.path)
    let filePermissions = (fileAttributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    checkEqual(filePermissions, 0o600, "state file permissions are private")
    let directoryAttributes = try FileManager.default.attributesOfItem(
        atPath: store.storageURL.deletingLastPathComponent().path
    )
    let directoryPermissions = (directoryAttributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    checkEqual(directoryPermissions, 0o700, "state directory permissions are private")

    let reopened = try NoteStore(storageURL: store.storageURL)
    checkEqual(reopened.state.notes.count, 2, "notes restored")
    checkEqual(reopened.results[lineB]?.display, "186", "results recomputed")
    checkEqual(reopened.line(noteID: noteB, lineID: lineB)?.refs.count, 1, "refs restored")
    checkEqual(reopened.line(noteID: noteB, lineID: lineB)?.refs.first?.noteID, noteA, "ref target restored")
    checkEqual(reopened.note(noteB)?.isPinned, true, "pin state persists")
    checkEqual(reopened.note(noteA)?.isPinned, false, "other notes stay unpinned")
    reopened.setPinned(noteID: noteB, isPinned: false)
    checkEqual(reopened.note(noteB)?.isPinned, false, "pin can be turned off")
}

func checkDeleteUndo() throws {
    let store = try makeStore()
    let noteA = store.createNote()
    let lineA = try require(store.note(noteA)?.lines.first?.id, "lineA")
    store.updateExpression(noteID: noteA, lineID: lineA, expression: "7")
    let noteB = store.createNote()
    let lineB = try require(store.note(noteB)?.lines.first?.id, "lineB")
    _ = try require(store.addReference(
        targetNoteID: noteB, targetLineID: lineB,
        sourceNoteID: noteA, sourceLineID: lineA
    ), "undo reference setup")
    store.deleteNote(noteID: noteA)
    checkEqual(store.state.notes.count, 1, "note deleted")
    check(store.results[lineB]?.error?.contains("引用失效") == true, "deleted ref invalid")
    check(!store.expireUndoIfNeeded(now: Date()), "fresh undo is not expired")
    check(store.canUndoDelete, "undo still available before window")
    check(store.undoDelete(), "undo available")
    checkEqual(store.state.notes.count, 2, "note restored")
    checkEqual(store.results[lineB]?.display, "7", "reference works after undo")

    store.deleteNote(noteID: noteA)
    check(store.expireUndoIfNeeded(now: Date().addingTimeInterval(31)), "expired undo is pruned")
    check(store.state.deletedUndo == nil, "deleted note snapshot removed after undo window")
    check(!store.undoDelete(), "undo unavailable after expiry")
}

func checkTableAggregates() throws {
    let store = try makeStore()
    let tsv = "车型\t样本量\t转化率\nSUV\t10\t20%\nMPV\t20\t30%\nSUV\t30\t\n"
    let table = try require(TableParser.table(fromTSV: tsv), "table parsed")
    let noteID = store.createExcelNote(table: table)
    let firstID = try require(store.note(noteID)?.lines.first?.id, "first line")
    store.updateExpression(noteID: noteID, lineID: firstID, expression: "sum(@样本量)")
    checkEqual(store.results[firstID]?.display, "60", "sum skips missing")

    let secondID = try require(store.addLine(noteID: noteID), "second line")
    store.updateExpression(noteID: noteID, lineID: secondID, expression: "weightedAvg(@转化率, @样本量)")
    checkEqual(store.results[secondID]?.display, "0.26666666666667", "weighted avg pairs rows")

    let thirdID = try require(store.addLine(noteID: noteID), "third line")
    store.updateExpression(noteID: noteID, lineID: thirdID,
                           expression: "sumIf(@样本量, @车型, \"SUV\") / sum(@样本量) * 100")
    checkEqual(store.results[thirdID]?.display, "66.666666666667", "sumIf share")

    let fourthID = try require(store.addLine(noteID: noteID), "fourth line")
    store.updateExpression(noteID: noteID, lineID: fourthID, expression: "count(@转化率)")
    checkEqual(store.results[fourthID]?.display, "2", "count skips missing")
}

func checkErrors() throws {
    let store = try makeStore()
    let noteID = store.createNote()
    let firstID = try require(store.note(noteID)?.lines.first?.id, "first line")
    store.updateExpression(noteID: noteID, lineID: firstID, expression: "2 +")
    check(store.results[firstID]?.error?.contains("公式") == true, "incomplete formula")
    store.updateExpression(noteID: noteID, lineID: firstID, expression: "foo + 1")
    check(store.results[firstID]?.error?.contains("未知名称") == true, "unknown symbol")
    store.updateExpression(noteID: noteID, lineID: firstID, expression: "1/0")
    check(store.results[firstID]?.error?.contains("有效数字") == true, "non-finite result")
    store.updateExpression(noteID: noteID, lineID: firstID, expression: "@样本量")
    check(store.results[firstID]?.error?.contains("没有表格列") == true, "desktop unknown column")
}

func checkCellRange() {
    let range = CellRange(a1: "$A$1:$C$4")
    checkEqual(range?.startRow, 1, "range start row")
    checkEqual(range?.endRow, 4, "range end row")
    checkEqual(range?.startColumn, 1, "range start col")
    checkEqual(range?.endColumn, 3, "range end col")
    checkEqual(range?.a1, "A1:C4", "normalized address")
    checkEqual(range?.rowCount, 4, "row count")
    checkEqual(range?.columnCount, 3, "column count")

    let reversed = CellRange(a1: "C4:A1")
    checkEqual(reversed?.a1, "A1:C4", "reversed range normalized")
    checkEqual(CellRange(a1: "B2")?.a1, "B2", "single cell")
    checkEqual(CellRange(a1: "Sheet1!$B$2:$D$6")?.a1, "B2:D6", "sheet prefix removed")
    check(CellRange(a1: "A0") == nil, "row zero rejected")
    check(CellRange(a1: "XFE1") == nil, "column beyond XFD rejected")
    check(CellRange(a1: "A1:B") == nil, "incomplete reference rejected")
}

func fixtureURL() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Tests/Fixtures/sample.xlsx")
}

func checkXLSXReader() throws {
    let url = fixtureURL()
    check(FileManager.default.fileExists(atPath: url.path), "fixture exists")
    let names = try ExcelFileReader.sheetNames(at: url)
    checkEqual(names.count, 3, "sheet count")
    check(names.contains("数据") && names.contains("第二张") && names.contains("纯数字"), "sheet names")

    let snapshot = try ExcelFileReader.read(url: url, sheetName: "数据")
    checkEqual(snapshot.sheetName, "数据", "sheet name")
    checkEqual(snapshot.range, "A1:D5", "used range")
    checkEqual(snapshot.table.headers, ["车型", "样本量", "转化率", "是否重点"], "xlsx headers")
    checkEqual(snapshot.table.rowCount, 4, "xlsx row count")
    checkEqual(snapshot.table.rows[0][0], .text("SUV"), "xlsx shared text")
    checkEqual(snapshot.table.rows[0][1], .number(10), "xlsx number")
    checkEqual(snapshot.table.rows[2][2], .empty, "xlsx empty cell")
    checkEqual(snapshot.table.rows[3][1], .number(5), "xlsx last row")
    checkEqual(snapshot.table.rows[0][3], .text("是"), "xlsx text")

    let subset = try ExcelFileReader.read(url: url, sheetName: "数据", range: "B2:C3")
    checkEqual(subset.table.headers, ["列1", "列2"], "numeric subset generated headers")
    checkEqual(subset.range, "B2:C3", "subset range")
    checkEqual(subset.table.rowCount, 2, "subset rows")
    checkEqual(subset.table.rows[1][1], .number(0.3), "subset value")

    let numeric = try ExcelFileReader.read(url: url, sheetName: "纯数字")
    checkEqual(numeric.table.headers, ["列1", "列2"], "sheet with numeric first row")
    checkEqual(numeric.table.rows[1][1], .number(4), "numeric sheet last cell")

    var threw = false
    do {
        _ = try ExcelFileReader.read(url: url, sheetName: "不存在")
    } catch {
        threw = true
    }
    check(threw, "missing sheet throws")

    threw = false
    do {
        _ = try ExcelFileReader.read(url: url, sheetName: "数据", range: "XFE1")
    } catch {
        threw = true
    }
    check(threw, "invalid range throws")
}

func checkExcelStoreUpdates() throws {
    let store = try makeStore()
    let noteID = store.createNote()
    let lineID = try require(store.note(noteID)?.lines.first?.id, "line")
    store.updateExpression(noteID: noteID, lineID: lineID, expression: "sum(@样本量)")
    let snapshot = try ExcelFileReader.read(url: fixtureURL(), sheetName: "数据")
    check(store.updateExcelSnapshot(
        noteID: noteID,
        table: snapshot.table,
        mode: .file,
        fileName: snapshot.fileName,
        filePath: snapshot.filePath,
        sheetName: snapshot.sheetName,
        range: snapshot.range
    ), "snapshot update accepted")
    let note = try require(store.note(noteID), "note after snapshot")
    check(note.kind == .excel, "note becomes excel")
    checkEqual(note.excel?.filePath, snapshot.filePath, "file path persisted")
    checkEqual(note.excel?.sheetName, "数据", "sheet persisted")
    checkEqual(note.excel?.range, "A1:D5", "range persisted")
    checkEqual(note.excel?.lastError, nil, "no initial error")
    checkEqual(store.results[lineID]?.display, "65", "formula recalculated after table update")

    check(store.setExcelError(noteID: noteID, message: "Excel 没有运行"), "error recorded")
    checkEqual(store.note(noteID)?.excel?.lastError, "Excel 没有运行", "error visible")
    checkEqual(store.note(noteID)?.excel?.table?.rowCount, 4, "error keeps last good data")
    checkEqual(store.results[lineID]?.display, "65", "error does not erase result")
    check(!store.setExcelError(noteID: noteID, message: "Excel 没有运行"), "same error not rewritten")

    let refreshedTable = TableData(headers: snapshot.table.headers, rows: snapshot.table.rows, capturedAt: Date().addingTimeInterval(5))
    check(store.updateExcelData(noteID: noteID, table: refreshedTable), "refresh accepted")
    checkEqual(store.note(noteID)?.excel?.lastError, nil, "successful refresh clears error")
    check(store.note(noteID)?.excel?.table?.hasSameContent(as: refreshedTable) == true, "same content preserved")
}

func checkExpressionNormalization() throws {
    let store = try makeStore()
    let tsv = "车型\t样本量\nSUV\t40\nMPV\t23\n"
    let table = try require(TableParser.table(fromTSV: tsv), "table")
    let noteID = store.createExcelNote(table: table)
    let lineID = try require(store.note(noteID)?.lines.first?.id, "line")
    store.updateExpression(
        noteID: noteID,
        lineID: lineID,
        expression: "sumIf（@样本量，@车型，“SUV”）"
    )
    checkEqual(store.line(noteID: noteID, lineID: lineID)?.expression,
               "sumIf(@样本量,@车型,\"SUV\")", "full-width punctuation normalized")
    checkEqual(store.results[lineID]?.display, "40", "normalized formula evaluates")
}

func checkAIConfigurationEndpoint() {
    let config = AIConfiguration(
        baseURL: "https://api.deepseek.com/v1/",
        model: "deepseek-chat",
        apiKey: "sk-test"
    )
    checkEqual(config.endpointURL?.absoluteString,
               "https://api.deepseek.com/v1/chat/completions", "endpoint appended once")
    check(config.isConfigured, "complete config is configured")

    let full = AIConfiguration(
        baseURL: "https://example.test/v1/chat/completions",
        model: "m",
        apiKey: "k"
    )
    checkEqual(full.endpointURL?.absoluteString,
               "https://example.test/v1/chat/completions", "full endpoint not duplicated")

    let local = AIConfiguration(baseURL: "http://127.0.0.1:8080/v1", model: "m", apiKey: "k")
    check(local.endpointURL != nil, "http localhost allowed")

    let noScheme = AIConfiguration(baseURL: "api.example.com/v1", model: "m", apiKey: "k")
    check(noScheme.endpointURL == nil, "missing scheme rejected")
    check(!noScheme.isConfigured, "invalid endpoint not configured")

    let noKey = AIConfiguration(baseURL: "https://api.example.com/v1", model: "m", apiKey: "")
    check(!noKey.isConfigured, "missing key not configured")
}

func checkAppleScriptValueParsing() throws {
    func run(_ source: String) throws -> NSAppleEventDescriptor {
        let script = try require(NSAppleScript(source: source), "compile AppleScript")
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            throw CheckFailure(message: "AppleScript error: \(errorInfo)")
        }
        return result
    }

    let matrixDescriptor = try run("return {{\"车型\", \"样本量\"}, {\"SUV\", 10}}")
    let range = try require(CellRange(a1: "A1:B2"), "range")
    let table = try require(
        ExcelLiveValueParser.table(from: matrixDescriptor, range: range, capturedAt: Date()),
        "AppleScript matrix table"
    )
    checkEqual(table.headers, ["车型", "样本量"], "AppleScript table headers")
    checkEqual(table.rowCount, 1, "AppleScript table rows")
    checkEqual(table.rows[0][0], .text("SUV"), "AppleScript text cell")
    checkEqual(table.rows[0][1], .number(10), "AppleScript integer cell")

    let scalarDescriptor = try run("return {10, 0.25, true, false, missing value, \"文本\"}")
    let cells = ExcelLiveValueParser.flatten(scalarDescriptor)
    checkEqual(cells.count, 6, "AppleScript scalar count")
    checkEqual(cells[0], .number(10), "AppleScript int")
    checkEqual(cells[1], .number(0.25), "AppleScript real")
    checkEqual(cells[2], .text("TRUE"), "AppleScript true")
    checkEqual(cells[3], .text("FALSE"), "AppleScript false")
    checkEqual(cells[4], .empty, "AppleScript missing value")
    checkEqual(cells[5], .text("文本"), "AppleScript Unicode text")

    let shortDescriptor = try run("return {1, 2, 3}")
    check(ExcelLiveValueParser.table(fromFlat: ExcelLiveValueParser.flatten(shortDescriptor),
                                     range: range, capturedAt: Date()) != nil,
          "short data padded to the bound rectangle")
    let longDescriptor = try run("return {1, 2, 3, 4, 5}")
    check(ExcelLiveValueParser.table(fromFlat: ExcelLiveValueParser.flatten(longDescriptor),
                                     range: range, capturedAt: Date()) == nil,
          "non-rectangular/multi-area data rejected")
}

func checkAIFormulaValidator() {
    check(AIFormulaValidator.validate(
        expression: "weightedAvg(@转化率, @样本量)",
        columns: ["转化率", "样本量"], refCount: 0
    ) == nil, "valid weightedAvg")
    check(AIFormulaValidator.validate(
        expression: "sumIf(@样本量, @车型, \"SUV\") / sum(@样本量) * 100",
        columns: ["车型", "样本量"], refCount: 0
    ) == nil, "valid share formula with string literal containing no @")
    check(AIFormulaValidator.validate(
        expression: "sumIf(@值, @条件, \"@不是列\")",
        columns: ["值", "条件"], refCount: 0
    ) == nil, "@ inside a string is ignored")
    check(AIFormulaValidator.validate(
        expression: "sum(@[样本 量])",
        columns: ["样本 量"], refCount: 0
    ) == nil, "bracket column with space")
    check(AIFormulaValidator.validate(
        expression: "$1 * 0.13",
        columns: [], refCount: 1
    ) == nil, "valid reference")
    check(AIFormulaValidator.validate(
        expression: "daysBetween(\"2026-12-29\", \"2026-12-31\")",
        columns: [], refCount: 0
    ) == nil, "date function")
    check(AIFormulaValidator.validate(
        expression: "sum(@不存在)",
        columns: ["样本量"], refCount: 0
    ) != nil, "unknown column rejected")
    check(AIFormulaValidator.validate(
        expression: "eval(1)",
        columns: [], refCount: 0
    ) != nil, "unknown function rejected")
    check(AIFormulaValidator.validate(
        expression: "$2 * 1",
        columns: [], refCount: 1
    ) != nil, "out-of-range reference rejected")
    check(AIFormulaValidator.validate(
        expression: "1; 2",
        columns: [], refCount: 0
    ) != nil, "multiple statements rejected")
    check(AIFormulaValidator.validate(
        expression: "1 + 2\n3 + 4",
        columns: [], refCount: 0
    ) != nil, "multiline rejected")
    check(AIFormulaValidator.validate(
        expression: String(repeating: "1+", count: 400) + "1",
        columns: [], refCount: 0
    ) != nil, "overlong expression rejected")
}

func checkAIContextAndCandidate() throws {
    let store = try makeStore()
    let sourceNote = store.createNote()
    let sourceLine = try require(store.note(sourceNote)?.lines.first?.id, "source line")
    store.updateExpression(noteID: sourceNote, lineID: sourceLine, expression: "93")

    let tsv = "车型\t样本量\t转化率\nSUV\t10\t20%\nMPV\t20\t30%\nSUV\t30\t\n"
    let table = try require(TableParser.table(fromTSV: tsv), "table")
    let noteID = store.createExcelNote(table: table)
    let lineID = try require(store.note(noteID)?.lines.first?.id, "excel line")
    store.updateExpression(noteID: noteID, lineID: lineID, expression: "0")
    _ = try require(store.addReference(
        targetNoteID: noteID, targetLineID: lineID,
        sourceNoteID: sourceNote, sourceLineID: sourceLine
    ), "reference for AI context")
    store.updateExpression(noteID: noteID, lineID: lineID, expression: "按样本量加权平均")

    let request = try require(
        store.makeAIRequest(noteID: noteID, lineID: lineID, instruction: "按样本量加权平均"),
        "AI request"
    )
    checkEqual(request.instruction, "按样本量加权平均", "instruction")
    check(request.noteKind == .excel, "note kind excel")
    checkEqual(request.columns.map(\.name), ["车型", "样本量", "转化率"], "AI column names")
    checkEqual(request.columns[0].kind, "text", "text column kind")
    check(request.columns[0].samples.contains("SUV"), "text column samples")
    checkEqual(request.columns[1].kind, "numeric", "numeric column kind")
    checkEqual(request.columns[2].kind, "numeric", "numeric column with blank kind")
    checkEqual(request.references.count, 1, "AI reference count")
    checkEqual(request.references[0].token, "$1", "AI reference token")
    checkEqual(request.references[0].value, "93", "AI reference current value")
    checkEqual(request.references[0].source, store.note(sourceNote)?.displayName ?? "", "AI reference source")

    let preview = try require(
        store.evaluateCandidate(
            noteID: noteID, lineID: lineID,
            candidateExpression: "weightedAvg(@转化率, @样本量)"
        ),
        "candidate preview"
    )
    checkEqual(preview.display, "0.26666666666667", "preview is computed by local engine")
    check(preview.error == nil, "preview has no error")
    checkEqual(store.line(noteID: noteID, lineID: lineID)?.expression,
               "按样本量加权平均", "candidate preview does not mutate the note")

    let invalidPreview = store.evaluateCandidate(
        noteID: noteID, lineID: lineID, candidateExpression: "sum(@不存在)"
    )
    check(invalidPreview?.error?.contains("未知列") == true, "invalid candidate error")

    let desktopNote = store.createNote()
    let desktopLine = try require(
        store.addLineReferencing(
            noteID: desktopNote,
            sourceNoteID: sourceNote,
            sourceLineID: sourceLine
        ),
        "desktop reference line"
    )
    let desktopRequest = try require(
        store.makeAIRequest(noteID: desktopNote, lineID: desktopLine, instruction: "把 65 kg 换成磅"),
        "desktop AI request"
    )
    check(desktopRequest.noteKind == .desktop, "desktop note kind")
    checkEqual(desktopRequest.columns.count, 0, "desktop has no columns")
    checkEqual(desktopRequest.references.count, 1, "desktop reference context")
    checkEqual(desktopRequest.references[0].token, "$1", "desktop reference token")
}

func checkAIClientWithMockServer() throws {
    defer { MockURLProtocol.handler = nil }
    let config = AIConfiguration(
        baseURL: "https://mock.local/v1",
        model: "mock-model",
        apiKey: "sk-test-secret"
    )
    let sessionConfiguration = URLSessionConfiguration.ephemeral
    sessionConfiguration.protocolClasses = [MockURLProtocol.self]
    let session = URLSession(configuration: sessionConfiguration)
    let client = AIClient(configuration: config, session: session)
    let formulaRequest = AIFormulaRequest(
        instruction: "按样本量加权平均",
        noteKind: .excel,
        columns: [
            AIColumnInfo(name: "转化率", kind: "numeric"),
            AIColumnInfo(name: "样本量", kind: "numeric")
        ],
        references: []
    )

    func response(for request: URLRequest, status: Int, object: Any) throws -> (HTTPURLResponse, Data) {
        guard request.url?.absoluteString == "https://mock.local/v1/chat/completions" else {
            throw NSError(domain: "Checks", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "unexpected URL"])
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-secret" else {
            throw NSError(domain: "Checks", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "missing bearer key"])
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        let response = try require(
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            ),
            "HTTP response"
        )
        return (response, data)
    }

    MockURLProtocol.handler = { request in
        let content = "```json\n{\"expression\":\"weightedAvg(@转化率, @样本量)\"}\n```"
        return try response(
            for: request,
            status: 200,
            object: ["choices": [["message": ["content": content]]]]
        )
    }
    switch runAsync({ try await client.translate(formulaRequest) }) {
    case .success(let plan):
        checkEqual(plan.expression, "weightedAvg(@转化率, @样本量)", "AI client parses fenced JSON")
    case .failure(let error):
        check(false, "AI client success path failed: \(error.localizedDescription)")
    }

    // Compatibility fallback: first call rejects response_format with HTTP 400,
    // second call omits it and succeeds.
    final class Counter {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            return count
        }
        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }
    let counter = Counter()
    MockURLProtocol.handler = { request in
        if counter.next() == 1 {
            return try response(
                for: request,
                status: 400,
                object: ["error": ["message": "response_format is not supported"]]
            )
        }
        return try response(
            for: request,
            status: 200,
            object: ["choices": [["message": ["content": "{\"expression\":\"sum(@样本量)\"}"] ]]]
        )
    }
    switch runAsync({ try await client.translate(formulaRequest) }) {
    case .success(let plan):
        checkEqual(plan.expression, "sum(@样本量)", "AI client retries without JSON mode")
        checkEqual(counter.value, 2, "AI client retried exactly once")
    case .failure(let error):
        check(false, "AI client fallback failed: \(error.localizedDescription)")
    }

    MockURLProtocol.handler = { request in
        try response(
            for: request,
            status: 401,
            object: ["error": ["message": "bad key sk-test-secret"]]
        )
    }
    switch runAsync({ try await client.translate(formulaRequest) }) {
    case .failure(let error):
        let message = error.localizedDescription
        check(message.contains("鉴权失败"), "401 mapped to auth failure")
        check(!message.contains("sk-test-secret"), "error does not leak API key")
    case .success:
        check(false, "401 should fail")
    }

    MockURLProtocol.handler = { request in
        try response(
            for: request,
            status: 200,
            object: ["choices": [["message": ["content": "{\"error\":\"缺少样本量\"}"]]]]
        )
    }
    switch runAsync({ try await client.translate(formulaRequest) }) {
    case .failure(let error):
        check(error.localizedDescription.contains("无法把这句话转换成公式"), "model rejection mapped")
        check(error.localizedDescription.contains("缺少样本量"), "model rejection reason preserved")
    case .success:
        check(false, "model rejection should fail")
    }

    let unconfigured = AIClient(
        configuration: AIConfiguration(baseURL: "https://mock.local/v1", model: "m", apiKey: ""),
        session: session
    )
    switch runAsync({ try await unconfigured.translate(formulaRequest) }) {
    case .failure(let error):
        check(error.localizedDescription.contains("尚未配置"), "unconfigured AI is explained")
    case .success:
        check(false, "unconfigured AI should fail")
    }
}

suite("TSV parser — quoted tabs/newlines") { checkTSVParser() }
suite("TSV parser — header detection and cell typing") { try checkHeaderDetection() }
suite("TSV parser — numeric first row") { try checkNumericFirstRow() }
suite("TSV parser — duplicate headers") { try checkDuplicateHeaders() }
suite("Store — arithmetic and live edit") { try checkArithmetic() }
suite("Store — units and dates") { try checkUnitsAndDates() }
suite("Store — cross-note references and propagation") { try checkCrossNoteReferences() }
suite("Store — same-note reference") { try checkSameNoteReference() }
suite("Store — dormant reference after editing formula") { try checkDormantReference() }
suite("Store — cycles and broken references") { try checkCycleAndBrokenReference() }
suite("Store — persistence") { try checkPersistence() }
suite("Store — delete and undo") { try checkDeleteUndo() }
suite("Store — table aggregates") { try checkTableAggregates() }
suite("Store — error states") { try checkErrors() }
suite("Cell range — A1 parsing and normalization") { checkCellRange() }
suite("XLSX reader — sheets, range, types") { try checkXLSXReader() }
suite("Store — Excel binding updates and source errors") { try checkExcelStoreUpdates() }
suite("Store — expression normalization") { try checkExpressionNormalization() }
suite("AI — endpoint and configuration validation") { checkAIConfigurationEndpoint() }
suite("Excel — AppleScript value bridge without Excel") { try checkAppleScriptValueParsing() }
suite("AI — formula validator") { checkAIFormulaValidator() }
suite("AI — request context and local preview") { try checkAIContextAndCandidate() }
suite("AI — client with mock OpenAI-compatible server") { try checkAIClientWithMockServer() }
func checkInlineCalculations() throws {
    let store = try makeStore()
    let noteID = store.createNote()
    store.setBodyText(
        noteID: noteID,
        text: "预算：12,846 + 4900 + 800 + 3500 + 6000 + 1000 ="
    )
    var calculations = store.inlineCalculations(noteID: noteID)
    checkEqual(calculations.count, 1, "one inline calculation")
    checkEqual(calculations.first?.result.display, "29046", "user's budget expression evaluates directly")
    check(calculations.first?.result.error == nil, "direct calculation has no error")
    checkEqual(calculations.first?.expression, "12,846 + 4900 + 800 + 3500 + 6000 + 1000", "display source")

    // Full-width operators and a Chinese label are accepted; no trailing equals means no result.
    store.setBodyText(noteID: noteID, text: "合计：12，846＋4900×2＝")
    calculations = store.inlineCalculations(noteID: noteID)
    checkEqual(calculations.first?.result.display, "22646", "full-width arithmetic")
    store.setBodyText(noteID: noteID, text: "合计：12,846 + 4900 + 800")
    checkEqual(store.inlineCalculations(noteID: noteID).count, 0, "no equals, no calculation")
    store.setBodyText(noteID: noteID, text: "文件编号 A1200 =")
    checkEqual(store.inlineCalculations(noteID: noteID).count, 0, "identifier equals is not arithmetic")

    // Multiple lines: results are tied to the equals character in each line.
    store.setBodyText(noteID: noteID, text: "2 + 3 =\n备注 10 * 2 =   \n这一行只有 123 =")
    calculations = store.inlineCalculations(noteID: noteID)
    checkEqual(calculations.map { $0.result.display }, ["5", "20"], "multiple inline calculations")
    let nsText = "2 + 3 =\n备注 10 * 2 =   \n这一行只有 123 =" as NSString
    for calculation in calculations {
        checkEqual(
            nsText.substring(with: NSRange(location: calculation.equalsUTF16Location, length: 1)),
            "=",
            "equals location points at the operator"
        )
    }

    // An invalid arithmetic suffix produces an error state, never a stale or invented value.
    store.setBodyText(noteID: noteID, text: "2 + × =")
    calculations = store.inlineCalculations(noteID: noteID)
    checkEqual(calculations.count, 1, "invalid arithmetic still recognized")
    check(calculations.first?.result.error != nil, "invalid arithmetic reports an error")
    store.setBodyText(noteID: noteID, text: "合计：sum(12000,345,678,901,23,456) =")
    checkEqual(
        store.inlineCalculations(noteID: noteID).first?.result.display,
        "14403",
        "unspaced function arguments are not mistaken for thousands separators"
    )
    store.setBodyText(noteID: noteID, text: "-1200 + 200 =")
    checkEqual(
        store.inlineCalculations(noteID: noteID).first?.result.display,
        "-1000",
        "leading unary sign belongs to the inline expression"
    )
    store.setBodyText(noteID: noteID, text: "（100 + 200） × 2 =")
    checkEqual(
        store.inlineCalculations(noteID: noteID).first?.result.display,
        "600",
        "leading grouping parenthesis belongs to the inline expression"
    )
    checkEqual(store.evaluateInlineExpression("2 + 3 * 4").display, "14", "standalone engine evaluation")
    store.setBodyText(noteID: noteID, text: "重量 65 kg to lb =")
    checkEqual(
        store.inlineCalculations(noteID: noteID).first?.result.display,
        "143.30047042 lb",
        "inline calculation also supports unit conversion"
    )

    // A line made of live inline references participates in the calculation.
    let sourceID = store.createNote()
    let budgetID = store.createNote()
    store.setBodyText(noteID: sourceID, text: "总计 12,846")
    store.setBodyText(noteID: budgetID, text: "轮组 4900\n轮胎 800\n曲柄 3500\n套件 6000\n链条 1000")
    let sourceAnchor = try require(store.note(sourceID)?.numberAnchors.first, "source total anchor")
    let budgetAnchors = try require(store.note(budgetID)?.numberAnchors, "budget anchors")
    var liveRuns: [BodyRun] = [
        .link(InlineReference(sourceNoteID: sourceID, sourceAnchorID: sourceAnchor.id))
    ]
    for anchor in budgetAnchors {
        liveRuns.append(.literal(" + "))
        liveRuns.append(.link(InlineReference(sourceNoteID: budgetID, sourceAnchorID: anchor.id)))
    }
    liveRuns.append(.literal(" =\n轮组 4900\n轮胎 800\n曲柄 3500\n套件 6000\n链条 1000"))
    store.updateBodyRuns(noteID: budgetID, runs: liveRuns)
    calculations = store.inlineCalculations(noteID: budgetID)
    checkEqual(calculations.count, 1, "reference-based calculation recognized")
    checkEqual(calculations.first?.result.display, "29046", "live references sum directly")
    store.setBodyText(noteID: sourceID, text: "总计 13,000")
    checkEqual(
        store.inlineCalculations(noteID: budgetID).first?.result.display,
        "29200",
        "calculation updates when a referenced source changes"
    )
    store.deleteNote(noteID: sourceID)
    let brokenCalculations = store.inlineCalculations(noteID: budgetID)
    checkEqual(brokenCalculations.count, 1, "calculation with broken source remains anchored")
    check(brokenCalculations.first?.result.error != nil, "broken reference errors instead of showing a stale result")
}

func checkCalculationResultReferences() throws {
    let store = try makeStore()
    let source = store.createNote()
    let target = store.createNote()
    store.setBodyText(noteID: source, text: "6000 + 4000 + 3000 =")
    var sourceNote = try require(store.note(source), "source note")
    let sourceCalculation = try require(
        sourceNote.calculationAnchors.first,
        "calculation anchor"
    )
    checkEqual(sourceNote.calculationAnchors.count, 1, "one calculation anchor")
    checkEqual(store.inlineCalculations(noteID: source).first?.id, sourceCalculation.id, "displayed result is anchored")
    checkEqual(store.inlineCalculations(noteID: source).first?.result.display, "13000", "source calculation")

    store.setBodyText(noteID: target, text: "合计 ")
    var targetNote = try require(store.note(target), "target note")
    let referenceID = try require(
        store.insertInlineCalculationReference(
            targetNoteID: target,
            atViewIndex: targetNote.bodyViewLength,
            sourceNoteID: source,
            sourceCalculationID: sourceCalculation.id
        ),
        "insert calculation result reference"
    )
    targetNote = try require(store.note(target), "target after reference")
    var targetReference = try require(
        targetNote.bodyRuns.compactMap { $0.reference }.first,
        "calculation reference run"
    )
    checkEqual(targetReference.id, referenceID, "reference occurrence id")
    checkEqual(targetReference.sourceCalculationID, sourceCalculation.id, "source calculation id stored")
    checkEqual(store.inlineValue(for: targetReference).display, "13000", "dragged calculation result value")
    check(!store.inlineValue(for: targetReference).isBroken, "calculation reference is live")

    // A note can also use a dragged calculation result as an operand of its
    // own line-end calculation.
    check(
        store.updateBodyRuns(
            noteID: target,
            runs: targetNote.bodyRuns + [.literal(" + 1000 =")]
        ),
        "append arithmetic around calculation reference"
    )
    targetNote = try require(store.note(target), "target with calculation")
    let targetCalculation = try require(targetNote.calculationAnchors.first, "target calculation anchor")
    checkEqual(
        store.inlineCalculations(noteID: target).first?.result.display,
        "14000",
        "calculation result participates in another calculation"
    )

    // Editing the source expression keeps its calculation id; the downstream
    // reference and the downstream calculation result both update.
    store.setBodyText(noteID: source, text: "6500 + 4000 + 3000 =")
    sourceNote = try require(store.note(source), "edited source")
    checkEqual(sourceNote.calculationAnchors.first?.id, sourceCalculation.id, "calculation id survives expression edit")
    checkEqual(store.inlineValue(for: targetReference).display, "13500", "downstream reference follows source result")
    checkEqual(
        store.inlineCalculations(noteID: target).first?.result.display,
        "14500",
        "downstream calculation recomputes"
    )
    checkEqual(store.inlineCalculations(noteID: target).first?.id, targetCalculation.id, "target calculation id stable")

    // Putting a result into its own calculation line would be a direct
    // self-cycle and is rejected.
    let currentSource = try require(store.note(source), "current source")
    let currentAnchor = try require(currentSource.calculationAnchors.first, "current calculation anchor")
    check(
        store.insertInlineCalculationReference(
            targetNoteID: source,
            atViewIndex: currentAnchor.equalsUTF16Location,
            sourceNoteID: source,
            sourceCalculationID: sourceCalculation.id
        ) == nil,
        "self insertion into own calculation line rejected"
    )

    // Persist and reopen.
    store.saveNow()
    let reopened = try NoteStore(storageURL: store.storageURL)
    let reopenedTarget = try require(reopened.note(target), "reopened target")
    targetReference = try require(
        reopenedTarget.bodyRuns.compactMap { $0.reference }.first,
        "reopened calculation reference"
    )
    checkEqual(reopened.inlineValue(for: targetReference).display, "13500", "calculation reference persists")
    checkEqual(reopened.inlineCalculations(noteID: target).first?.result.display, "14500", "downstream calculation persists")
    checkEqual(
        reopened.note(source)?.calculationAnchors.first?.id,
        sourceCalculation.id,
        "calculation anchor persists"
    )

    // Deleting and undoing the source restores the value and downstream result.
    reopened.deleteNote(noteID: source)
    check(reopened.inlineValue(for: targetReference).isBroken, "deleted calculation source breaks reference")
    check(
        reopened.inlineCalculations(noteID: target).first?.result.error != nil,
        "downstream calculation errors when source is deleted"
    )
    check(reopened.undoDelete(), "undo delete calculation source")
    checkEqual(reopened.inlineValue(for: targetReference).display, "13500", "undo restores calculation reference")
    checkEqual(reopened.inlineCalculations(noteID: target).first?.result.display, "14500", "undo restores downstream calculation")

    // A calculation in the same note may reference an earlier line-end result.
    // Resolving that reference must inspect only its own line, otherwise the
    // recursive walk back into the note falsely sees the source as a cycle.
    let chained = reopened.createNote()
    reopened.setBodyText(noteID: chained, text: "本单 6000 + 4000 + 3000 =\n两单预算：")
    var chainedNote = try require(reopened.note(chained), "chained note")
    let chainedSource = try require(chainedNote.calculationAnchors.first, "chained source calculation")
    let chainedReferenceID = try require(
        reopened.insertInlineCalculationReference(
            targetNoteID: chained,
            atViewIndex: chainedNote.bodyViewLength,
            sourceNoteID: chained,
            sourceCalculationID: chainedSource.id
        ),
        "same-note result reference inserted"
    )
    chainedNote = try require(reopened.note(chained), "chained note after reference")
    check(
        reopened.updateBodyRuns(
            noteID: chained,
            runs: chainedNote.bodyRuns + [.literal(" × 2 =")]
        ),
        "same-note chained calculation appended"
    )
    chainedNote = try require(reopened.note(chained), "chained note after calculation")
    checkEqual(chainedNote.calculationAnchors.count, 2, "same-note chain has two calculations")
    let chainedReference = try require(
        chainedNote.bodyRuns.compactMap(\.reference).first {
            $0.id == chainedReferenceID
        },
        "same-note chained reference"
    )
    checkEqual(
        reopened.inlineValue(for: chainedReference).display,
        "13000",
        "same-note result reference resolves without false cycle"
    )
    checkEqual(
        reopened.inlineCalculations(noteID: chained).map(\.result.display),
        ["13000", "26000"],
        "same-note chained calculations evaluate in order"
    )

    // Two calculations referencing each other must surface a visible cycle.
    let cyclic = reopened.createNote()
    reopened.setBodyText(noteID: cyclic, text: "1 + 2 =\n3 + 4 =")
    var cyclicNote = try require(reopened.note(cyclic), "cyclic note")
    checkEqual(cyclicNote.calculationAnchors.count, 2, "two cyclic calculation anchors")
    let firstCalculation = cyclicNote.calculationAnchors[0]
    let secondCalculation = cyclicNote.calculationAnchors[1]
    _ = try require(
        reopened.insertInlineCalculationReference(
            targetNoteID: cyclic,
            atViewIndex: firstCalculation.equalsUTF16Location,
            sourceNoteID: cyclic,
            sourceCalculationID: secondCalculation.id
        ),
        "insert second calculation into first line"
    )
    cyclicNote = try require(reopened.note(cyclic), "cyclic note after first insertion")
    let secondAfterInsert = try require(
        cyclicNote.calculationAnchors.first { $0.id == secondCalculation.id },
        "second calculation id survives insertion"
    )
    _ = try require(
        reopened.insertInlineCalculationReference(
            targetNoteID: cyclic,
            atViewIndex: secondAfterInsert.equalsUTF16Location,
            sourceNoteID: cyclic,
            sourceCalculationID: firstCalculation.id
        ),
        "insert first calculation into second line"
    )
    let cyclicReference = try require(
        reopened.note(cyclic)?.bodyRuns.compactMap { $0.reference }.first {
            $0.sourceCalculationID == firstCalculation.id
        },
        "reference to cyclic calculation"
    )
    let cyclicValue = reopened.inlineValue(for: cyclicReference)
    check(cyclicValue.isBroken, "cycle marked broken")
    checkEqual(cyclicValue.display, "循环引用", "cycle visible on reference")
    let cyclicCalculations = reopened.inlineCalculations(noteID: cyclic)
    checkEqual(cyclicCalculations.count, 2, "cyclic calculations stay anchored")
    check(cyclicCalculations.allSatisfy { $0.result.error != nil }, "cyclic calculations report errors")
}

func checkSchema2CalculationMigration() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SmartStickySchema2-\(UUID().uuidString)", isDirectory: true)
    let url = dir.appendingPathComponent("state.json")
    let legacy = """
    {
      "schemaVersion": 2,
      "nextOrdinal": 2,
      "notes": [{
        "id": "33333333-3333-3333-3333-333333333333",
        "ordinal": 1,
        "kind": "desktop",
        "frame": {"x": 0, "y": 0, "width": 380, "height": 300},
        "colorIndex": 0,
        "lines": [],
        "createdAt": "2026-12-29T00:00:00Z",
        "bodyRuns": [{"kind": "text", "text": "2 + 3 ="}],
        "numberAnchors": []
      }]
    }
    """
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(legacy.utf8).write(to: url)
    let store = try NoteStore(storageURL: url)
    checkEqual(store.state.schemaVersion, 4, "schema 2 upgraded to 4")
    let note = try require(
        store.note(UUID(uuidString: "33333333-3333-3333-3333-333333333333")!),
        "schema 2 note"
    )
    let calculationID = try require(note.calculationAnchors.first?.id, "migrated calculation anchor")
    checkEqual(store.inlineCalculations(noteID: note.id).first?.result.display, "5", "schema 2 calculation evaluates")
    store.saveNow()
    let reopened = try NoteStore(storageURL: url)
    checkEqual(
        reopened.note(note.id)?.calculationAnchors.first?.id,
        calculationID,
        "migrated calculation anchor persists"
    )
}

func checkInlineAIExpressionValidator() throws {
    let note = "预算：12,846 + 4900 + 800 + 3500 + 6000 + 1000 ="
    check(
        InlineAIExpressionValidator.validate(
            expression: "12846 + 4900 + 800 + 3500 + 6000 + 1000",
            sourceText: note
        ) == nil,
        "expression using existing numbers accepted"
    )
    check(
        InlineAIExpressionValidator.validate(
            expression: "12,846 + 4900 + 800 + 3500 + 6000 + 1000",
            sourceText: note
        ) == nil,
        "grouped numbers returned by AI are normalized before validation"
    )
    check(
        InlineAIExpressionValidator.validate(expression: "29046", sourceText: note) != nil,
        "bare final constant rejected"
    )
    check(
        InlineAIExpressionValidator.validate(expression: "29046 + 1", sourceText: note) != nil,
        "invented numeric literal rejected"
    )
    check(
        InlineAIExpressionValidator.validate(expression: "29046 = 29046", sourceText: note) != nil,
        "equality/final answer rejected"
    )
    check(
        InlineAIExpressionValidator.validate(expression: "sum(@样本量)", sourceText: note) != nil,
        "column reference rejected in inline mode"
    )
    check(
        InlineAIExpressionValidator.validate(expression: "$1 + 1", sourceText: note) != nil,
        "legacy line reference rejected in inline mode"
    )
    check(
        InlineAIExpressionValidator.validate(expression: "unknown(12846)", sourceText: note) != nil,
        "unsupported inline function rejected"
    )
    check(
        InlineAIExpressionValidator.validate(expression: "round(12846 / 4900)", sourceText: note) == nil,
        "allowed function using existing numbers accepted"
    )
    let componentNote = """
    项目A 12000
    项目B 345
    项目C 678
    项目D 901
    项目E 23
    项目F 456
    @AI汇总计算上面的数字
    """
    check(
        InlineAIExpressionValidator.validate(
            expression: "sum(12000,345,678,901,23,456)",
            sourceText: componentNote
        ) == nil,
        "unspaced AI function arguments keep their comma separators"
    )
    check(
        InlineAIExpressionValidator.validate(
            expression: "sum(345,678,901,23,456)",
            sourceText: componentNote
        ) == nil,
        "three-digit leading function arguments are not collapsed as grouping"
    )
    check(
        InlineAIExpressionValidator.validate(
            expression: "sum(12000,345,678,901,23,457)",
            sourceText: componentNote
        ) != nil,
        "invented argument still rejected after comma normalization"
    )
    let percentSource = "预算下降 18.5%，原价 12846 元。"
    check(
        InlineAIExpressionValidator.validate(
            expression: "12846 * 0.185",
            sourceText: percentSource
        ) == nil,
        "percentage conversion uses a source-derived decimal"
    )
    let store = try makeStore()
    checkEqual(
        store.evaluateInlineExpression("12846 + 4900 + 800 + 3500 + 6000 + 1000").display,
        "29046",
        "validated expression evaluates locally"
    )
    checkEqual(
        store.evaluateInlineExpression(
            InlineCalculationDetector.normalizeExpressionForEvaluation(
                "12,846 + 4900 + 800 + 3500 + 6000 + 1000"
            )
        ).display,
        "29046",
        "grouped AI expression evaluates after normalization"
    )
    check(
        InlineAIAnswerValidator.validate("预算主要集中在车架和套件；仅凭清单无法判断实际性价比。") == nil,
        "short qualitative answer accepted"
    )
    check(InlineAIAnswerValidator.validate("   \n ") != nil, "empty AI answer rejected")
    check(InlineAIAnswerValidator.validate("```swift\nprint(1)\n```") != nil, "code block answer rejected")
    check(
        InlineAIAnswerValidator.validate(String(repeating: "很长的回答", count: 400)) != nil,
        "oversized AI answer rejected"
    )
}

func checkAIInlineClientWithMockServer() throws {
    defer { MockURLProtocol.handler = nil }
    let config = AIConfiguration(
        baseURL: "https://mock.local/v1",
        model: "mock-model",
        apiKey: "sk-test-secret"
    )
    let sessionConfiguration = URLSessionConfiguration.ephemeral
    sessionConfiguration.protocolClasses = [MockURLProtocol.self]
    let client = AIClient(
        configuration: config,
        session: URLSession(configuration: sessionConfiguration)
    )
    let request = AIInlineRequest(
        instruction: "把预算里的数字加起来",
        noteText: "预算：12,846 + 4900 + 800 + 3500 + 6000 + 1000 ="
    )
    MockURLProtocol.handler = { request in
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                collected.append(buffer, count: count)
            }
            bodyData = collected
        }
        let body = try JSONSerialization.jsonObject(with: bodyData ?? Data()) as? [String: Any]
        let messages = body?["messages"] as? [[String: String]] ?? []
        let system = messages.first { $0["role"] == "system" }?["content"] ?? ""
        check(system.contains("句内助手"), "inline system prompt used")
        let user = messages.first { $0["role"] == "user" }?["content"] ?? ""
        check(
            user.contains("把预算里的数字加起来") || user.contains("性价比如何"),
            "inline instruction sent"
        )
        let content: String
        if user.contains("性价比如何") {
            content = "{\"kind\":\"answer\",\"answer\":\"清单里的预算主要集中在车架和套件；仅凭这份清单无法客观判断实际性能和市场性价比，还需要性能数据或同价位对比。\"}"
        } else {
            check(user.contains("12,846 + 4900"), "note context sent")
            content = "{\"kind\":\"formula\",\"expression\":\"12,846 + 4900 + 800 + 3500 + 6000 + 1000\"}"
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["content": content]]]
        ])
        let response = try require(
            HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            ),
            "inline mock response"
        )
        return (response, data)
    }
    switch runAsync({ try await client.translateInline(request) }) {
    case .success(let plan):
        if case .formula(let expression) = plan {
            checkEqual(
                expression,
                "12,846 + 4900 + 800 + 3500 + 6000 + 1000",
                "inline calculation request returns only a formula"
            )
        } else {
            check(false, "calculation request should return formula mode")
        }
    case .failure(let error):
        check(false, "inline AI client request failed: \(error.localizedDescription)")
    }
    let opinionRequest = AIInlineRequest(
        instruction: "我上面的搭配性价比如何",
        noteText: "总价 12000 元\n升级件 4900 元\n运费 600 元"
    )
    switch runAsync({ try await client.translateInline(opinionRequest) }) {
    case .success(let plan):
        if case .answer(let answer) = plan {
            check(answer.contains("性价比"), "subjective request returns AI prose answer")
            check(InlineAIAnswerValidator.validate(answer) == nil, "mock answer passes prose validator")
        } else {
            check(false, "subjective request should return answer mode")
        }
    case .failure(let error):
        check(false, "inline AI answer request failed: \(error.localizedDescription)")
    }
}

func checkAIGuidedConfigurationPersistence() throws {
    let suiteName = "SmartStickyChecks.AI.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suiteName), "isolated defaults")
    let service = "com.ethanzou.smartsticky.checks.\(UUID().uuidString)"
    defer {
        defaults.removePersistentDomain(forName: suiteName)
        for account in [AIConfiguration.keychainAccount, AIConfiguration.legacyKeychainAccount] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(query as CFDictionary)
        }
    }

    // Reproduce the exact upgrade shape: an item created by the old build
    // under the legacy account name, plus the common wrong web-chat fields.
    let legacyData = Data("sk-legacy-only".utf8)
    let legacyAdd: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: AIConfiguration.legacyKeychainAccount,
        kSecValueData as String: legacyData
    ]
    check(SecItemAdd(legacyAdd as CFDictionary, nil) == errSecSuccess, "legacy key seeded in isolated keychain")
    defaults.set("https://chat.deepseek.com/", forKey: AIConfiguration.baseURLDefaultsKey)
    defaults.set("ds flash 4.1", forKey: AIConfiguration.modelDefaultsKey)

    let metadataBefore = AIConfiguration.loadWithoutReadingKey(
        userDefaults: defaults,
        keychainService: service
    )
    checkEqual(metadataBefore.apiKey, "stored-in-keychain", "metadata never exposes real key")
    check(!metadataBefore.isConfigured, "web-chat URL is not a valid API configuration")

    check(AIConfiguration.migrateLegacyMisconfigurationIfNeeded(userDefaults: defaults), "legacy config migrated")
    checkEqual(defaults.string(forKey: AIConfiguration.baseURLDefaultsKey), "https://api.deepseek.com/v1", "migrated endpoint")
    checkEqual(defaults.string(forKey: AIConfiguration.modelDefaultsKey), "deepseek-chat", "migrated model")
    check(defaults.bool(forKey: AIConfiguration.legacyMigrationNoticeDefaultsKey), "migration notice queued")

    // Saving the guided preset with an empty field keeps the legacy key.
    let corrected = AIConfiguration(
        baseURL: AIProviderPreset.deepSeek.baseURL,
        model: AIProviderPreset.deepSeek.model,
        apiKey: ""
    )
    let stillStored = try corrected.save(
        userDefaults: defaults,
        keychainService: service,
        preserveExistingKeyIfEmpty: true
    )
    check(stillStored, "existing key preserved when saving corrected preset")
    let loadedLegacy = AIConfiguration.load(userDefaults: defaults, keychainService: service)
    checkEqual(loadedLegacy.apiKey, "sk-legacy-only", "legacy key still readable")
    check(loadedLegacy.isConfigured, "corrected preset plus preserved legacy key is usable")

    // This is the user's failing path: a new key is pasted while the old
    // keychain item still exists. New saves use a fresh account name, so the
    // operation must succeed instead of returning errSecDuplicateItem.
    let replacement = AIConfiguration(
        baseURL: AIProviderPreset.deepSeek.baseURL,
        model: AIProviderPreset.deepSeek.model,
        apiKey: "sk-checks-new"
    )
    let savedReplacement = try replacement.save(
        userDefaults: defaults,
        keychainService: service,
        preserveExistingKeyIfEmpty: true
    )
    check(savedReplacement, "replacement key saved while legacy item remains")
    let loadedReplacement = AIConfiguration.load(userDefaults: defaults, keychainService: service)
    checkEqual(loadedReplacement.apiKey, "sk-checks-new", "replacement key takes precedence")
    checkEqual(
        KeychainStoreProbe.hasItem(service: service, account: AIConfiguration.legacyKeychainAccount),
        true,
        "legacy item was left untouched"
    )

    // Saving again updates the v2 item in place. The old delete-then-add
    // implementation could surface -25299 here as well.
    let replacement2 = AIConfiguration(
        baseURL: AIProviderPreset.deepSeek.baseURL,
        model: AIProviderPreset.deepSeek.model,
        apiKey: "sk-checks-newer"
    )
    let updated = try replacement2.save(
        userDefaults: defaults,
        keychainService: service,
        preserveExistingKeyIfEmpty: true
    )
    check(updated, "existing v2 key updated")
    let loadedUpdated = AIConfiguration.load(userDefaults: defaults, keychainService: service)
    checkEqual(loadedUpdated.apiKey, "sk-checks-newer", "updated key replaces the previous value")

    _ = try AIConfiguration().save(
        userDefaults: defaults,
        keychainService: service,
        preserveExistingKeyIfEmpty: false
    )
    let metadataAfter = AIConfiguration.loadWithoutReadingKey(
        userDefaults: defaults,
        keychainService: service
    )
    check(metadataAfter.apiKey.isEmpty, "explicit clear removes key")
    check(
        KeychainStoreProbe.hasItem(service: service, account: AIConfiguration.legacyKeychainAccount),
        "clear leaves protected legacy item untouched"
    )
}

private enum KeychainStoreProbe {
    static func hasItem(service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }
}

suite("Inline numbers — prose scanner") { checkInlineNumberScanner() }
suite("Inline values — same-note drag, edit and breakage") { try checkInlineReferenceBasics() }
suite("Inline values — cross-note, propagation, persistence and undo") { try checkInlineCrossNoteAndPersistence() }
suite("Inline values — schema 1 migration") { try checkLegacyStateMigration() }
suite("Inline calculations — line-ending equals") { try checkInlineCalculations() }
suite("Inline calculations — results as live reference sources") { try checkCalculationResultReferences() }
suite("Inline calculations — schema 2 anchor migration") { try checkSchema2CalculationMigration() }
suite("Inline AI — formula-only safety validation") { try checkInlineAIExpressionValidator() }
suite("Inline AI — mock translation request") { try checkAIInlineClientWithMockServer() }
suite("AI — guided provider presets") { checkAIProviderPresets() }
suite("AI — guided config migration and preserved key") { try checkAIGuidedConfigurationPersistence() }

print("")
print("Suites: \(totalSuites - failedSuites)/\(totalSuites) passed, checks: \(totalChecks - failedChecks)/\(totalChecks) passed")
exit(failedChecks == 0 ? 0 : 1)

final class ResultBox<T> {
    var value: Result<T, Error>?
}

func runAsync<T>(_ operation: @escaping () async throws -> T) -> Result<T, Error> {
    let semaphore = DispatchSemaphore(value: 0)
    let box = ResultBox<T>()
    Task.detached {
        do {
            box.value = .success(try await operation())
        } catch {
            box.value = .failure(error)
        }
        semaphore.signal()
    }
    if semaphore.wait(timeout: .now() + 15) == .timedOut {
        return .failure(CheckFailure(message: "async check timed out"))
    }
    return box.value ?? .failure(CheckFailure(message: "async check produced no result"))
}

final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

func checkInlineNumberScanner() {
    let text = "本周卖了 1,200 台，增长 13.5%，预计 2.5万。编号 A1200，日期 2026-12-29。"
    let tokens = InlineNumberScanner.scan(text)
    checkEqual(tokens.map(\.rawText), ["1,200", "13.5%", "2.5万", "2026", "12", "29"], "prose numbers")
    let nsText = text as NSString
    for token in tokens {
        checkEqual(
            nsText.substring(with: NSRange(location: token.utf16Location, length: token.utf16Length)),
            token.rawText,
            "token range matches raw text"
        )
    }
    check(!tokens.contains { $0.rawText == "1200" && $0.utf16Location > 0 }, "identifier suffix is not a prose number")
    checkEqual(InlineNumberScanner.scan("没有数字，只有文字。").count, 0, "plain prose")
    checkEqual(InlineNumberScanner.scan("温度 -3.5℃，增长 +8%。").map(\.rawText), ["-3.5", "+8%"], "signed numbers")
}

func checkInlineReferenceBasics() throws {
    let store = try makeStore()
    let noteID = store.createNote()
    check(store.setBodyText(noteID: noteID, text: "今天卖出 1200 件，利润 156 元。合计为 "), "body update")
    var note = try require(store.note(noteID), "freeform note")
    checkEqual(note.numberAnchors.map(\.rawText), ["1200", "156"], "body anchors")
    let firstID = try require(note.numberAnchors.first?.id, "first anchor")
    check(note.hasBodyContent, "body has content")
    checkEqual(note.plainBodyText, "今天卖出 1200 件，利润 156 元。合计为 ", "plain body")

    let insertionIndex = note.bodyViewLength
    let refID = try require(
        store.insertInlineReference(
            targetNoteID: noteID,
            atViewIndex: insertionIndex,
            sourceNoteID: noteID,
            sourceAnchorID: firstID
        ),
        "insert inline reference"
    )
    note = try require(store.note(noteID), "note after reference")
    let reference = try require(note.bodyRuns.compactMap(\.reference).first, "reference run")
    checkEqual(reference.id, refID, "reference id")
    checkEqual(store.inlineValue(for: reference).display, "1200", "initial live value")
    check(note.bodyRuns.contains { $0.kind == .reference }, "body holds reference run")
    checkEqual(note.bodyViewLength, insertionIndex + 1, "reference occupies one UTF-16 unit")

    // Editing the digits updates anchors in place and keeps the downstream value live.
    store.updateBodyRuns(
        noteID: noteID,
        runs: [.literal("今天卖出 1500 件，利润 156 元。合计为 "), .link(reference)]
    )
    note = try require(store.note(noteID), "edited source")
    checkEqual(note.numberAnchors.first?.id, firstID, "anchor id survives digit edit")
    let updated = try require(note.bodyRuns.compactMap(\.reference).first, "edited reference")
    checkEqual(store.inlineValue(for: updated).display, "1500", "same-note live value")

    // Typing a new number before the source must not steal or invalidate its id.
    store.updateBodyRuns(
        noteID: noteID,
        runs: [.literal("计划 30，今天卖出 1500 件，利润 156 元。合计为 "), .link(reference)]
    )
    note = try require(store.note(noteID), "prefixed source")
    checkEqual(note.numberAnchors.map(\.rawText), ["30", "1500", "156"], "new number before source")
    let moved = try require(note.numberAnchors.first { $0.id == firstID }, "same source id after shift")
    checkEqual(moved.rawText, "1500", "source id attached to right number")
    let afterPrefix = try require(note.bodyRuns.compactMap(\.reference).first, "reference after source shift")
    checkEqual(store.inlineValue(for: afterPrefix).display, "1500", "value survives source shift")

    // Dropping onto the middle of one's own number is rejected.
    check(
        store.insertInlineReference(
            targetNoteID: noteID,
            atViewIndex: moved.utf16Location + 1,
            sourceNoteID: noteID,
            sourceAnchorID: moved.id
        ) == nil,
        "self insertion inside numeric token rejected"
    )
    // A deleted number breaks the reference instead of showing a stale value.
    store.updateBodyRuns(
        noteID: noteID,
        runs: [.literal("计划 30，今天卖出了很多件，利润 156 元。合计为 "), .link(reference)]
    )
    let broken = try require(store.note(noteID)?.bodyRuns.compactMap(\.reference).first, "broken ref")
    check(store.inlineValue(for: broken).isBroken, "deleted numeric source is broken")
}

func checkInlineCrossNoteAndPersistence() throws {
    let store = try makeStore()
    let sourceID = store.createNote()
    let targetID = store.createNote()
    store.setBodyText(noteID: sourceID, text: "样本量 1200，转化率 13.5%。")
    store.setBodyText(noteID: targetID, text: "预计收入 ")
    let sourceAnchor = try require(store.note(sourceID)?.numberAnchors.first, "source anchor")
    let refID = try require(
        store.insertInlineReference(
            targetNoteID: targetID,
            atViewIndex: try require(store.note(targetID), "target note").bodyViewLength,
            sourceNoteID: sourceID,
            sourceAnchorID: sourceAnchor.id
        ),
        "cross note insertion"
    )
    var target = try require(store.note(targetID), "target note")
    var reference = try require(target.bodyRuns.compactMap(\.reference).first, "target reference")
    checkEqual(reference.id, refID, "cross-note ref id")
    checkEqual(store.inlineValue(for: reference).display, "1200", "cross-note value")
    checkEqual(store.inlineValue(for: reference).sourceNoteName, "便签 1", "source name")
    checkEqual(target.plainBodyText, "预计收入 ", "reference is not plain text")
    checkEqual(target.bodyViewLength, 6, "target view length")

    store.saveNow()
    let reopened = try NoteStore(storageURL: store.storageURL)
    target = try require(reopened.note(targetID), "target after reopen")
    reference = try require(target.bodyRuns.compactMap(\.reference).first, "persisted reference")
    checkEqual(reopened.inlineValue(for: reference).display, "1200", "value after reopen")
    checkEqual(reopened.note(sourceID)?.numberAnchors.first?.id, sourceAnchor.id, "anchor id after reopen")

    reopened.setBodyText(noteID: sourceID, text: "样本量 1500，转化率 13.5%。")
    checkEqual(reopened.inlineValue(for: reference).display, "1500", "cross-note propagation")

    reopened.deleteNote(noteID: sourceID)
    check(reopened.inlineValue(for: reference).isBroken, "deleted source note breaks reference")
    check(reopened.undoDelete(), "undo deleted source")
    checkEqual(reopened.inlineValue(for: reference).display, "1500", "undo restores reference")

    // Insert another reference before the first one: existing live values remain mapped.
    let second = try require(reopened.note(sourceID)?.numberAnchors.last, "second source anchor")
    _ = try require(
        reopened.insertInlineReference(
            targetNoteID: targetID,
            atViewIndex: 0,
            sourceNoteID: sourceID,
            sourceAnchorID: second.id
        ),
        "insert before existing reference"
    )
    target = try require(reopened.note(targetID), "target after second ref")
    checkEqual(target.plainBodyText, "预计收入 ", "plain text after refs")
    let values = target.bodyRuns.compactMap(\.reference).map { reopened.inlineValue(for: $0).display }
    checkEqual(values, ["13.5%", "1500"], "two inline live values in order")
}

func checkLegacyStateMigration() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SmartStickyLegacy-\(UUID().uuidString)", isDirectory: true)
    let url = dir.appendingPathComponent("state.json")
    let legacy = """
    {
      "schemaVersion": 1,
      "nextOrdinal": 2,
      "notes": [{
        "id": "11111111-1111-1111-1111-111111111111",
        "ordinal": 1,
        "kind": "desktop",
        "frame": {"x": 0, "y": 0, "width": 380, "height": 260},
        "colorIndex": 0,
        "lines": [{"id": "22222222-2222-2222-2222-222222222222", "expression": "销量 1200 台", "refs": []}],
        "createdAt": "2026-12-29T00:00:00Z"
      }]
    }
    """
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(legacy.utf8).write(to: url)
    let store = try NoteStore(storageURL: url)
    checkEqual(store.state.schemaVersion, 4, "schema upgraded")
    let legacyID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    let noteID = try require(store.note(legacyID), "legacy note").id
    let note = try require(store.note(noteID), "migrated note")
    checkEqual(note.isPinned, false, "legacy notes start unpinned")
    checkEqual(note.plainBodyText, "销量 1200 台", "legacy expression becomes prose")
    checkEqual(note.numberAnchors.map { $0.rawText }, ["1200"], "legacy body numbers recognized")
    let anchorID = try require(note.numberAnchors.first?.id, "migrated anchor")
    store.saveNow()
    let reopened = try NoteStore(storageURL: url)
    checkEqual(reopened.note(noteID)?.numberAnchors.first?.id, anchorID, "migrated anchor id persisted")
}

func checkAIProviderPresets() {
    let deepSeek = AIProviderPreset.deepSeek
    checkEqual(deepSeek.baseURL, "https://api.deepseek.com/v1", "DeepSeek base URL preset")
    checkEqual(deepSeek.model, "deepseek-chat", "DeepSeek model preset")
    let config = AIConfiguration(
        baseURL: deepSeek.baseURL,
        model: deepSeek.model,
        apiKey: "sk-example"
    )
    check(config.isConfigured, "preset plus key is configured")
    checkEqual(AIProviderPreset.detect(baseURL: deepSeek.baseURL), .deepSeek, "detect DeepSeek")
    let custom = AIProviderPreset.detect(baseURL: "http://127.0.0.1:18765/v1")
    checkEqual(custom, .custom, "unknown endpoint is custom")
}
