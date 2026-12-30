import Foundation

public enum TableCell: Codable, Equatable, Sendable {
    case number(Double)
    case text(String)
    case empty
}

public struct TableData: Codable, Equatable, Sendable {
    public var headers: [String]
    public var rows: [[TableCell]]
    public var capturedAt: Date

    public init(headers: [String], rows: [[TableCell]], capturedAt: Date = Date()) {
        self.headers = headers
        self.rows = rows
        self.capturedAt = capturedAt
    }

    public var rowCount: Int { rows.count }
    public var columnCount: Int { headers.count }

    public func hasSameContent(as other: TableData) -> Bool {
        headers == other.headers && rows == other.rows
    }

    public func columnValues(at index: Int) -> [TableCell] {
        guard index >= 0, index < headers.count else { return [] }
        return rows.map { row in
            index < row.count ? row[index] : .empty
        }
    }

    /// The engine receives all cells as JSON values. Empty cells must become
    /// JSON null (then NaN in JS), never 0.
    public func engineColumns() -> [EngineColumn] {
        headers.enumerated().map { (index, name) in
            let values: [EngineValue] = columnValues(at: index).map { cell in
                switch cell {
                case .number(let value): return .number(value)
                case .text(let value): return .text(value)
                case .empty: return .null
                }
            }
            return EngineColumn(name: name, values: values)
        }
    }
}

public enum TableParser {
    /// Parses Excel's TSV clipboard format, including quoted fields with tabs
    /// and embedded newlines.
    public static func parseTSV(_ text: String) -> [[String]] {
        let chars = Array(text)
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var atFieldStart = true
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                    i += 1
                    continue
                }
                field.append(ch)
                i += 1
                continue
            }

            if ch == "\"" && atFieldStart {
                inQuotes = true
                atFieldStart = false
                i += 1
                continue
            }
            if ch == "\t" {
                row.append(field)
                field = ""
                atFieldStart = true
                i += 1
                continue
            }
            if ch == "\r" || ch == "\n" {
                row.append(field)
                field = ""
                rows.append(row)
                row = []
                atFieldStart = true
                if ch == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
                    i += 2
                } else {
                    i += 1
                }
                continue
            }

            field.append(ch)
            atFieldStart = false
            i += 1
        }

        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    /// Builds a table from a TSV snapshot. The first row is treated as headers
    /// when it contains any non-numeric cell; otherwise generated headers are
    /// used and the first row remains data.
    public static func table(fromTSV text: String, capturedAt: Date = Date()) -> TableData? {
        var rows = parseTSV(text)
        rows = rows.filter { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        guard !rows.isEmpty else { return nil }

        var width = rows.map(\.count).max() ?? 0
        rows = rows.map { row in
            if row.count < width {
                return row + Array(repeating: "", count: width - row.count)
            }
            return row
        }

        while width > 0 {
            let lastIsEmpty = rows.allSatisfy { row in
                row[width - 1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if !lastIsEmpty { break }
            width -= 1
            rows = rows.map { Array($0.prefix(width)) }
        }
        guard width > 0 else { return nil }

        let firstRow = rows[0]
        let hasHeader = firstRow.contains { raw in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && parseNumber(t) == nil
        }

        let headerRow = hasHeader ? rows.removeFirst() : Array(repeating: "", count: width)
        var used = Set<String>()
        let headers: [String] = headerRow.enumerated().map { (index, raw) in
            uniqueHeader(base: headerDisplayName(raw, index: index), used: &used)
        }

        let dataRows: [[TableCell]] = rows.map { row in
            (0..<width).map { index in
                parseCell(row[index])
            }
        }
        return TableData(headers: headers, rows: dataRows, capturedAt: capturedAt)
    }

    static func headerDisplayName(_ raw: String, index: Int) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.replacingOccurrences(of: "\r\n", with: " ")
        name = name.replacingOccurrences(of: "\n", with: " ")
        name = name.replacingOccurrences(of: "\r", with: " ")
        let parts = name.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        name = parts.joined(separator: " ")
        return name.isEmpty ? "列\(index + 1)" : name
    }

    static func uniqueHeader(base: String, used: inout Set<String>) -> String {
        if !used.contains(base) {
            used.insert(base)
            return base
        }
        var k = 2
        while true {
            let candidate = "\(base) (\(k))"
            if !used.contains(candidate) {
                used.insert(candidate)
                return candidate
            }
            k += 1
        }
    }

    public static func parseCell(_ raw: String) -> TableCell {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if let number = parseNumber(trimmed) { return .number(number) }
        return .text(trimmed)
    }

    static func parseNumber(_ raw: String) -> Double? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        var isPercent = false
        if text.hasSuffix("%") {
            isPercent = true
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if text.contains(",") {
            let grouped = text.range(
                of: #"^[+-]?\d{1,3}(,\d{3})+(\.\d+)?$"#,
                options: .regularExpression
            ) != nil
            if grouped {
                text = text.replacingOccurrences(of: ",", with: "")
            }
        }

        guard let value = Double(text), value.isFinite else { return nil }
        return isPercent ? value / 100.0 : value
    }
}

/// Builds a table from already-typed cells (for .xlsx files and live Excel
/// ranges). It applies the same header heuristic as the TSV path.
public enum TypedTableBuilder {
    public static func table(from inputRows: [[TableCell]], capturedAt: Date = Date()) -> TableData? {
        var rows = inputRows
        rows = rows.filter { row in
            row.contains { cell in
                switch cell {
                case .number, .text: return true
                case .empty: return false
                }
            }
        }
        guard !rows.isEmpty else { return nil }

        var width = rows.map(\.count).max() ?? 0
        guard width > 0 else { return nil }
        rows = rows.map { row in
            row.count < width ? row + Array(repeating: .empty, count: width - row.count) : row
        }

        while width > 0 {
            let lastIsEmpty = rows.allSatisfy { row in
                if row[width - 1] == .empty { return true }
                if case .text(let value) = row[width - 1] {
                    return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                return false
            }
            if !lastIsEmpty { break }
            width -= 1
            rows = rows.map { Array($0.prefix(width)) }
        }
        guard width > 0 else { return nil }

        func headerString(_ cell: TableCell) -> String {
            switch cell {
            case .empty: return ""
            case .text(let value): return value
            case .number(let value):
                if value.isFinite, value.rounded() == value, abs(value) < 1e15 {
                    return String(format: "%.0f", value)
                }
                return String(value)
            }
        }

        let firstRow = rows[0]
        let hasHeader = firstRow.contains { cell in
            if case .text(let value) = cell {
                return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return false
        }

        let headerRow: [TableCell]
        if hasHeader {
            headerRow = rows.removeFirst()
        } else {
            headerRow = Array(repeating: .empty, count: width)
        }

        var used = Set<String>()
        let headers: [String] = headerRow.enumerated().map { index, cell in
            let base = TableParser.headerDisplayName(headerString(cell), index: index)
            return TableParser.uniqueHeader(base: base, used: &used)
        }
        return TableData(headers: headers, rows: rows, capturedAt: capturedAt)
    }
}
