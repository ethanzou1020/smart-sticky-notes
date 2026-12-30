import SwiftUI
import SmartStickyCore

struct ExcelSourceBar: View {
    @ObservedObject var store: NoteStore
    let noteID: UUID
    let actions: NoteActions

    @State private var showPreview = false

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        if let binding = store.note(noteID)?.excel {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: binding.mode == .live ? "dot.radiowaves.left.and.right" : "tablecells")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PaperTheme.ink.opacity(0.62))
                    Text(sourceTitle(binding))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PaperTheme.ink.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(sourceTitle(binding))
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showPreview.toggle()
                        }
                    } label: {
                        Image(systemName: showPreview ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(PaperTheme.ink.opacity(0.55))
                    .help(showPreview ? "收起数据预览" : "查看数据预览")

                    Menu {
                        Button("从剪贴板更新数据") {
                            actions.reloadExcelFromClipboard(noteID)
                        }
                        Button("绑定 .xlsx 文件…") {
                            actions.bindExcelFile(noteID)
                        }
                        if binding.mode == .file {
                            Button("刷新文件数据") {
                                actions.refreshExcelFile(noteID)
                            }
                        }
                        Divider()
                        Button("绑定当前 Excel 选区（实时）") {
                            actions.bindExcelLive(noteID)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 20, height: 18)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(PaperTheme.ink.opacity(0.60))
                    .help("数据源操作")
                }

                HStack(spacing: 5) {
                    Text(rowsAndColumns(binding))
                    if binding.capturedAt.timeIntervalSince1970 > 0 {
                        Text("·")
                        Text("取数 \(Self.timeFormatter.string(from: binding.capturedAt))")
                    }
                }
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(PaperTheme.mutedInk.opacity(0.72))

                if let error = binding.lastError, !error.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 8.5))
                        Text(error)
                            .font(.system(size: 10))
                            .lineLimit(2)
                    }
                    .foregroundStyle(PaperTheme.errorInk)
                }

                if showPreview, let table = binding.table {
                    preview(table)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.white.opacity(0.34))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.black.opacity(0.06), lineWidth: 1)
            )
            .padding(.horizontal, 12)
        }
    }

    private func sourceTitle(_ binding: ExcelBinding) -> String {
        switch binding.mode {
        case .paste:
            return "Excel 选区 · 剪贴板快照"
        case .file:
            let file = binding.fileName ?? "xlsx 文件"
            let sheet = binding.sheetName ?? "工作表"
            let range = binding.range.map { "!\($0)" } ?? ""
            return "xlsx 文件（保存值）· \(file) · \(sheet)\(range)"
        case .live:
            let file = binding.fileName ?? "Excel"
            let sheet = binding.sheetName ?? "工作表"
            let range = binding.range.map { "!\($0)" } ?? ""
            return "实时 · \(file) · \(sheet)\(range)"
        }
    }

    private func rowsAndColumns(_ binding: ExcelBinding) -> String {
        guard let table = binding.table else { return "没有数据" }
        return "\(table.rowCount) 行 × \(table.columnCount) 列"
    }

    private func preview(_ table: TableData) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider().opacity(0.5)
            ScrollView(.horizontal, showsIndicators: true) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                    GridRow {
                        ForEach(table.headers.indices, id: \.self) { index in
                            Text(table.headers[index])
                                .fontWeight(.semibold)
                                .foregroundStyle(PaperTheme.ink.opacity(0.78))
                        }
                    }
                    ForEach(Array(table.rows.prefix(4).enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(0..<table.columnCount, id: \.self) { column in
                                Text(cellText(column < row.count ? row[column] : .empty))
                                    .foregroundStyle(PaperTheme.ink.opacity(0.72))
                            }
                        }
                    }
                }
                .font(.system(size: 10, weight: .regular, design: .monospaced))
                .padding(.vertical, 2)
            }
            if table.rowCount > 4 {
                Text("仅预览前 4 行；公式仍对全部 \(table.rowCount) 行计算。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(PaperTheme.mutedInk.opacity(0.70))
            }
        }
    }

    private func cellText(_ cell: TableCell) -> String {
        switch cell {
        case .empty:
            return "—"
        case .text(let value):
            return value.isEmpty ? "—" : value
        case .number(let value):
            if value.isFinite, value.rounded() == value, abs(value) < 1e15 {
                return String(format: "%.0f", value)
            }
            return String(format: "%.6g", value)
        }
    }
}
