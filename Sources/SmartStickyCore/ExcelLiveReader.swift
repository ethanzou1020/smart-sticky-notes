import Foundation
import AppKit
import Carbon

public struct ExcelLiveSelection {
    public let workbookName: String
    public let sheetName: String
    public let range: String
    public let table: TableData

    public init(workbookName: String, sheetName: String, range: String, table: TableData) {
        self.workbookName = workbookName
        self.sheetName = sheetName
        self.range = range
        self.table = table
    }
}

public enum ExcelLiveReaderError: Error, LocalizedError {
    case notRunning
    case script(String)
    case missingWorkbook(String)
    case missingSheet(String)
    case invalidSelection(String)
    case noData

    public var errorDescription: String? {
        switch self {
        case .notRunning: return "Microsoft Excel 没有运行"
        case .script(let message): return "Excel 自动化失败：\(message)"
        case .missingWorkbook(let name): return "Excel 里没有打开工作簿「\(name)」"
        case .missingSheet(let name): return "工作簿里没有工作表「\(name)」"
        case .invalidSelection(let message): return message
        case .noData: return "没有读到可用的表格数据"
        }
    }
}

/// Pure conversion from AppleEvent values returned by Microsoft Excel into the
/// app's typed table cells. Kept separate so it can be verified without running
/// Excel.
public enum ExcelLiveValueParser {
    public static func flatten(_ descriptor: NSAppleEventDescriptor) -> [TableCell] {
        if descriptor.descriptorType == typeAEList {
            var result: [TableCell] = []
            let count = descriptor.numberOfItems
            if count > 0 {
                for index in 1...count {
                    if let item = descriptor.atIndex(index) {
                        result.append(contentsOf: flatten(item))
                    }
                }
            }
            return result
        }
        switch descriptor.descriptorType {
        case typeNull:
            return [.empty]
        case typeUnicodeText, typeUTF8Text:
            guard let value = descriptor.stringValue, !value.isEmpty else { return [.empty] }
            return [.text(value)]
        case typeIEEE64BitFloatingPoint:
            return [.number(descriptor.doubleValue)]
        case typeIEEE32BitFloatingPoint:
            return [.number(descriptor.doubleValue)]
        case typeSInt32:
            return [.number(Double(descriptor.int32Value))]
        case typeBoolean:
            return [.text(descriptor.booleanValue ? "TRUE" : "FALSE")]
        case typeTrue:
            return [.text("TRUE")]
        case typeFalse:
            return [.text("FALSE")]
        default:
            if let value = descriptor.stringValue {
                return value.isEmpty ? [.empty] : [.text(value)]
            }
            return [.empty]
        }
    }

    public static func table(
        fromFlat cells: [TableCell],
        range: CellRange,
        capturedAt: Date = Date()
    ) -> TableData? {
        guard range.cellCount <= ExcelFileReader.maxCells else { return nil }
        guard !cells.isEmpty else { return nil }
        var padded = cells
        if padded.count < range.cellCount {
            padded.append(contentsOf: Array(repeating: .empty, count: range.cellCount - padded.count))
        } else if padded.count > range.cellCount {
            // A multi-area selection returns an address that does not fit a
            // single rectangle; refusing is safer than silently mixing cells.
            return nil
        }
        var rows: [[TableCell]] = []
        rows.reserveCapacity(range.rowCount)
        for row in 0..<range.rowCount {
            let start = row * range.columnCount
            rows.append(Array(padded[start..<(start + range.columnCount)]))
        }
        return TypedTableBuilder.table(from: rows, capturedAt: capturedAt)
    }

    public static func table(
        from descriptor: NSAppleEventDescriptor,
        range: CellRange,
        capturedAt: Date = Date()
    ) -> TableData? {
        table(fromFlat: flatten(descriptor), range: range, capturedAt: capturedAt)
    }
}

