import AppKit
import Darwin
import SmartStickyCore

/// Non-visual runtime checks that exercise the app's AppKit window controller
/// and drag payload without ordering any window on screen and without using
/// desktop automation. State lives in a temporary directory.
@MainActor
enum SelfTestMode {
    static let flag = "--self-test"

    static func handleCommandLineIfRequested() {
        guard CommandLine.arguments.contains(flag) else { return }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        do {
            let passed = try run()
            print("SELFTEST OK — \(passed) runtime checks passed")
            exit(0)
        } catch {
            fputs("SELFTEST FAILED: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ label: String) throws {
        guard condition() else {
            throw NSError(
                domain: "SmartStickySelfTest",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: label]
            )
        }
    }

    private static func required<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else {
            throw NSError(
                domain: "SmartStickySelfTest",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Missing \(label)"]
            )
        }
        return value
    }

    private static func run() throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
            checks += 1
            try expect(condition(), label)
        }

        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SmartStickySelfTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try NoteStore(storageURL: tempDirectory.appendingPathComponent("state.json"))
        let sourceNoteID = store.createNote()
        let sourceLineID = try required(store.note(sourceNoteID)?.lines.first?.id, "source line")
        store.updateExpression(noteID: sourceNoteID, lineID: sourceLineID, expression: "93")

        // A deliberately off-screen saved frame exercises ScreenGeometry.
        let targetNoteID = store.createNote(
            frame: WindowFrame(x: -50_000, y: -50_000, width: 380, height: 260)
        )
        let targetLineID = try required(store.note(targetNoteID)?.lines.first?.id, "target line")
        store.updateExpression(noteID: targetNoteID, lineID: targetLineID, expression: "1200")
        let referenceLineID = try required(store.addLine(noteID: targetNoteID), "reference line")
        _ = store.addReference(
            targetNoteID: targetNoteID,
            targetLineID: referenceLineID,
            sourceNoteID: sourceNoteID,
            sourceLineID: sourceLineID
        )
        store.updateExpression(
            noteID: targetNoteID,
            lineID: referenceLineID,
            expression: "$1 * 0.13"
        )
        try check(store.results[referenceLineID]?.display == "12.09", "reference calculation")

        let actions = NoteActions(
            tear: { _ in },
            reloadExcelFromClipboard: { _ in },
            bindExcelFile: { _ in },
            refreshExcelFile: { _ in },
            bindExcelLive: { _ in }
        )
        let controller = NoteWindowController(
            store: store,
            noteID: targetNoteID,
            actions: actions
        )
        let panel = try required(controller.testingPanel, "note panel")

        try check(panel.level == .normal, "panel level is normal by default")
        store.setPinned(noteID: targetNoteID, isPinned: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        try check(panel.level == .floating, "pinned panel level is floating")
        store.setPinned(noteID: targetNoteID, isPinned: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        try check(panel.level == .normal, "unpinned panel level is normal")
        try check(panel.canBecomeKey, "panel can become key")
        try check(panel.hidesOnDeactivate == false, "panel stays visible when app deactivates")
        try check(panel.isMovableByWindowBackground, "panel can be dragged by its background")
        try check(panel.styleMask.contains(.resizable), "panel is resizable")
        try check(panel.styleMask.contains(.fullSizeContentView), "panel uses full-size content")
        try check(panel.collectionBehavior.contains(.canJoinAllSpaces), "panel joins all spaces")
        try check(panel.isReleasedWhenClosed == false, "panel is retained while referenced")
        let clampedSize = controller.windowWillResize(
            panel,
            to: NSSize(width: 100, height: 100)
        )
        try check(
            clampedSize.width >= 320 && clampedSize.height >= 180,
            "window resize delegate enforces minimum size"
        )
        try check(panel.contentView != nil, "panel has a hosting content view")

        let visibleScreens = NSScreen.screens.map(\.visibleFrame)
        try check(
            visibleScreens.contains(where: { $0.intersects(panel.frame) }),
            "off-screen saved frame was moved onto a visible screen"
        )

        var movedFrame = panel.frame
        movedFrame.origin.x += 12
        movedFrame.origin.y += 8
        panel.setFrame(movedFrame, display: false)
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        let persisted = try required(store.note(targetNoteID)?.frame, "persisted frame")
        try check(abs(persisted.x - Double(panel.frame.origin.x)) < 0.5, "window move persisted x")
        try check(abs(persisted.y - Double(panel.frame.origin.y)) < 0.5, "window move persisted y")

        // Exercise the exact custom-UTI drag item used by value chips.
        let provider = NSItemProvider(
            object: LineRefItem(noteID: sourceNoteID, lineID: sourceLineID)
        )
        var parsedReference: ValueRef?
        var finished = false
        let accepted = LineRefDrag.firstValueRef(from: [provider]) { reference in
            parsedReference = reference
            finished = true
        }
        try check(accepted, "custom drag payload provider accepted")
        let deadline = Date().addingTimeInterval(2)
        while !finished && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        try check(finished, "custom drag payload loaded")
        try check(parsedReference?.noteID == sourceNoteID, "drag payload source note")
        try check(parsedReference?.lineID == sourceLineID, "drag payload source line")

        let inlinePayload = InlineAnchorPayload(noteID: sourceNoteID, anchorID: UUID())
        try check(
            InlineAnchorPayload(token: inlinePayload.token) == inlinePayload,
            "inline number drag payload round trip"
        )
        let writer = InlineAnchorPasteboardWriter(payload: inlinePayload)
        try check(
            writer.pasteboardPropertyList(forType: InlineAnchorPayload.pasteboardType) as? String
                == inlinePayload.token,
            "inline number pasteboard property list"
        )
        try check(
            InlineAnchorPayload(token: "smartsticky-inline:not-a-uuid") == nil,
            "invalid inline drag payload rejected"
        )
        let calculationPayload = InlineAnchorPayload(
            noteID: sourceNoteID,
            anchorID: UUID(),
            source: .calculation
        )
        try check(
            InlineAnchorPayload(token: calculationPayload.token) == calculationPayload,
            "calculation result drag payload round trip"
        )
        try check(panel.isVisible == false, "self-test did not order any panel on screen")

        controller.closeForDeletion()
        return checks
    }
}
