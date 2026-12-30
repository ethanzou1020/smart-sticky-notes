import Foundation
import CoreXLSX

public struct ExcelFileSnapshot {
    public let fileName: String
    public let filePath: String
    public let sheetName: String
    public let range: String
    public let table: TableData

    public init(fileName: String, filePath: String, sheetName: String, range: String, table: TableData) {
        self.fileName = fileName
        self.filePath = filePath
        self.sheetName = sheetName
        self.range = range
        self.table = table
    }
}

public enum ExcelFileReaderError: Error, LocalizedError {
    case unreadable(String)
    case noSheets
    case sheetNotFound(String)
    case emptySheet
    case invalidRange(String)
    case tooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let message): return "无法读取这个 xlsx 文件：\(message)"
        case .noSheets: return "这个工作簿里没有可读取的工作表"
        case .sheetNotFound(let name): return "找不到工作表「\(name)」"
        case .emptySheet: return "这张工作表是空的"
        case .invalidRange(let value): return "区域写法无效：\(value)（示例：A1:F200）"
        case .tooLarge(let count): return "所选区域有 \(count) 个单元格，超过当前上限 \(ExcelFileReader.maxCells)"
        }
    }
}

/// Read-only xlsx support backed by CoreXLSX. Formula cells use the value saved
/// in the file by Excel; this reader never writes to or recalculates the file.
public enum ExcelFileReader {
    public static let maxCells = 100_000

    public static func sheetNames(at url: URL) throws -> [String] {
        let file = try open(url)
        return try worksheets(in: file).map(\.name)
    }

    public static func read(
        url: URL,
        sheetName: String? = nil,
        range: String? = nil,
        capturedAt: Date = Date()
    ) throws -> ExcelFileSnapshot {
        let file = try open(url)
        let sheets = try worksheets(in: file)
        guard !sheets.isEmpty else { throw ExcelFileReaderError.noSheets }

        let chosen: (name: String, path: String)
        if let sheetName, !sheetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needle = sheetName.trimmingCharacters(in: .whitespacesAndNewlines)
            if let match = sheets.first(where: { $0.name == needle })
                ?? sheets.first(where: { $0.name.caseInsensitiveCompare(needle) == .orderedSame }) {
                chosen = match
            } else {
                throw ExcelFileReaderError.sheetNotFound(needle)
            }
        } else {
            chosen = sheets[0]
        }

        let worksheet: Worksheet
        do {
            worksheet = try file.parseWorksheet(at: chosen.path)
        } catch {
            throw ExcelFileReaderError.unreadable(error.localizedDescription)
        }

        var grid: [Int: [Int: Cell]] = [:]
        var minRow = Int.max
        var maxRow = 0
        var minColumn = Int.max
        var maxColumn = 0

        for row in worksheet.data?.rows ?? [] {
            let rowIndex = Int(row.reference)
            for cell in row.cells {
                guard let columnIndex = CellRange.columnIndex(cell.reference.column.value) else { continue }
                let cellRow = Int(cell.reference.row)
                guard cellRow > 0 else { continue }
                grid[cellRow, default: [:]][columnIndex] = cell
                minRow = min(minRow, cellRow)
                maxRow = max(maxRow, cellRow)
                minColumn = min(minColumn, columnIndex)
                maxColumn = max(maxColumn, columnIndex)
                _ = rowIndex
            }
        }

        guard maxRow > 0, maxColumn > 0 else { throw ExcelFileReaderError.emptySheet }

        let target: CellRange
        if let range, !range.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = CellRange(a1: range) else {
                throw ExcelFileReaderError.invalidRange(range)
            }
            target = parsed
        } else {
            guard let parsed = CellRange(
                a1: "\(CellRange.columnName(minColumn))\(minRow):\(CellRange.columnName(maxColumn))\(maxRow)"
            ) else {
                throw ExcelFileReaderError.invalidRange("\(CellRange.columnName(minColumn))\(minRow):\(CellRange.columnName(maxColumn))\(maxRow)")
            }
            target = parsed
        }

        guard target.cellCount <= maxCells else {
            throw ExcelFileReaderError.tooLarge(target.cellCount)
        }

        let sharedStrings = try? file.parseSharedStrings()
        var matrix: [[TableCell]] = []
        matrix.reserveCapacity(target.rowCount)
        for row in target.startRow...target.endRow {
            var values: [TableCell] = []
            values.reserveCapacity(target.columnCount)
            for column in target.startColumn...target.endColumn {
                if let cell = grid[row]?[column] {
                    values.append(tableCell(from: cell, sharedStrings: sharedStrings))
                } else {
                    values.append(.empty)
                }
            }
            matrix.append(values)
        }

        guard let table = TypedTableBuilder.table(from: matrix, capturedAt: capturedAt) else {
            throw ExcelFileReaderError.emptySheet
        }
        return ExcelFileSnapshot(
            fileName: url.lastPathComponent,
            filePath: url.path,
            sheetName: chosen.name,
            range: target.a1,
            table: table
        )
    }

    private static func open(_ url: URL) throws -> XLSXFile {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ExcelFileReaderError.unreadable("文件不存在")
        }
        guard let file = XLSXFile(filepath: url.path) else {
            throw ExcelFileReaderError.unreadable("不是有效的 .xlsx 文件")
        }
        return file
    }

    private static func worksheets(in file: XLSXFile) throws -> [(name: String, path: String)] {
        do {
            let workbooks = try file.parseWorkbooks()
            guard let workbook = workbooks.first else {
                throw ExcelFileReaderError.noSheets
            }
            let paths = try file.parseWorksheetPathsAndNames(workbook: workbook)
            return paths.enumerated().map { index, item in
                (name: item.name ?? "Sheet\(index + 1)", path: item.path)
            }
        } catch let error as ExcelFileReaderError {
            throw error
        } catch {
            throw ExcelFileReaderError.unreadable(error.localizedDescription)
        }
    }

    private static func tableCell(from cell: Cell, sharedStrings: SharedStrings?) -> TableCell {
        func text(_ value: String?) -> TableCell {
            guard let value, !value.isEmpty else { return .empty }
            return .text(value)
        }

        switch cell.type {
        case .sharedString:
            if let sharedStrings {
                return text(cell.stringValue(sharedStrings))
            }
            return text(cell.value)
        case .inlineStr:
            return text(cell.inlineString?.text ?? cell.value)
        case .string, .date, .error:
            return text(cell.value)
        case .bool:
            switch cell.value {
            case "1": return .text("TRUE")
            case "0": return .text("FALSE")
            default: return text(cell.value)
            }
        case .number, .none:
            if let raw = cell.value, let value = Double(raw), value.isFinite {
                return .number(value)
            }
            return text(cell.value)
        }
    }
}
