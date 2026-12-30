import Foundation

/// A deliberately small, auditable formula surface for AI output. The native
/// evaluation engine still does all arithmetic.
public enum AIFormulaValidator {
    public static let allowedFunctions: [String] = [
        "sum", "mean", "min", "max", "count",
        "weightedAvg", "sumIf", "countIf",
        "round", "abs", "sqrt", "ceil", "floor", "mod", "pow",
        "daysBetween", "dateAdd", "today"
    ]

    private static let allowedFunctionSet = Set(allowedFunctions)
    public static let maximumLength = 600

    public static func validate(
        expression: String,
        columns: [String],
        refCount: Int
    ) -> String? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "AI 返回了空公式" }
        guard trimmed.count <= maximumLength else { return "AI 返回的公式过长" }
        if trimmed.contains("\n") || trimmed.contains("\r") {
            return "AI 返回了多行内容，只能采用一条表达式"
        }

        let chars = Array(trimmed)
        let columnSet = Set(columns)
        var i = 0
        while i < chars.count {
            let ch = chars[i]

            if ch == "\"" || ch == "'" {
                let quote = ch
                i += 1
                while i < chars.count {
                    if chars[i] == "\\" {
                        i += 2
                        continue
                    }
                    let current = chars[i]
                    i += 1
                    if current == quote { break }
                }
                continue
            }

            if ch == "@" {
                var name = ""
                if i + 1 < chars.count, chars[i + 1] == "[" {
                    guard let close = chars[(i + 2)...].firstIndex(of: "]") else {
                        return "AI 的列引用缺少右括号"
                    }
                    name = String(chars[(i + 2)..<close])
                    i = close + 1
                } else {
                    var j = i + 1
                    guard j < chars.count, isIdentifierStart(chars[j]) else {
                        return "AI 的 @ 后面缺少列名"
                    }
                    while j < chars.count, isIdentifierPart(chars[j]) { j += 1 }
                    name = String(chars[(i + 1)..<j])
                    i = j
                }
                if !columnSet.contains(name) {
                    if columns.isEmpty {
                        return "AI 使用了 @\(name)，但这张便签没有表格列"
                    }
                    return "AI 引用了不存在的列：@\(name)"
                }
                continue
            }

            if ch == "$" {
                var j = i + 1
                while j < chars.count, chars[j].isNumber { j += 1 }
                guard j > i + 1, let number = Int(String(chars[(i + 1)..<j])) else {
                    return "AI 的便签引用写法错误"
                }
                guard number >= 1, number <= refCount else {
                    return "AI 引用了本行不存在的 $\(number)"
                }
                i = j
                continue
            }

            if ch == ";" {
                return "AI 返回了多条语句，只能采用一条表达式"
            }

            if isIdentifierStart(ch) {
                var j = i
                while j < chars.count, isIdentifierPart(chars[j]) { j += 1 }
                let identifier = String(chars[i..<j])
                var k = j
                while k < chars.count, chars[k] == " " || chars[k] == "\t" { k += 1 }
                if k < chars.count, chars[k] == "(", !allowedFunctionSet.contains(identifier) {
                    return "AI 使用了未开放的函数：\(identifier)"
                }
                i = j
                continue
            }

            if let scalar = ch.unicodeScalars.first, scalar.value < 0x20, ch != "\t" {
                return "AI 返回了不可见控制字符"
            }

            i += 1
        }
        return nil
    }

    private static func isIdentifierStart(_ ch: Character) -> Bool {
        ch == "_" || ch.isLetter
    }

    private static func isIdentifierPart(_ ch: Character) -> Bool {
        ch == "_" || ch.isLetter || ch.isNumber
    }
}
