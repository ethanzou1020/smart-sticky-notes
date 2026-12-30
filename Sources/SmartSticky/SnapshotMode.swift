import AppKit
import SwiftUI
import SmartStickyCore

/// Development-only offscreen renderer used to inspect the actual SwiftUI
/// sticky-note views without showing a window or using desktop automation.
/// It never reads or writes the user's active sticky notes.
@MainActor
enum SnapshotMode {
    static let flag = "--snapshot"

    @discardableResult
    static func handleCommandLineIfRequested() -> Bool {
        let arguments = CommandLine.arguments
        guard let flagIndex = arguments.firstIndex(of: flag) else { return false }
        let outputDirectory: URL
        if flagIndex + 1 < arguments.count {
            outputDirectory = URL(fileURLWithPath: arguments[flagIndex + 1], isDirectory: true)
        } else {
            outputDirectory = URL(fileURLWithPath: "artifacts/snapshots", isDirectory: true)
        }

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        do {
            try renderAll(to: outputDirectory)
            exit(0)
        } catch {
            fputs("SmartSticky snapshot failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func renderAll(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SmartStickySnapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try NoteStore(storageURL: tempDirectory.appendingPathComponent("state.json"))

        // A source note holding numbers typed inside ordinary sentences.
        let sourceNoteID = store.createNote(frame: WindowFrame(width: 350, height: 200))
        _ = store.setBodyText(noteID: sourceNoteID, text: "上周样本量 1200，转化率 13.5%。")
        let sourceNote = try required(store.note(sourceNoteID), "source note")
        let sampleAnchor = try required(sourceNote.numberAnchors.first, "sample anchor")
        let rateAnchor = try required(sourceNote.numberAnchors.last, "rate anchor")

        // The same numbers dropped into prose on another note become live copies.
        let desktopNoteID = store.createNote(frame: WindowFrame(width: 380, height: 300))
        let desktopRuns: [BodyRun] = [
            .literal("本周预计销量 "),
            .link(InlineReference(sourceNoteID: sourceNoteID, sourceAnchorID: sampleAnchor.id)),
            .literal(" 台，参考转化率 "),
            .link(InlineReference(sourceNoteID: sourceNoteID, sourceAnchorID: rateAnchor.id)),
            .literal("。\n\n老客复购率大约 28%，下周复盘。\n\n12,846 + 4900 + 800 + 3500 + 6000 + 1000 =")
        ]
        _ = store.updateBodyRuns(noteID: desktopNoteID, runs: desktopRuns)

        // An Excel note keeps its attached table but the paper is still free-form.
        let tsv = "车型\t样本量\t转化率\nSUV\t10\t20%\nMPV\t20\t30%\nSUV\t30\t\n"
        let table = try required(TableParser.table(fromTSV: tsv), "snapshot table")
        let excelNoteID = store.createExcelNote(
            table: table,
            frame: WindowFrame(width: 440, height: 330)
        )
        _ = store.setBodyText(
            noteID: excelNoteID,
            text: "这一页先记下：SUV 样本量 40，重点看转化率。\n\n数据只是贴在纸边，备注还是随便写。"
        )

        // A line-end result dragged into the next line becomes a live input
        // there, and can itself feed another line-end calculation.
        let resultNoteID = store.createNote(frame: WindowFrame(width: 380, height: 300))
        _ = store.setBodyText(
            noteID: resultNoteID,
            text: "本单采购：6000 + 4000 + 3000 =\n两单预算："
        )
        let resultSource = try required(store.note(resultNoteID), "result source note")
        let resultAnchor = try required(
            resultSource.calculationAnchors.first,
            "result source calculation anchor"
        )
        _ = try required(
            store.insertInlineCalculationReference(
                targetNoteID: resultNoteID,
                atViewIndex: resultSource.bodyViewLength,
                sourceNoteID: resultNoteID,
                sourceCalculationID: resultAnchor.id
            ),
            "snapshot result reference"
        )
        let referencedNote = try required(store.note(resultNoteID), "referenced note")
        _ = store.updateBodyRuns(
            noteID: resultNoteID,
            runs: referencedNote.bodyRuns + [.literal(" × 2 =")]
        )
        store.setPinned(noteID: resultNoteID, isPinned: true)

        let actions = NoteActions(
            tear: { _ in },
            reloadExcelFromClipboard: { _ in },
            bindExcelFile: { _ in },
            refreshExcelFile: { _ in },
            bindExcelLive: { _ in }
        )

        let desktopView = NoteView(
            store: store,
            noteID: desktopNoteID,
            actions: actions
        )
        try render(
            desktopView,
            size: NSSize(width: 380, height: 300),
            to: directory.appendingPathComponent("desktop-note.png")
        )

        let resultView = NoteView(
            store: store,
            noteID: resultNoteID,
            actions: actions
        )
        try render(
            resultView,
            size: NSSize(width: 380, height: 300),
            to: directory.appendingPathComponent("result-reference.png")
        )

        let excelView = NoteView(
            store: store,
            noteID: excelNoteID,
            actions: actions
        )
        try render(
            excelView,
            size: NSSize(width: 440, height: 330),
            to: directory.appendingPathComponent("excel-note.png")
        )
    }

    private static func required<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else {
            throw NSError(
                domain: "SmartStickySnapshot",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Missing \(message)"]
            )
        }
        return value
    }

    private static func render<Content: View>(
        _ view: Content,
        size: NSSize,
        to url: URL
    ) throws {
        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = true
        window.backgroundColor = PaperTheme.nsColor(0)
        window.contentView = hostingView
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))

        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        hostingView.layoutSubtreeIfNeeded()
        hostingView.display()

        guard let representation = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) else {
            throw NSError(
                domain: "SmartStickySnapshot",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Unable to allocate bitmap representation"]
            )
        }
        hostingView.cacheDisplay(in: hostingView.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else {
            throw NSError(
                domain: "SmartStickySnapshot",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Unable to encode PNG"]
            )
        }
        try data.write(to: url, options: .atomic)
        window.close()
    }
}
