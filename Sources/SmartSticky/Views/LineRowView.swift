import SwiftUI
import UniformTypeIdentifiers
import SmartStickyCore

struct LineRowView: View {
    @ObservedObject var store: NoteStore
    let noteID: UUID
    let lineID: UUID
    var focus: FocusState<UUID?>.Binding

    @State private var isDropTargeted = false
    @State private var aiState: AIState = .idle
    @State private var aiTask: Task<Void, Never>?

    var body: some View {
        if let line = store.line(noteID: noteID, lineID: lineID) {
            let result = store.result(lineID: lineID)
                ?? LineResult(display: "", error: nil, kind: "empty")
            row(line: line, result: result)
        }
    }

    @ViewBuilder
    private func row(line: CalcLine, result: LineResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            expressionField(line: line)
            if showsResultRow(line: line, result: result) {
                HStack(alignment: .center, spacing: 6) {
                    resultArea(result: result)
                    Spacer(minLength: 4)
                    if hasText(line) {
                        aiButton()
                    }
                }
            }

            if let error = result.error, !error.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                    Text(error)
                        .font(.system(size: 11))
                        .lineLimit(3)
                }
                .foregroundStyle(PaperTheme.errorInk)
                .padding(.leading, 2)
            }

            if !line.refs.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(line.refs.enumerated()), id: \.offset) { index, ref in
                        referenceChip(index: index, ref: ref, line: line)
                    }
                }
                .padding(.leading, 2)
            }

            aiPanel()
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .stroke(isDropTargeted ? PaperTheme.ink.opacity(0.32) : Color.clear, lineWidth: 1.5)
        )
        .onDrop(of: [LineRefDrag.utType], isTargeted: $isDropTargeted) { providers in
            LineRefDrag.firstValueRef(from: providers) { ref in
                guard let ref else { return }
                _ = store.addReference(
                    targetNoteID: noteID,
                    targetLineID: lineID,
                    sourceNoteID: ref.noteID,
                    sourceLineID: ref.lineID
                )
            }
        }
        .contextMenu {
            Button("删除这一行", role: .destructive) {
                store.deleteLine(noteID: noteID, lineID: lineID)
            }
        }
        .onDisappear {
            aiTask?.cancel()
        }
    }

    private func hasText(_ line: CalcLine) -> Bool {
        !line.expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func showsResultRow(line: CalcLine, result: LineResult) -> Bool {
        if hasText(line) { return true }
        if result.isUsableValue || result.error != nil { return true }
        return false
    }

    private func expressionField(line: CalcLine) -> some View {
        let binding = Binding<String>(
            get: { store.expression(noteID: noteID, lineID: lineID) },
            set: { newValue in
                if !aiState.isIdle {
                    aiTask?.cancel()
                    aiState = .idle
                }
                store.updateExpression(noteID: noteID, lineID: lineID, expression: newValue)
            }
        )
        return TextField(
            "",
            text: binding,
            prompt: Text(promptText)
                .foregroundStyle(PaperTheme.mutedInk.opacity(0.56))
        )
        .textFieldStyle(.plain)
        .font(.system(size: 13.5, weight: .regular, design: .monospaced))
        .foregroundStyle(PaperTheme.ink)
        .autocorrectionDisabled(true)
        .focused(focus, equals: lineID)
        .onSubmit {
            if let newLineID = store.addLine(noteID: noteID) {
                DispatchQueue.main.async {
                    focus.wrappedValue = newLineID
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.white.opacity(0.40))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.black.opacity(0.05), lineWidth: 1)
        )
    }

    private var promptText: String {
        if store.note(noteID)?.kind == .excel {
            return "sum(@样本量)，或一句话 + ✨"
        }
        return "例如 2 + 3 * 4，或一句话 + ✨"
    }

    // MARK: - AI semantic entry

    private func aiButton() -> some View {
        Button {
            requestAIGeneration()
        } label: {
            if aiState.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 26)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor.opacity(0.85))
        .disabled(aiState.isLoading)
        .help("AI 理解这句话：只生成公式，数字由本地引擎计算")
    }

    @ViewBuilder
    private func aiPanel() -> some View {
        switch aiState {
        case .idle:
            EmptyView()
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("AI 正在把这句话转换成公式…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(PaperTheme.mutedInk)
            }
            .padding(.leading, 2)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                    Text(message)
                        .font(.system(size: 10.5))
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("关闭") {
                        cancelAI()
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.plain)
                }
                .foregroundStyle(PaperTheme.errorInk)
            }
            .padding(7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.white.opacity(0.36))
            )
        case .suggested(let expression):
            let preview = store.evaluateCandidate(
                noteID: noteID,
                lineID: lineID,
                candidateExpression: expression
            )
            VStack(alignment: .leading, spacing: 5) {
                Label("AI 建议 · 只生成公式", systemImage: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(PaperTheme.mutedInk)
                Text(expression)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(PaperTheme.ink)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    previewText(preview)
                    Spacer(minLength: 4)
                    Button("取消") {
                        cancelAI()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PaperTheme.mutedInk)
                    Button("采用") {
                        adoptAI(expression)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.white.opacity(0.52))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.black.opacity(0.07), lineWidth: 1)
            )
        }
    }

    @ViewBuilder
    private func previewText(_ preview: LineResult?) -> some View {
        if let preview {
            if let error = preview.error, !error.isEmpty {
                Text("预览出错：\(error)")
                    .font(.system(size: 10))
                    .foregroundStyle(PaperTheme.errorInk)
                    .lineLimit(2)
            } else if preview.isUsableValue {
                Text("本地预览：\(preview.display)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(PaperTheme.ink.opacity(0.72))
                    .lineLimit(1)
            } else {
                Text("本地预览：—")
                    .font(.system(size: 10))
                    .foregroundStyle(PaperTheme.mutedInk)
            }
        } else {
            Text("无法预览")
                .font(.system(size: 10))
                .foregroundStyle(PaperTheme.errorInk)
        }
    }

    private func requestAIGeneration() {
        aiTask?.cancel()
        let instruction = store.expression(noteID: noteID, lineID: lineID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else {
            aiState = .failed("先在便签里写一句需求，例如「按样本量加权平均」。")
            return
        }
        let configuration = AIConfiguration.load()
        guard configuration.isConfigured else {
            aiState = .failed("AI 尚未配置：请在菜单栏「设置…」里选择服务商，粘贴 API Key 后保存。")
            return
        }
        guard let request = store.makeAIRequest(
            noteID: noteID,
            lineID: lineID,
            instruction: instruction
        ), let note = store.note(noteID), let line = store.line(noteID: noteID, lineID: lineID) else {
            aiState = .failed("无法读取这一行的上下文。")
            return
        }

        let columns = note.excel?.table?.headers ?? []
        let refCount = line.refs.count
        let client = AIClient(configuration: configuration)
        aiState = .loading
        aiTask = Task { @MainActor in
            do {
                let plan = try await client.translate(request)
                let normalized = NoteStore.normalizedExpression(plan.expression)
                if let validationError = AIFormulaValidator.validate(
                    expression: normalized,
                    columns: columns,
                    refCount: refCount
                ) {
                    aiState = .failed(validationError)
                    return
                }
                let preview = store.evaluateCandidate(
                    noteID: noteID,
                    lineID: lineID,
                    candidateExpression: normalized
                )
                if let error = preview?.error, Self.isStructuralFormulaError(error) {
                    aiState = .failed(error)
                    return
                }
                aiState = .suggested(expression: normalized)
            } catch {
                guard !Task.isCancelled else { return }
                aiState = .failed(error.localizedDescription)
            }
        }
    }

    private func adoptAI(_ expression: String) {
        aiTask?.cancel()
        aiState = .idle
        store.updateExpression(noteID: noteID, lineID: lineID, expression: expression)
        DispatchQueue.main.async {
            focus.wrappedValue = lineID
        }
    }

    private func cancelAI() {
        aiTask?.cancel()
        aiState = .idle
    }

    private static func isStructuralFormulaError(_ error: String) -> Bool {
        let markers = [
            "公式有误", "公式不完整", "未知名称", "不支持函数",
            "引用变量", "未知列", "没有表格列"
        ]
        return markers.contains { error.contains($0) }
    }

    @ViewBuilder
    private func resultArea(result: LineResult) -> some View {
        if let error = result.error, !error.isEmpty {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(PaperTheme.errorInk.opacity(0.85))
                .frame(minWidth: 42, minHeight: 28, alignment: .leading)
                .help(error)
        } else if result.isUsableValue {
            valueChip(result.display)
        } else {
            Text("—")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(PaperTheme.mutedInk.opacity(0.50))
                .frame(minWidth: 42, minHeight: 28, alignment: .leading)
        }
    }

    private func valueChip(_ display: String) -> some View {
        Text(display)
            .font(.system(size: 19, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(PaperTheme.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .frame(minWidth: 48, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.black.opacity(0.075))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .onDrag {
                NSItemProvider(object: LineRefItem(noteID: noteID, lineID: lineID))
            }
            .help("按住拖动，把这个数字引用到同一张或另一张便签")
    }

    @ViewBuilder
    private func referenceChip(index: Int, ref: ValueRef, line: CalcLine) -> some View {
        let label = referenceLabel(index: index, ref: ref)
        HStack(spacing: 4) {
            Text(label.text)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(label.broken ? PaperTheme.errorInk : PaperTheme.mutedInk)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.white.opacity(label.broken ? 0.28 : 0.42))
        )
        .help(label.text)
    }

    private func referenceLabel(index: Int, ref: ValueRef) -> (text: String, broken: Bool) {
        let token = "$\(index + 1)"
        guard let sourceNote = store.note(ref.noteID) else {
            return ("\(token) ← 来源便签已删除", true)
        }
        guard let sourceLineIndex = sourceNote.lines.firstIndex(where: { $0.id == ref.lineID }) else {
            return ("\(token) ← 来源行已删除", true)
        }
        let sourceName = sourceNote.id == noteID ? "本便签" : sourceNote.displayName
        let lineNumber = sourceLineIndex + 1
        if let sourceResult = store.result(lineID: ref.lineID) {
            if let error = sourceResult.error, !error.isEmpty {
                return ("\(token) ← \(sourceName) 第\(lineNumber)行 · 出错", true)
            }
            if sourceResult.isUsableValue {
                return ("\(token) ← \(sourceName) 第\(lineNumber)行 = \(sourceResult.display)", false)
            }
        }
        return ("\(token) ← \(sourceName) 第\(lineNumber)行 = —", false)
    }
}

private enum AIState {
    case idle
    case loading
    case suggested(expression: String)
    case failed(String)

    var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}
