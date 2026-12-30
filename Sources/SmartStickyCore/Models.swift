import Foundation

public enum NoteKind: String, Codable, Sendable {
    case desktop
    case excel
}

public enum ExcelSourceMode: String, Codable, Sendable {
    case paste
    case file
    case live
}

public struct WindowFrame: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double = 0, y: Double = 0, width: Double = 360, height: Double = 150) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct ValueRef: Codable, Hashable, Sendable {
    public var noteID: UUID
    public var lineID: UUID

    public init(noteID: UUID, lineID: UUID) {
        self.noteID = noteID
        self.lineID = lineID
    }
}

public struct CalcLine: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var expression: String
    public var refs: [ValueRef]
    public var label: String?

    public init(
        id: UUID = UUID(),
        expression: String = "",
        refs: [ValueRef] = [],
        label: String? = nil
    ) {
        self.id = id
        self.expression = expression
        self.refs = refs
        self.label = label
    }
}

/// A live copy of a number that lives in a sentence on another (or the same)
/// note. `id` identifies this occurrence in the receiving note, while
/// `sourceAnchorID` points at the numeric token in the source note.
public struct InlineReference: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var sourceNoteID: UUID
    public var sourceAnchorID: UUID
    /// Non-nil when the referred value is a line-end `=` calculation result
    /// rather than a plain numeric token in prose. `sourceAnchorID` then
    /// carries the same UUID for backward-compatible routing.
    public var sourceCalculationID: UUID?

    public init(
        id: UUID = UUID(),
        sourceNoteID: UUID,
        sourceAnchorID: UUID,
        sourceCalculationID: UUID? = nil
    ) {
        self.id = id
        self.sourceNoteID = sourceNoteID
        self.sourceAnchorID = sourceAnchorID
        self.sourceCalculationID = sourceCalculationID
    }
}

/// The document of a sticky note is a sequence of ordinary text runs and
/// inline live-reference objects. The reference run occupies one UTF-16 unit
/// in an NSTextView, which keeps editing positions stable when its displayed
/// value changes length.
public struct BodyRun: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case text
        case reference
    }

    public var kind: Kind
    public var text: String
    public var reference: InlineReference?

    public init(kind: Kind, text: String = "", reference: InlineReference? = nil) {
        self.kind = kind
        self.text = text
        self.reference = reference
    }

    public static func literal(_ text: String) -> BodyRun {
        BodyRun(kind: .text, text: text)
    }

    public static func link(_ reference: InlineReference) -> BodyRun {
        BodyRun(kind: .reference, reference: reference)
    }
}

/// A numeric token recognized in a note's prose. Its id survives edits inside
/// or immediately around the token, so references keep following the value.
public struct NumberAnchor: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var rawText: String
    public var utf16Location: Int
    public var utf16Length: Int

    public init(
        id: UUID = UUID(),
        rawText: String,
        utf16Location: Int,
        utf16Length: Int
    ) {
        self.id = id
        self.rawText = rawText
        self.utf16Location = utf16Location
        self.utf16Length = utf16Length
    }
}

/// Stable identity for a line-end calculation result. While the line still
/// ends with `=` at the reconciled location, references to its computed
/// result keep following expression/reference changes.
public struct InlineCalculationAnchor: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var equalsUTF16Location: Int

    public init(id: UUID = UUID(), equalsUTF16Location: Int) {
        self.id = id
        self.equalsUTF16Location = equalsUTF16Location
    }
}

public struct InlineValue: Equatable, Sendable {
    public let display: String
    public let isBroken: Bool
    public let sourceNoteName: String?

    public init(display: String, isBroken: Bool, sourceNoteName: String? = nil) {
        self.display = display
        self.isBroken = isBroken
        self.sourceNoteName = sourceNoteName
    }
}

public struct ExcelBinding: Codable, Equatable, Sendable {
    public var mode: ExcelSourceMode
    public var fileName: String?
    public var filePath: String?
    public var sheetName: String?
    public var range: String?
    public var capturedAt: Date
    public var table: TableData?
    public var lastError: String?