/// Reads the active selection or a bound range from Microsoft Excel via
/// AppleScript. It is read-only: it never sets cell values or selection.
public enum ExcelLiveReader {
    public static var isExcelRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.Excel").isEmpty
    }

    public static func captureSelection(capturedAt: Date = Date()) throws -> ExcelLiveSelection {
        guard isExcelRunning else { throw ExcelLiveReaderError.notRunning }
        let script = """
        tell application "Microsoft Excel"
            set wbName to name of active workbook
            set wsName to name of active sheet
            set addr to get address of selection
            set vals to value of selection
            return {wbName, wsName, addr, vals}
        end tell
        """
        let result = try runAppleScript(script)
        guard result.numberOfItems >= 4,
              let workbookName = result.atIndex(1)?.stringValue,
              let sheetName = result.atIndex(2)?.stringValue,
              let rawAddress = result.atIndex(3)?.stringValue,
              let valueDescriptor = result.atIndex(4) else {
            throw ExcelLiveReaderError.invalidSelection("Excel 返回的选区信息不完整")
        }
        let address = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = CellRange(a1: address) else {
            throw ExcelLiveReaderError.invalidSelection("请只选择一个连续的矩形区域（当前地址：\(address)）")
        }
        guard let table = ExcelLiveValueParser.table(
            from: valueDescriptor,
            range: range,
            capturedAt: capturedAt
        ) else {
            throw ExcelLiveReaderError.noData
        }
        return ExcelLiveSelection(
            workbookName: workbookName,
            sheetName: sheetName,
            range: range.a1,
            table: table
        )
    }

    public static func read(
        workbookName: String,
        sheetName: String,
        range: String,
        capturedAt: Date = Date()
    ) throws -> TableData {
        guard isExcelRunning else { throw ExcelLiveReaderError.notRunning }
        guard let cellRange = CellRange(a1: range) else {
            throw ExcelLiveReaderError.invalidSelection("绑定区域无效：\(range)")
        }
        let escapedWorkbook = escapeAppleScript(workbookName)
        let escapedSheet = escapeAppleScript(sheetName)
        let normalizedRange = cellRange.a1

        let script = """
        tell application "Microsoft Excel"
            set targetWorkbook to missing value
            repeat with candidate in workbooks
                if name of candidate is "\(escapedWorkbook)" then
                    set targetWorkbook to candidate
                    exit repeat
                end if
            end repeat
            if targetWorkbook is missing value then error "SmartSticky:missingWorkbook"
            set targetSheet to missing value
            repeat with candidate in worksheets of targetWorkbook
                if name of candidate is "\(escapedSheet)" then
                    set targetSheet to candidate
                    exit repeat
                end if
            end repeat
            if targetSheet is missing value then error "SmartSticky:missingSheet"
            return value of range "\(normalizedRange)" of targetSheet
        end tell
        """
        do {
            let result = try runAppleScript(script)
            guard let table = ExcelLiveValueParser.table(
                from: result,
                range: cellRange,
                capturedAt: capturedAt
            ) else {
                throw ExcelLiveReaderError.noData
            }
            return table
        } catch let error as ExcelLiveReaderError {
            throw error
        } catch {
            let message = error.localizedDescription
            if message.contains("missingWorkbook") || message.contains("SmartSticky:missingWorkbook") {
                throw ExcelLiveReaderError.missingWorkbook(workbookName)
            }
            if message.contains("missingSheet") || message.contains("SmartSticky:missingSheet") {
                throw ExcelLiveReaderError.missingSheet(sheetName)
            }
            throw ExcelLiveReaderError.script(message)
        }
    }

    // MARK: - AppleScript execution

    private static func runAppleScript(_ source: String) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: source) else {
            throw ExcelLiveReaderError.script("无法编译 AppleScript")
        }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = (errorInfo[NSAppleScript.errorMessage] as? String)
                ?? (errorInfo[NSAppleScript.errorBriefMessage] as? String)
                ?? "未知 AppleScript 错误"
            throw ExcelLiveReaderError.script(message)
        }
        return result
    }

    private static func escapeAppleScript(_ input: String) -> String {
        input
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

}
