import AppKit
import Combine
import SwiftUI
import SmartStickyCore

enum ScreenGeometry {
    static func sanitizedFrame(_ stored: WindowFrame) -> NSRect {
        let width = max(stored.width, 320)
        let height = max(stored.height, 124)
        let proposed = NSRect(x: stored.x, y: stored.y, width: width, height: height)

        let screens = NSScreen.screens
        if let bestScreen = screens.max(by: { a, b in
            a.visibleFrame.intersection(proposed).area < b.visibleFrame.intersection(proposed).area
        }), bestScreen.visibleFrame.intersects(proposed) {
            return clamped(proposed, to: bestScreen.visibleFrame)
        }

        if let main = NSScreen.main ?? screens.first {
            let visible = main.visibleFrame
            let size = NSSize(
                width: min(proposed.width, visible.width),
                height: min(proposed.height, visible.height)
            )
            let centered = NSRect(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
            return clamped(centered, to: visible)
        }
        return proposed
    }

    private static func clamped(_ frame: NSRect, to visible: NSRect) -> NSRect {
        var result = frame
        result.size.width = min(result.size.width, visible.width)
        result.size.height = min(result.size.height, visible.height)
        result.origin.x = min(max(result.origin.x, visible.minX), visible.maxX - result.width)
        result.origin.y = min(max(result.origin.y, visible.minY), visible.maxY - result.height)
        return result
    }

    static func windowFrame(from rect: NSRect) -> WindowFrame {
        WindowFrame(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.width),
            height: Double(rect.height)
        )
    }
}

private extension NSRect {
    var area: CGFloat {
        guard width > 0, height > 0 else { return 0 }
        return width * height
    }
}

final class StickyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class NoteWindowController: NSObject, NSWindowDelegate {
    let noteID: UUID
    private static let minimumSize = NSSize(width: 320, height: 180)

    /// Internal accessor for the app's headless self-test. The panel is never
    /// ordered on screen by that mode.
    var testingPanel: NSPanel? { panel }

    private let store: NoteStore
    private let actions: NoteActions
    private var panel: StickyPanel!
    private var closingForDeletion = false
    private var pinCancellable: AnyCancellable?

    init(store: NoteStore, noteID: UUID, actions: NoteActions) {
        self.store = store
        self.noteID = noteID
        self.actions = actions
        super.init()

        guard let note = store.note(noteID) else { return }
        let frame = ScreenGeometry.sanitizedFrame(note.frame)

        let panel = StickyPanel(
            contentRect: frame,
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = note.displayName
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        // Desktop notes behave like normal windows by default. A note can be
        // pinned per-note from its header when the user wants a reference to
        // stay visible while working in another app.
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = true
        panel.backgroundColor = PaperTheme.nsColor(note.colorIndex)
        panel.hasShadow = true
        panel.minSize = Self.minimumSize
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: .aqua)
        panel.isExcludedFromWindowsMenu = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.delegate = self

        let rootView = NoteView(store: store, noteID: noteID, actions: actions)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
        panel.setFrame(frame, display: false)
        self.panel = panel

        pinCancellable = store.$state
            .map { state in state.notes.first(where: { $0.id == noteID })?.isPinned ?? false }
            .removeDuplicates()
            .sink { [weak self] pinned in
                self?.applyPinState(pinned)
            }

        let sanitized = ScreenGeometry.windowFrame(from: frame)
        if sanitized != note.frame {
            store.updateFrame(noteID: noteID, frame: sanitized)
        }
    }

    func show(focus: Bool) {
        guard let panel else { return }
        if focus {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFront(nil)
        }
    }

    func closeForDeletion() {
        closingForDeletion = true
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    func windowDidMove(_ notification: Notification) {
        persistFrame()
    }

    func windowDidResize(_ notification: Notification) {
        persistFrame()
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(
            width: max(frameSize.width, Self.minimumSize.width),
            height: max(frameSize.height, Self.minimumSize.height)
        )
    }

    private func applyPinState(_ pinned: Bool) {
        guard let panel else { return }
        panel.level = pinned ? .floating : .normal
    }

    private func persistFrame() {
        guard !closingForDeletion, let panel else { return }
        store.updateFrame(noteID: noteID, frame: ScreenGeometry.windowFrame(from: panel.frame))
    }
}
