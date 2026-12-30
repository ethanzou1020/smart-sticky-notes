import Foundation

public struct InlineCalculationCandidate: Equatable, Sendable {
    public let expression: String
    public let normalizedExpression: String
    public let equalsUTF16Location: Int

    public init(expression: String, normalizedExpression: String, equalsUTF16Location: Int) {
        self.expression = expression
        self.normalizedExpression = normalizedExpression
        self.equalsUTF16Location = equalsUTF16Location
    }
}

public struct InlineCalculation: Equatable, Sendable {
    public let id: UUID
    public let equalsUTF16Location: Int
    public let expression: String
    public let result: LineResult

    public init(
        id: UUID = UUID(),
        equalsUTF16Location: Int,
        expression: String,
        result: LineResult
    ) {
        self.id = id
        self.equalsUTF16Location = equalsUTF16Location
        self.expression = expression
        self.result = result
    }
}

/// Recognizes ordinary arithmetic written directly in the note body. A line
/// whose trimmed tail is `=` and whose left side is arithmetic gets a live
/// result drawn after the equals sign; nothing is inserted into the text, so
/// the note remains freely editable and the result is never saved as data.
public enum InlineCalculationDetector {
    private static let operatorCharacters = CharacterSet(charactersIn: "+-*/^%")

    /// `referenceValue` resolves an inline reference to its current displayed
    /// number. References become numeric operands in the calculation, so a line
    /// such as `[12,846] + [4900] + [800] =` is recalculated whenever any
    /// source value changes. A nil resolver or a broken/non-numeric reference
    /// suppresses that line's calculation rather than inventing a value.
    public static func candidates(
        inRuns runs: [BodyRun],
        referenceValue: ((InlineReference) -> String?)? = nil,
        onlyEqualsUTF16Location: Int? = nil
    ) -> [InlineCalculationCandidate] {
        var text = ""
        var referencesByLocation: [Int: InlineReference] = [:]
        var viewOffset = 0
        for run in runs {
            switch run.kind {
            case .text:
                text += run.text
                viewOffset += (run.text as NSString).length
            case .reference:
                text += InlineNumberScanner.attachmentString
                if let reference = run.reference {
                    referencesByLocation[viewOffset] = reference
                }
                viewOffset += 1
            }
        }
        let nsText = text as NSString
        let length = nsText.length
        var candidates: [InlineCalculationCandidate] = []
        var lineStart = 0
        while lineStart < length {
            var lineEnd = lineStart
            while lineEnd < length, nsText.character(at: lineEnd) != 0x0A {
                lineEnd += 1
            }
            var contentEnd = lineEnd
            while contentEnd > lineStart {
                let unit = nsText.character(at: contentEnd - 1)
                if unit == 0x20 || unit == 0x09 || unit == 0x0D {
                    contentEnd -= 1
                } else {
                    break
                }
            }
            if contentEnd > lineStart {
                let last = nsText.character(at: contentEnd - 1)
                let equalsLocation = contentEnd - 1
                if (last == 0x3D || last == 0xFF1D),
                   onlyEqualsUTF16Location == nil || onlyEqualsUTF16Location == equalsLocation {
                    let left = expandingReferences(
                        in: nsText,
                        range: NSRange(location: lineStart, length: equalsLocation - lineStart),
                        referencesByLocation: referencesByLocation,
                        referenceValue: referenceValue
                    )
                    if let left, let expression = extractExpression(from: left) {
                        candidates.append(
                            InlineCalculationCandidate(
                                expression: expression.0,
                                normalizedExpression: expression.1,
                                equalsUTF16Location: equalsLocation
                            )
                        )
                    }
                }
            }
            if lineEnd >= length { break }
            lineStart = lineEnd + 1
        }
        return candidates
    }

    public static func candidates(in text: String) -> [InlineCalculationCandidate] {
        candidates(inRuns: [.literal(text)])
    }