    public init(
        mode: ExcelSourceMode,
        fileName: String? = nil,
        filePath: String? = nil,
        sheetName: String? = nil,
        range: String? = nil,
        capturedAt: Date = Date(),
        table: TableData? = nil,
        lastError: String? = nil
    ) {
        self.mode = mode
        self.fileName = fileName
        self.filePath = filePath
        self.sheetName = sheetName
        self.range = range
        self.capturedAt = capturedAt
        self.table = table
        self.lastError = lastError
    }
}

public struct StickyNote: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var ordinal: Int
    public var kind: NoteKind
    public var frame: WindowFrame
    public var colorIndex: Int
    public var lines: [CalcLine]
    public var excel: ExcelBinding?
    public var createdAt: Date
    public var bodyRuns: [BodyRun]
    public var numberAnchors: [NumberAnchor]
    public var calculationAnchors: [InlineCalculationAnchor]
    public var isPinned: Bool

    public var displayName: String { "便签 \(ordinal)" }

    public init(
        id: UUID = UUID(),
        ordinal: Int,
        kind: NoteKind = .desktop,
        frame: WindowFrame = WindowFrame(),
        colorIndex: Int = 0,
        lines: [CalcLine] = [CalcLine()],
        excel: ExcelBinding? = nil,
        createdAt: Date = Date(),
        bodyRuns: [BodyRun] = [],
        numberAnchors: [NumberAnchor] = [],
        calculationAnchors: [InlineCalculationAnchor] = [],
        isPinned: Bool = false
    ) {
        self.id = id
        self.ordinal = ordinal
        self.kind = kind
        self.frame = frame
        self.colorIndex = colorIndex
        self.lines = lines
        self.excel = excel
        self.createdAt = createdAt
        self.bodyRuns = bodyRuns
        self.numberAnchors = numberAnchors
        self.calculationAnchors = calculationAnchors
        self.isPinned = isPinned
    }

    private enum CodingKeys: String, CodingKey {
        case id, ordinal, kind, frame, colorIndex, lines, excel, createdAt
        case bodyRuns, numberAnchors, calculationAnchors, isPinned
    }

    /// Schema 1 notes predate free-form bodies; missing fields are defaulted
    /// here and migrated by NoteStore after decoding.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        ordinal = try container.decode(Int.self, forKey: .ordinal)
        kind = try container.decodeIfPresent(NoteKind.self, forKey: .kind) ?? .desktop
        frame = try container.decodeIfPresent(WindowFrame.self, forKey: .frame) ?? WindowFrame()
        colorIndex = try container.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0
        lines = try container.decodeIfPresent([CalcLine].self, forKey: .lines) ?? []
        excel = try container.decodeIfPresent(ExcelBinding.self, forKey: .excel)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        bodyRuns = try container.decodeIfPresent([BodyRun].self, forKey: .bodyRuns) ?? []
        numberAnchors = try container.decodeIfPresent([NumberAnchor].self, forKey: .numberAnchors) ?? []
        calculationAnchors = try container.decodeIfPresent([InlineCalculationAnchor].self, forKey: .calculationAnchors) ?? []
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    }
}

public struct DeletedEntry: Codable, Equatable, Sendable {
    public var note: StickyNote
    public var index: Int
    public var deletedAt: Date

    public init(note: StickyNote, index: Int, deletedAt: Date = Date()) {
        self.note = note
        self.index = index
        self.deletedAt = deletedAt
    }
}

public struct StickyState: Codable, Sendable {
    public var schemaVersion: Int
    public var nextOrdinal: Int
    public var notes: [StickyNote]
    public var deletedUndo: DeletedEntry?

    public init(
        schemaVersion: Int = 4,
        nextOrdinal: Int = 1,
        notes: [StickyNote] = [],
        deletedUndo: DeletedEntry? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.nextOrdinal = nextOrdinal
        self.notes = notes
        self.deletedUndo = deletedUndo
    }
}

public struct LineResult: Equatable, Sendable {
    public let display: String
    public let error: String?
    public let kind: String

    public init(display: String, error: String? = nil, kind: String) {
        self.display = display
        self.error = error
        self.kind = kind
    }

    public var isUsableValue: Bool {
        error == nil && kind != "empty" && kind != "error"
    }
}
