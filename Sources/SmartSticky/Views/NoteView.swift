import SwiftUI
import SmartStickyCore

struct NoteView: View {
    @ObservedObject var store: NoteStore
    let noteID: UUID
    let actions: NoteActions

    @FocusState private var focusedLine: UUID?
    @State private var showCalculator = false
    @State private var inlineAIStatus: InlineAIStatus?

    var body: some View {
        if let note = store.note(noteID) {
            noteContent(note)
        } else {
            Color.clear
        }
    }

    private func noteContent(_ note: StickyNote) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            header(note)
            if note.kind == .excel {
                ExcelSourceBar(store: store, noteID: noteID, actions: actions)
            }
            bodyPaper(note)
            if let inlineAIStatus {
                inlineAIBar(inlineAIStatus)
            }
            footer(note)
            if showCalculator {
                calculatorPanel(note)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PaperTheme.color(note.colorIndex))
        .environment(\.colorScheme, .light)
    }

    private func header(_ note: StickyNote) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(PaperTheme.ink.opacity(0.20))
                .frame(width: 6, height: 6)
            Text(note.displayName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(PaperTheme.ink.opacity(0.58))
            if note.kind == .excel {
                Text("Excel")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(PaperTheme.ink.opacity(0.55))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.white.opacity(0.34))
                    )
            }
            Spacer(minLength: 6)
            Button {
                store.setPinned(noteID: noteID, isPinned: !note.isPinned)
            } label: {
                Image(systemName: note.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 22, height: 20)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(note.isPinned ? 0.42 : 0))
                            .frame(width: 20, height: 20)
                    )
            }
            .buttonStyle(.plain)
            .foregroundStyle(
                note.isPinned
                    ? Color.accentColor.opacity(0.90)
                    : PaperTheme.ink.opacity(0.48)
            )
            .help(note.isPinned ? "取消置顶：回到普通窗口层" : "钉在最前：只固定这张便签")
            .accessibilityLabel(note.isPinned ? "取消置顶" : "钉在最前")
            Button {
                actions.tear(noteID)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(PaperTheme.ink.opacity(0.55))
            .help("撕掉这张便签（30 秒内可在菜单栏撤销）")
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 2)
        .contentShape(Rectangle())
    }

    private func bodyPaper(_ note: StickyNote) -> some View {
        ZStack(alignment: .topLeading) {
            if !note.hasBodyContent {
                Text(placeholder(for: note))
                    .font(.system(size: 16))
                    .foregroundStyle(PaperTheme.mutedInk.opacity(0.40))
                    .padding(.leading, 15)
                    .padding(.top, 10)
                    .allowsHitTesting(false)
            }
            NoteTextView(
                store: store,
                noteID: noteID,
                inlineAIStatus: $inlineAIStatus
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func placeholder(for note: StickyNote) -> String {
        if note.kind == .excel {
            return "在这里随便写备注…"
        }
        return "在这里随便写点什么…"
    }

    private func footer(_ note: StickyNote) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.draw")
                .font(.system(size: 9.5, weight: .medium))
            Text("数字可拖 · 行尾 = 直接算 · @AI 回车提问")
                .font(.system(size: 9.5, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            Spacer(minLength: 4)
            Button {
                toggleCalculator(note)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 9, weight: .semibold))
                    Text(showCalculator ? "收起" : "高级")
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.white.opacity(showCalculator ? 0.42 : 0.20))
                )
            }
            .buttonStyle(.plain)
            .help("可选：旧公式、Excel 聚合与 ✨ 面板；平常不用打开")
        }
        .foregroundStyle(PaperTheme.mutedInk.opacity(0.60))
        .padding(.horizontal, 13)
        .padding(.bottom, 7)
        .padding(.top, 1)
    }

    private func toggleCalculator(_ note: StickyNote) {
        withAnimation(.easeInOut(duration: 0.16)) {
            showCalculator.toggle()
        }
        if showCalculator, let lineID = note.lines.last?.id {
            DispatchQueue.main.async {
                focusedLine = lineID
            }
        }
    }

    private func calculatorPanel(_ note: StickyNote) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider().opacity(0.45)
            HStack(spacing: 5) {
                Image(systemName: "sum")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("高级公式（可选）")
                    .font(.system(size: 10, weight: .semibold))
                Text("· 行尾 = 和 @AI 已可直接用")
                    .font(.system(size: 9.5))
                    .opacity(0.72)
                Spacer()
            }
            .foregroundStyle(PaperTheme.mutedInk.opacity(0.66))
            .padding(.horizontal, 15)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(note.lines) { line in
                        LineRowView(
                            store: store,
                            noteID: noteID,
                            lineID: line.id,
                            focus: $focusedLine
                        )
                        .padding(.horizontal, 8)
                    }
                    Button {
                        if let lineID = store.addLine(noteID: noteID) {
                            DispatchQueue.main.async { focusedLine = lineID }
                        }
                    } label: {
                        Label("添加计算行", systemImage: "plus")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(PaperTheme.mutedInk.opacity(0.70))
                    .padding(.horizontal, 15)
                    .padding(.vertical, 4)
                }
            }
            .frame(maxHeight: 168)
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func inlineAIBar(_ status: InlineAIStatus) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch status {
            case .loading(let instruction):
                ProgressView()
                    .controlSize(.mini)
                Text("AI 正在思考“\(instruction)”…")
                    .font(.system(size: 10.5))
                    .lineLimit(2)
            case .failure(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(PaperTheme.errorInk)
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(PaperTheme.errorInk)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            case .applied(let message):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.green.opacity(0.85))
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(PaperTheme.mutedInk)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if case .failure = status {
                Button("关闭") {
                    inlineAIStatus = nil
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(PaperTheme.mutedInk)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(0.42))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.black.opacity(0.06), lineWidth: 1)
        )
        .padding(.horizontal, 12)
    }
}
