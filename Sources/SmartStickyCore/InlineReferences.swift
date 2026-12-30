import Foundation

public struct InlineNumberToken: Equatable, Sendable {
    public let rawText: String
    public let utf16Location: Int
    public let utf16Length: Int

    public init(rawText: String, utf16Location: Int, utf16Length: Int) {
        self.rawText = rawText
        self.utf16Location = utf16Location
        self.utf16Length = utf16Length
    }
}

/// Finds the numbers a person would point at in ordinary prose: integers,
/// decimals, grouped digits, percentages and Chinese 万/亿 magnitudes.
/// Latin identifiers such as `A1200` are intentionally not split into values.
public enum InlineNumberScanner {
    public static let attachmentString = "\u{FFFC}"

    private static let regex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_.])[-+−]?(?:(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?|\.\d+)[%％万亿]?(?![A-Za-z0-9_])"#
    )

    public static func scan(_ text: String) -> [InlineNumberToken] {
        let nsText = text as NSString
        let matches = regex.matches(
            in: text,
            range: NSRange(location: 0, length: nsText.length)
        )
        return matches.map { match in
            InlineNumberToken(
                rawText: nsText.substring(with: match.range),
                utf16Location: match.range.location,
                utf16Length: match.range.length
            )
        }
    }

    /// Scans only ordinary text runs. Each inline reference occupies one
    /// UTF-16 unit, so returned ranges can be used directly with NSTextView.
    public static func scan(runs: [BodyRun]) -> [InlineNumberToken] {
        var offset = 0
        var tokens: [InlineNumberToken] = []
        for run in runs {
            switch run.kind {
            case .text:
                for token in scan(run.text) {
                    tokens.append(
                        InlineNumberToken(
                            rawText: token.rawText,
                            utf16Location: offset + token.utf16Location,
                            utf16Length: token.utf16Length
                        )
                    )
                }
                offset += (run.text as NSString).length
            case .reference:
                offset += 1
            }
        }
        return tokens
    }
}

public extension StickyNote {
    /// The exact UTF-16 string shown by the editor: text runs plus one object
    /// replacement character for every live reference.
    var bodyViewText: String {
        var result = ""
        for run in bodyRuns {
            switch run.kind {
            case .text:
                result += run.text
            case .reference:
                result += InlineNumberScanner.attachmentString
            }
        }
        return result
    }

    var bodyViewLength: Int {
        (bodyViewText as NSString).length
    }

    var hasBodyContent: Bool {
        bodyRuns.contains { run in
            switch run.kind {
            case .text:
                return !run.text.isEmpty
            case .reference:
                return true
            }
        }
    }

    var plainBodyText: String {
        bodyRuns.compactMap { $0.kind == .text ? $0.text : nil }.joined()
    }
}
