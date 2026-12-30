import Foundation
import JavaScriptCore

public struct EngineInput: Encodable {
    public let notes: [EngineNote]

    public init(notes: [EngineNote]) {
        self.notes = notes
    }
}

public struct EngineNote: Encodable {
    public let id: String
    public let columns: [EngineColumn]
    public let lines: [EngineLine]

    public init(id: String, columns: [EngineColumn], lines: [EngineLine]) {
        self.id = id
        self.columns = columns
        self.lines = lines
    }
}

public struct EngineColumn: Encodable {
    public let name: String
    public let values: [EngineValue]

    public init(name: String, values: [EngineValue]) {
        self.name = name
        self.values = values
    }
}

public enum EngineValue: Encodable {
    case number(Double)
    case text(String)
    case null

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

public struct EngineLine: Encodable {
    public let id: String
    public let expression: String
    public let refs: [EngineRef]

    public init(id: String, expression: String, refs: [EngineRef]) {
        self.id = id
        self.expression = expression
        self.refs = refs
    }
}

public struct EngineRef: Encodable {
    public let noteID: String
    public let lineID: String

    public init(noteID: String, lineID: String) {
        self.noteID = noteID
        self.lineID = lineID
    }
}

public struct EngineLineResult: Decodable, Equatable {
    public let display: String
    public let error: String?
    public let kind: String
}

private struct EngineResponse: Decodable {
    let results: [String: EngineLineResult]
}

public enum FormulaEngineError: Error, LocalizedError {
    case missingResource(String)
    case javascript(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .missingResource(let name):
            return "缺少计算引擎资源：\(name)"
        case .javascript(let message):
            return "JavaScript 计算引擎错误：\(message)"
        case .invalidResponse(let message):
            return "计算引擎返回无效结果：\(message)"
        }
    }
}

/// Deterministic math engine. Keep one instance and use it from the main thread;
/// JavaScriptCore contexts are not thread-safe.
public final class FormulaEngine {
    private let context: JSContext

    /// The packaged app puts resources in Contents/Resources. During `swift run`
    /// the source-tree Resources directory is used as a development fallback.
    private static func resourceDirectory() -> URL? {
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["SMARTSTICKY_RESOURCES"], !env.isEmpty {
            candidates.append(URL(fileURLWithPath: env, isDirectory: true))
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources)
        }
        candidates.append(Bundle.main.bundleURL)
        candidates.append(
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Resources", isDirectory: true)
        )
        let fm = FileManager.default
        return candidates.first { candidate in
            fm.fileExists(atPath: candidate.appendingPathComponent("mathjs.browser.js").path)
                && fm.fileExists(atPath: candidate.appendingPathComponent("engine.js").path)
        }
    }

    public init() throws {
        guard let resourceDirectory = Self.resourceDirectory() else {
            throw FormulaEngineError.missingResource("mathjs.browser.js / engine.js")
        }
        let mathURL = resourceDirectory.appendingPathComponent("mathjs.browser.js")
        let engineURL = resourceDirectory.appendingPathComponent("engine.js")
        guard let context = JSContext() else {
            throw FormulaEngineError.javascript("无法创建 JavaScriptCore 上下文")
        }

        context.exceptionHandler = { _, exception in
            if let exception {
                NSLog("SmartSticky JS exception: %@", exception.toString() ?? "unknown")
            }
        }

        let mathSource = try String(contentsOf: mathURL, encoding: .utf8)
        let engineSource = try String(contentsOf: engineURL, encoding: .utf8)

        context.exception = nil
        context.evaluateScript(mathSource, withSourceURL: mathURL)
        if let exception = context.exception {
            throw FormulaEngineError.javascript(exception.toString() ?? "mathjs 加载失败")
        }

        context.exception = nil
        context.evaluateScript(engineSource, withSourceURL: engineURL)
        if let exception = context.exception {
            throw FormulaEngineError.javascript(exception.toString() ?? "engine.js 加载失败")
        }

        guard let engine = context.objectForKeyedSubscript("__smartSticky"),
              let evaluate = engine.objectForKeyedSubscript("evaluateGraph"),
              !evaluate.isUndefined else {
            throw FormulaEngineError.javascript("engine.js 未导出 evaluateGraph")
        }
        self.context = context
    }

    public func evaluate(_ input: EngineInput) throws -> [String: EngineLineResult] {
        let data = try JSONEncoder().encode(input)
        guard let payload = String(data: data, encoding: .utf8) else {
            throw FormulaEngineError.invalidResponse("无法编码输入")
        }

        guard let engine = context.objectForKeyedSubscript("__smartSticky"),
              let function = engine.objectForKeyedSubscript("evaluateGraph") else {
            throw FormulaEngineError.javascript("缺少 evaluateGraph")
        }

        context.exception = nil
        let value = function.call(withArguments: [payload])
        if let exception = context.exception {
            throw FormulaEngineError.javascript(exception.toString() ?? "求值异常")
        }
        guard let value, let resultString = value.toString() else {
            throw FormulaEngineError.invalidResponse("evaluateGraph 没有返回字符串")
        }
        do {
            let response = try JSONDecoder().decode(EngineResponse.self, from: Data(resultString.utf8))
            return response.results
        } catch {
            throw FormulaEngineError.invalidResponse("\(error.localizedDescription)；原始返回：\(resultString.prefix(300))")
        }
    }
}