    private static func expandingReferences(
        in nsText: NSString,
        range: NSRange,
        referencesByLocation: [Int: InlineReference],
        referenceValue: ((InlineReference) -> String?)?
    ) -> String? {
        let start = range.location
        let end = NSMaxRange(range)
        var result = ""
        var cursor = start
        var index = start
        while index < end {
            if let reference = referencesByLocation[index] {
                if index > cursor {
                    result += nsText.substring(
                        with: NSRange(location: cursor, length: index - cursor)
                    )
                }
                if let raw = referenceValue?(reference),
                   let literal = numericLiteral(from: raw) {
                    result += " " + literal + " "
                } else {
                    // Keep the line recognized as arithmetic even while a
                    // source is broken or cyclic. The engine then returns an
                    // error instead of the calculation silently disappearing;
                    // its stable anchor can survive transient breakage.
                    // Starts with a digit so the line still looks like an
                    // arithmetic candidate while its stable anchor is
                    // reconciled, but cannot evaluate to a valid number.
                    result += " 0__broken_reference__ "
                }
                index += 1
                cursor = index
            } else {
                index += 1
            }
        }
        if cursor < end {
            result += nsText.substring(with: NSRange(location: cursor, length: end - cursor))
        }
        return result
    }

    private static func numericLiteral(from rawValue: String) -> String? {
        var value = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard !value.isEmpty else { return nil }
        var multiplier = 1.0
        var divisor = 1.0
        if value.hasSuffix("%") || value.hasSuffix("％") {
            value.removeLast()
            divisor = 100
        } else if value.hasSuffix("万") {
            value.removeLast()
            multiplier = 10_000
        } else if value.hasSuffix("亿") {
            value.removeLast()
            multiplier = 100_000_000
        }
        guard let number = Double(value) else { return nil }
        let scaled = number * multiplier / divisor
        guard scaled.isFinite else { return nil }
        return String(format: "%.15g", scaled)
    }

    /// Returns `(displayExpression, engineExpression)`. Leading prose labels
    /// before the first digit are ignored so `预算：120 + 80 =` works too.
    public static func extractExpression(from lineBeforeEquals: String) -> (String, String)? {
        let nsLine = lineBeforeEquals as NSString
        var firstDigit = NSNotFound
        for index in 0..<nsLine.length {
            let unit = nsLine.character(at: index)
            if unit >= 0x30, unit <= 0x39 {
                firstDigit = index
                break
            }
        }
        guard firstDigit != NSNotFound else { return nil }
        var raw = nsLine.substring(from: firstDigit)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let normalized = normalizeExpressionForEvaluation(raw)
        let hasOperator = normalized.rangeOfCharacter(from: operatorCharacters) != nil
        let hasFunctionOrConversion = normalized.contains("(") || normalized.contains(" to ")
        guard normalized.rangeOfCharacter(from: .decimalDigits) != nil,
              hasOperator || hasFunctionOrConversion else {
            return nil
        }
        raw = raw.replacingOccurrences(of: "，", with: ",")
        return (raw, normalized)
    }

    public static func normalizeOperators(_ expression: String) -> String {
        let map: [Character: Character] = [
            "“": "\"", "”": "\"", "‘": "'", "’": "'",
            "（": "(", "）": ")", "，": ",", "；": ";", "：": ":",
            "％": "%", "＋": "+", "－": "-", "—": "-", "–": "-",
            "×": "*", "÷": "/", "＝": "=", "\u{00A0}": " ",
            "−": "-"
        ]
        return String(expression.map { map[$0] ?? $0 })
    }

    /// Normalizes full-width operators and removes thousands-grouping commas
    /// (only a comma between digits with exactly three following digits, so
    /// ordinary function argument separators such as `round(12846, 2)` stay).
    public static func normalizeExpressionForEvaluation(_ expression: String) -> String {
        removingGroupingCommas(normalizeOperators(expression))
    }

    private static func removingGroupingCommas(_ expression: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(?<=\d),(?=\d{3}(?!\d))"#) else {
            return expression
        }
        let range = NSRange(location: 0, length: (expression as NSString).length)
        return regex.stringByReplacingMatches(in: expression, range: range, withTemplate: "")
    }
}

/// Safety checks for formulas produced by the inline `@AI` command. The model
/// may reshape the numbers the user wrote in the note, but it may not invent a
/// numeric literal or directly return a final constant.
public enum InlineAIExpressionValidator {
    public static let maximumSourceLength = 6_000

