import AppKit
import Foundation
import UniformTypeIdentifiers
import SmartStickyCore

enum LineRefDrag {
    static let typeIdentifier = "com.ethanzou.smartsticky.line-ref"
    static let utType = UTType(exportedAs: typeIdentifier, conformingTo: .data)
    private static let tokenPrefix = "smartsticky-line:"

    static func token(noteID: UUID, lineID: UUID) -> String {
        "\(tokenPrefix)\(noteID.uuidString):\(lineID.uuidString)"
    }

    static func parse(_ token: String) -> ValueRef? {
        guard token.hasPrefix(tokenPrefix) else { return nil }
        let payload = String(token.dropFirst(tokenPrefix.count))
        let parts = payload.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let noteID = UUID(uuidString: parts[0]),
              let lineID = UUID(uuidString: parts[1]) else { return nil }
        return ValueRef(noteID: noteID, lineID: lineID)
    }

    private static func parse(data: Data) -> ValueRef? {
        guard let token = String(data: data, encoding: .utf8) else { return nil }
        return parse(token)
    }

    /// Returns true when a compatible item provider was present. The parsed
    /// reference is delivered on the main queue.
    static func firstValueRef(
        from providers: [NSItemProvider],
        completion: @escaping (ValueRef?) -> Void
    ) -> Bool {
        guard let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(typeIdentifier)
        }) else {
            return false
        }
        provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
            let ref = data.flatMap(parse(data:))
            DispatchQueue.main.async {
                completion(ref)
            }
        }
        return true
    }
}

final class LineRefItem: NSObject, NSItemProviderWriting {
    static var writableTypeIdentifiersForItemProvider: [String] {
        [LineRefDrag.typeIdentifier]
    }

    private let token: String

    init(noteID: UUID, lineID: UUID) {
        self.token = LineRefDrag.token(noteID: noteID, lineID: lineID)
    }

    func loadData(
        withTypeIdentifier typeIdentifier: String,
        forItemProviderCompletionHandler completionHandler: @escaping (Data?, Error?) -> Void
    ) -> Progress? {
        completionHandler(token.data(using: .utf8), nil)
        let progress = Progress(totalUnitCount: 1)
        progress.completedUnitCount = 1
        return progress
    }
}

/// Payload for dragging a number that was typed inside ordinary prose.
struct InlineAnchorPayload: Equatable {
    enum SourceKind: String, Equatable {
        case number
        case calculation
    }

    let noteID: UUID
    let anchorID: UUID
    let source: SourceKind

    static let typeIdentifier = "com.ethanzou.smartsticky.inline-number-ref"
    static let pasteboardType = NSPasteboard.PasteboardType(typeIdentifier)
    private static let prefix = "smartsticky-inline:"

    init(noteID: UUID, anchorID: UUID, source: SourceKind = .number) {
        self.noteID = noteID
        self.anchorID = anchorID
        self.source = source
    }

    init?(token: String) {
        guard token.hasPrefix(Self.prefix) else { return nil }
        let parts = String(token.dropFirst(Self.prefix.count))
            .split(separator: ":", omittingEmptySubsequences: false)
            .map(String.init)
        if parts.count == 3,
           let kind = SourceKind(rawValue: parts[0]),
           let noteID = UUID(uuidString: parts[1]),
           let anchorID = UUID(uuidString: parts[2]) {
            self.noteID = noteID
            self.anchorID = anchorID
            self.source = kind
            return
        }
        // Backward-compatible v0.2.0 token: no explicit kind means a prose number.
        guard parts.count == 2,
              let noteID = UUID(uuidString: parts[0]),
              let anchorID = UUID(uuidString: parts[1]) else { return nil }
        self.noteID = noteID
        self.anchorID = anchorID
        self.source = .number
    }

    init?(pasteboard: NSPasteboard) {
        guard let token = pasteboard.string(forType: Self.pasteboardType) else { return nil }
        self.init(token: token)
    }

    var token: String {
        "\(Self.prefix)\(source.rawValue):\(noteID.uuidString):\(anchorID.uuidString)"
    }
}

/// NSPasteboardWriting bridge used by NSTextView's native dragging session.
/// The same custom UTI is exported in Info.plist and resolved by the receiver.
final class InlineAnchorPasteboardWriter: NSObject, NSPasteboardWriting {
    private let payload: InlineAnchorPayload

    init(payload: InlineAnchorPayload) {
        self.payload = payload
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [InlineAnchorPayload.pasteboardType]
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        guard type == InlineAnchorPayload.pasteboardType else { return nil }
        return payload.token
    }
}
