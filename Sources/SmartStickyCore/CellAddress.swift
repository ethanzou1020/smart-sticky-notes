import Foundation

/// One contiguous A1-style range, normalized to 1-based coordinates.
public struct CellRange: Equatable, Sendable {
    public let startRow: Int
    public let endRow: Int
    public let startColumn: Int
    public let endColumn: Int

    public init?(a1 raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let bang = text.lastIndex(of: "!") {
            text = String(text[text.index(after: bang)...])
        }
        text = text.replacingOccurrences(of: "$", with: "")
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        guard let first = Self.parseReference(String(parts[0])) else { return nil }
        let second: (Int, Int)
        if parts.count == 2 {
            guard let parsed = Self.parseReference(String(parts[1])) else { return nil }
            second = parsed
        } else {
            second = first
        }
        let row1 = min(first.0, second.0)
        let row2 = max(first.0, second.0)
        let col1 = min(first.1, second.1)
        let col2 = max(first.1, second.1)
        guard row1 >= 1, row2 <= 1_048_576, col1 >= 1, col2 <= 16_384 else { return nil }
        self.startRow = row1
        self.endRow = row2
        self.startColumn = col1
        self.endColumn = col2
    }

    public var rowCount: Int { endRow - startRow + 1 }
    public var columnCount: Int { endColumn - startColumn + 1 }
    public var cellCount: Int { rowCount * columnCount }

    public var a1: String {
        let start = Self.columnName(startColumn) + String(startRow)
        let end = Self.columnName(endColumn) + String(endRow)
        return start == end ? start : "\(start):\(end)"
    }

    private static func parseReference(_ raw: String) -> (row: Int, column: Int)? {
        let chars = Array(raw)
        var i = 0
        while i < chars.count, chars[i].isLetter { i += 1 }
        guard i > 0, i < chars.count else { return nil }
        let letters = String(chars[0..<i])
        let digits = String(chars[i...])
        guard digits.allSatisfy(\.isNumber), let row = Int(digits), let column = columnIndex(letters) else {
            return nil
        }
        return (row, column)
    }

    public static func columnIndex(_ letters: String) -> Int? {
        let upper = letters.uppercased()
        guard !upper.isEmpty else { return nil }
        var result = 0
        for scalar in upper.unicodeScalars {
            guard scalar.value >= 65, scalar.value <= 90 else { return nil }
            result = result * 26 + Int(scalar.value - 64)
            if result > 16_384 { return nil }
        }
        return result
    }

    public static func columnName(_ index: Int) -> String {
        guard index > 0 else { return "" }
        var value = index
        var name = ""
        while value > 0 {
            let remainder = (value - 1) % 26
            name = String(UnicodeScalar(65 + remainder)!) + name
            value = (value - 1) / 26
        }
        return name
    }
}