    public static func validate(expression: String, sourceText: String) -> String? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "AI 返回了空算式" }
        guard trimmed.count <= AIFormulaValidator.maximumLength else { return "AI 返回的算式过长" }
        guard !trimmed.contains("\n"), !trimmed.contains("\r") else {
            return "AI 返回了多行内容，只能采用一条算式"
        }
        guard !trimmed.contains("=") else { return "AI 应只返回算式，不能返回等式或结果" }
        if let syntax = AIFormulaValidator.validate(expression: trimmed, columns: [], refCount: 0) {
            return syntax
        }
        if trimmed.contains("@") {
            return "句内 AI 算式不能使用表格列 @"
        }
        if trimmed.contains("$") {
            return "句内 AI 算式不能使用旧的 $ 行引用"
        }

        let normalized = InlineCalculationDetector.normalizeExpressionForEvaluation(trimmed)
        let operators = CharacterSet(charactersIn: "+-*/^%")
        let hasOperator = normalized.rangeOfCharacter(from: operators) != nil
        let hasFunctionOrConversion = normalized.contains("(") || normalized.contains(" to ")
        guard hasOperator || hasFunctionOrConversion else {
            return "AI 只能返回可复算的算式，不能直接返回一个数字结果"
        }
        guard normalized.rangeOfCharacter(from: .decimalDigits) != nil || normalized.contains("(") else {
            return "AI 返回的算式里没有数字"
        }

        let expressionNumbers = numericValues(in: normalized, rawTokens: false)
        guard !expressionNumbers.isEmpty || normalized.contains("(") else {
            return "AI 返回的算式里没有可复算的数字"
        }
        let allowed = Set(
            InlineNumberScanner.scan(sourceText).flatMap { numericVariants(of: $0.rawText) }
        )
        for value in expressionNumbers {
            if allowed.contains(where: { abs($0 - value) <= max(1e-9, abs(value) * 1e-12) }) {
                continue
            }
            return "AI 使用了便签正文里没有的数字；请检查原句，或把数字直接写进便签后再试"
        }
        return nil
    }

    public static func compactSourceText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maximumSourceLength else { return trimmed }
        return String(trimmed.suffix(maximumSourceLength))
    }

    private static let numberPattern = try! NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#)

    private static func numericValues(in text: String, rawTokens: Bool) -> [Double] {
        guard !rawTokens else { return [] }
        let nsText = text as NSString
        return numberPattern.matches(
            in: text,
            range: NSRange(location: 0, length: nsText.length)
        ).compactMap { Double(nsText.substring(with: $0.range)) }
    }

    private static func numericVariants(of rawToken: String) -> [Double] {
        var token = rawToken
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: " ", with: "")
        var multiplier = 1.0
        var divisor = 1.0
        if token.hasSuffix("%") || token.hasSuffix("％") {
            token.removeLast()
            divisor = 100
        } else if token.hasSuffix("万") {
            token.removeLast()
            multiplier = 10_000
        } else if token.hasSuffix("亿") {
            token.removeLast()
            multiplier = 100_000_000
        }
        guard let base = Double(token) else { return [] }
        var variants = [base * multiplier / divisor]
        if divisor != 1 { variants.append(base * multiplier) }
        if multiplier != 1 { variants.append(base) }
        return variants
    }
}

/// Bounds for a short AI prose answer written into a note. This is plain text,
/// never evaluated as code; the validator only prevents empty/oversized or
/// control-heavy responses from being inserted.
public enum InlineAIAnswerValidator {
    public static let maximumLength = 1_200
    public static let maximumLines = 12

    public static func validate(_ answer: String) -> String? {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "AI 返回了空回答" }
        guard trimmed.count <= maximumLength else { return "AI 回答过长，未写入便签" }
        guard !trimmed.contains("```") else { return "AI 回答包含代码块格式，未写入便签" }
        let lines = trimmed.components(separatedBy: .newlines)
        guard lines.count <= maximumLines else { return "AI 回答行数过多，未写入便签" }
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20, scalar != "\n", scalar != "\r", scalar != "\t" {
                return "AI 回答包含不可见控制字符"
            }
        }
        return nil
    }
}
