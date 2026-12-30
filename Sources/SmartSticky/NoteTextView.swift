import AppKit
import SwiftUI
import SmartStickyCore

private extension NSAttributedString.Key {
    static let smartStickyReferenceID = NSAttributedString.Key("com.ethanzou.smartsticky.referenceID")
    static let smartStickyNumberAnchorID = NSAttributedString.Key("com.ethanzou.smartsticky.numberAnchorID")
}

enum InlineAIStatus: Equatable {
    case loading(String)
    case failure(String)
    case applied(String)
}

enum InlineNoteAppearance {
    static let ink = NSColor(srgbRed: 0.18, green: 0.15, blue: 0.10, alpha: 1)
    static let mutedInk = NSColor(srgbRed: 0.38, green: 0.33, blue: 0.25, alpha: 1)
    static let errorInk = NSColor(srgbRed: 0.69, green: 0.12, blue: 0.10, alpha: 1)
    static let bodyFont = NSFont.systemFont(ofSize: 16, weight: .regular)
    static let numberFont = NSFont.systemFont(ofSize: 16, weight: .semibold)
    static let referenceFont = NSFont.systemFont(ofSize: 15.5, weight: .semibold)
    static let numberHighlight = NSColor(srgbRed: 1.0, green: 0.985, blue: 0.86, alpha: 0.72)

    static let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.paragraphSpacing = 7
        style.lineBreakMode = .byWordWrapping
        return style
    }()

    static var baseAttributes: [NSAttributedString.Key: Any] {
        [
            .font: bodyFont,
            .foregroundColor: ink,
            .paragraphStyle: paragraphStyle
        ]
    }

    static func referenceImage(display: String, broken: Bool) -> (image: NSImage, bounds: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: referenceFont,
            .foregroundColor: broken ? errorInk : ink
        ]
        let string = NSAttributedString(string: display, attributes: attributes)
        let textSize = string.size()
        let imageSize = NSSize(
            width: ceil(textSize.width) + 13,
            height: ceil(textSize.height) + 5
        )
        let image = NSImage(size: imageSize)
        image.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        let rect = NSRect(origin: .zero, size: imageSize).insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5.5, yRadius: 5.5)
        (broken ? NSColor.white.withAlphaComponent(0.30) : NSColor.white.withAlphaComponent(0.62)).setFill()
        path.fill()
        (broken ? errorInk.withAlphaComponent(0.25) : ink.withAlphaComponent(0.16)).setStroke()
        path.lineWidth = 0.8
        path.stroke()
        string.draw(at: NSPoint(x: 6, y: 2.5))
        image.unlockFocus()
        let bounds = NSRect(
            x: 0,
            y: -3,
            width: imageSize.width,
            height: imageSize.height
        )
        return (image, bounds)
    }

    static func dragImage(display: String) -> NSImage {
        let string = NSAttributedString(
            string: display,
            attributes: [.font: numberFont, .foregroundColor: ink]
        )
        let textSize = string.size()
        let size = NSSize(width: ceil(textSize.width) + 14, height: ceil(textSize.height) + 8)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.withAlphaComponent(0.90).setFill()
        NSBezierPath(
            roundedRect: NSRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75),
            xRadius: 6,
            yRadius: 6
        ).fill()
        string.draw(at: NSPoint(x: 7, y: 4))
        image.unlockFocus()
        return image
    }
}

/// NSTextView subclass that keeps prose fully editable while recognizing
/// numeric tokens as native drag sources and accepting live references at
/// arbitrary character insertion points.
final class InlineNoteTextView: NSTextView {
    var noteID: UUID?
    var numberAnchors: [NumberAnchor] = []
    var inlineCalculations: [InlineCalculation] = []
    var onInsertInlineReference: ((InlineAnchorPayload, Int) -> Bool)?
    var onInlineAIRequest: (() -> Bool)?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        isEditable = true
        isSelectable = true
        allowsUndo = true
        usesFindBar = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        backgroundColor = .clear
        textColor = InlineNoteAppearance.ink
        insertionPointColor = InlineNoteAppearance.ink
        selectedTextAttributes = [
            .backgroundColor: NSColor(srgbRed: 0.36, green: 0.55, blue: 0.72, alpha: 0.28)
        ]
        font = InlineNoteAppearance.bodyFont
        defaultParagraphStyle = InlineNoteAppearance.paragraphStyle
        typingAttributes = InlineNoteAppearance.baseAttributes
        textContainerInset = NSSize(width: 15, height: 10)
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        textContainer?.heightTracksTextView = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        registerForDraggedTypes([InlineAnchorPayload.pasteboardType])
    }

    func updateNumberAnchors(_ anchors: [NumberAnchor]) {
        numberAnchors = anchors
    }

    func updateInlineCalculations(_ calculations: [InlineCalculation]) {
        inlineCalculations = calculations
        needsDisplay = true
    }

    override func insertNewline(_ sender: Any?) {
        if onInlineAIRequest?() == true {
            return
        }
        super.insertNewline(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawInlineCalculations(in: dirtyRect)
    }

    private func drawInlineCalculations(in dirtyRect: NSRect) {
        guard !inlineCalculations.isEmpty else { return }
        for calculation in inlineCalculations {
            guard let appearance = calculationAppearance(for: calculation) else { continue }
            let pillRect = appearance.pillRect
            guard pillRect.intersects(dirtyRect) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: bounds).addClip()
            NSColor.white.withAlphaComponent(appearance.isValid ? 0.58 : 0.34).setFill()
            let path = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
            path.fill()
            (appearance.isValid ? InlineNoteAppearance.ink.withAlphaComponent(0.12)
                : InlineNoteAppearance.errorInk.withAlphaComponent(0.24)).setStroke()
            path.lineWidth = 0.8
            path.stroke()
            appearance.string.draw(at: appearance.textOrigin)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func calculationAppearance(
        for calculation: InlineCalculation
    ) -> (string: NSAttributedString, pillRect: NSRect, textOrigin: NSPoint, isValid: Bool)? {
        guard let layoutManager, let textContainer, let storage = textStorage,
              calculation.equalsUTF16Location >= 0,
              calculation.equalsUTF16Location < storage.length else { return nil }
        let characterRange = NSRange(location: calculation.equalsUTF16Location, length: 1)
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: characterRange,
            actualCharacterRange: nil
        )
        guard glyphRange.length > 0 else { return nil }
        var equalsRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        guard !equalsRect.isEmpty else { return nil }
        equalsRect.origin.x += textContainerOrigin.x
        equalsRect.origin.y += textContainerOrigin.y
        let isValid = calculation.result.error == nil && calculation.result.isUsableValue
        let display = isValid ? calculation.result.display : "算式有误"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: isValid
                ? NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
                : NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: isValid ? InlineNoteAppearance.ink : InlineNoteAppearance.errorInk
        ]
        let string = NSAttributedString(string: display, attributes: attributes)
        let textSize = string.size()
        let origin = NSPoint(
            x: equalsRect.maxX + 10,
            y: equalsRect.midY - textSize.height / 2
        )
        let pillRect = NSRect(
            x: origin.x - 6,
            y: origin.y - 3,
            width: textSize.width + 12,
            height: textSize.height + 6
        )
        return (string, pillRect, origin, isValid)
    }

    private func draggableCalculation(at event: NSEvent) -> InlineCalculation? {
        let point = convert(event.locationInWindow, from: nil)
        return inlineCalculations.first { calculation in
            guard calculation.result.error == nil, calculation.result.isUsableValue,
                  let appearance = calculationAppearance(for: calculation) else { return false }
            return appearance.pillRect.contains(point)
        }
    }

    private func numberStatus(at event: NSEvent) -> (anchor: NumberAnchor, index: Int)? {
        guard let layoutManager, let textContainer, let storage = textStorage,
              storage.length > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let containerPoint = NSPoint(
            x: point.x - textContainerOrigin.x,
            y: point.y - textContainerOrigin.y
        )
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let glyphRect = layoutManager
            .boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        guard glyphRect.insetBy(dx: -1.5, dy: -1.5).contains(point) else { return nil }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard let anchor = numberAnchors.first(where: {
            charIndex >= $0.utf16Location && charIndex < $0.utf16Location + $0.utf16Length
        }) else {
            return nil
        }
        return (anchor, charIndex)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let calculation = draggableCalculation(at: event) {
            window?.makeFirstResponder(self)
            if let storage = textStorage {
                let afterEquals = min(calculation.equalsUTF16Location + 1, storage.length)
                setSelectedRange(NSRange(location: afterEquals, length: 0))
            }
            let startPoint = convert(event.locationInWindow, from: nil)
            while let next = window?.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ) {
                if next.type == .leftMouseUp {
                    return
                }
                let point = convert(next.locationInWindow, from: nil)
                if hypot(point.x - startPoint.x, point.y - startPoint.y) >= 4 {
                    beginCalculationDrag(calculation: calculation, event: next, at: point)
                    return
                }
            }
            return
        }
        guard event.clickCount == 1, let status = numberStatus(at: event) else {
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: status.index, length: 0))
        let startPoint = convert(event.locationInWindow, from: nil)
        while let next = window?.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp],
            until: .distantFuture,
            inMode: .eventTracking,
            dequeue: true
        ) {
            if next.type == .leftMouseUp {
                return
            }
            let point = convert(next.locationInWindow, from: nil)
            if hypot(point.x - startPoint.x, point.y - startPoint.y) >= 4 {
                beginNumberDrag(anchor: status.anchor, event: next, at: point)
                return
            }
        }
    }

    private func beginNumberDrag(anchor: NumberAnchor, event: NSEvent, at point: NSPoint) {
        guard let noteID else { return }
        let payload = InlineAnchorPayload(noteID: noteID, anchorID: anchor.id)
        beginValueDrag(payload: payload, display: anchor.rawText, event: event, at: point)
    }

    private func beginCalculationDrag(
        calculation: InlineCalculation,
        event: NSEvent,
        at point: NSPoint
    ) {
        guard let noteID else { return }
        let payload = InlineAnchorPayload(
            noteID: noteID,
            anchorID: calculation.id,
            source: .calculation
        )
        beginValueDrag(
            payload: payload,
            display: calculation.result.display,
            event: event,
            at: point
        )
    }

    private func beginValueDrag(
        payload: InlineAnchorPayload,
        display: String,
        event: NSEvent,
        at point: NSPoint
    ) {
        let item = NSDraggingItem(
            pasteboardWriter: InlineAnchorPasteboardWriter(payload: payload)
        )
        let image = InlineNoteAppearance.dragImage(display: display)
        let frame = NSRect(
            x: point.x - image.size.width / 2,
            y: point.y - image.size.height / 2,
            width: image.size.width,
            height: image.size.height
        )
        item.setDraggingFrame(frame, contents: image)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        InlineAnchorPayload(pasteboard: sender.draggingPasteboard) == nil
            ? super.draggingEntered(sender)
            : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        InlineAnchorPayload(pasteboard: sender.draggingPasteboard) == nil
            ? super.draggingUpdated(sender)
            : .copy
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        InlineAnchorPayload(pasteboard: sender.draggingPasteboard) == nil
            ? super.prepareForDragOperation(sender)
            : true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let payload = InlineAnchorPayload(pasteboard: sender.draggingPasteboard) else {
            return super.performDragOperation(sender)
        }
        let point = convert(sender.draggingLocation, from: nil)
        let index = characterIndexForInsertion(at: point)
        window?.makeFirstResponder(self)
        return onInsertInlineReference?(payload, index) ?? false
    }
}

/// SwiftUI wrapper around the native editor. The coordinator is the boundary
/// between rich editable text and the persisted text/reference-run model.
struct NoteTextView: NSViewRepresentable {
    @ObservedObject var store: NoteStore
    let noteID: UUID
    @Binding var inlineAIStatus: InlineAIStatus?

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, noteID: noteID, inlineAIStatus: $inlineAIStatus)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView(frame: .zero)
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false

        // Build the TextKit 1 stack explicitly. Passing a nil container to
        // NSTextView creates a view without a text storage, which accepts
        // focus but can neither display nor edit text.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        let textView = InlineNoteTextView(frame: .zero, textContainer: container)
        scrollView.documentView = textView
        context.coordinator.attach(to: scrollView, textView: textView)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.applyStoreStateIfNeeded()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private struct AppliedState: Equatable {
            let runs: [BodyRun]
            let anchors: [NumberAnchor]
            let values: [UUID: InlineValue]
        }

        private let store: NoteStore
        private let noteID: UUID
        private var inlineAIStatus: Binding<InlineAIStatus?>
        private weak var textView: InlineNoteTextView?
        private var referenceMap: [UUID: InlineReference] = [:]
        private var lastAppliedState: AppliedState?
        private var isApplyingStoreState = false
        private var isApplyingLocalEdit = false
        private var pendingSelectionAfterReference: UUID?
        private var inlineAITask: Task<Void, Never>?
        private var inlineAIRequestID = UUID()

        init(store: NoteStore, noteID: UUID, inlineAIStatus: Binding<InlineAIStatus?>) {
            self.store = store
            self.noteID = noteID
            self.inlineAIStatus = inlineAIStatus
        }

        func attach(to scrollView: NSScrollView, textView: InlineNoteTextView) {
            self.textView = textView
            textView.noteID = noteID
            textView.delegate = self
            textView.onInlineAIRequest = { [weak self] in
                self?.beginInlineAIRequest() ?? false
            }
            textView.onInsertInlineReference = { [weak self, weak textView] payload, index in
                guard let self, let textView else { return false }
                let referenceID: UUID?
                switch payload.source {
                case .number:
                    referenceID = self.store.insertInlineReference(
                        targetNoteID: self.noteID,
                        atViewIndex: index,
                        sourceNoteID: payload.noteID,
                        sourceAnchorID: payload.anchorID
                    )
                case .calculation:
                    referenceID = self.store.insertInlineCalculationReference(
                        targetNoteID: self.noteID,
                        atViewIndex: index,
                        sourceNoteID: payload.noteID,
                        sourceCalculationID: payload.anchorID
                    )
                }
                guard let referenceID else {
                    return false
                }
                self.pendingSelectionAfterReference = referenceID
                DispatchQueue.main.async { [weak self, weak textView] in
                    self?.applyStoreStateIfNeeded()
                    if let textView { textView.window?.makeFirstResponder(textView) }
                }
                return true
            }
            applyStoreStateIfNeeded(force: true)
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                window.makeFirstResponder(textView)
            }
        }

        func applyStoreStateIfNeeded(force: Bool = false) {
            guard !isApplyingLocalEdit, let note = store.note(noteID) else { return }
            let state = makeAppliedState(note)
            if !force, let lastAppliedState {
                if state.runs != lastAppliedState.runs {
                    rebuild(note: note, state: state)
                } else if state.anchors != lastAppliedState.anchors
                            || state.values != lastAppliedState.values {
                    adoptStateWithoutRebuild(note: note, state: state)
                }
                return
            }
            rebuild(note: note, state: state)
        }

        private func makeAppliedState(_ note: StickyNote) -> AppliedState {
            var values: [UUID: InlineValue] = [:]
            for run in note.bodyRuns {
                if let reference = run.reference {
                    values[reference.id] = store.inlineValue(for: reference)
                }
            }
            return AppliedState(runs: note.bodyRuns, anchors: note.numberAnchors, values: values)
        }

        private func rebuild(note: StickyNote, state: AppliedState) {
            guard let textView, let storage = textView.textStorage else { return }
            isApplyingStoreState = true
            defer { isApplyingStoreState = false }

            let previousSelection = textView.selectedRange()
            referenceMap = [:]
            for run in note.bodyRuns {
                if let reference = run.reference {
                    referenceMap[reference.id] = reference
                }
            }
            let attributed = NSMutableAttributedString()
            for run in note.bodyRuns {
                switch run.kind {
                case .text:
                    attributed.append(
                        NSAttributedString(
                            string: run.text,
                            attributes: InlineNoteAppearance.baseAttributes
                        )
                    )
                case .reference:
                    guard let reference = run.reference else { continue }
                    let value = store.inlineValue(for: reference)
                    let appearance = InlineNoteAppearance.referenceImage(
                        display: value.display,
                        broken: value.isBroken
                    )
                    let attachment = NSTextAttachment()
                    attachment.image = appearance.image
                    attachment.bounds = appearance.bounds
                    var attributes = InlineNoteAppearance.baseAttributes
                    attributes[.attachment] = attachment
                    attributes[.smartStickyReferenceID] = reference.id.uuidString
                    attributed.append(
                        NSAttributedString(
                            string: InlineNumberScanner.attachmentString,
                            attributes: attributes
                        )
                    )
                }
            }
            storage.setAttributedString(attributed)
            textView.typingAttributes = InlineNoteAppearance.baseAttributes
            textView.updateNumberAnchors(note.numberAnchors)
            applyNumberHighlight(to: textView)
            refreshInlineCalculations(for: note, to: textView)
            let length = storage.length
            var selection: NSRange
            if let pending = pendingSelectionAfterReference,
               let location = Self.viewLocation(of: pending, in: note.bodyRuns) {
                selection = NSRange(location: min(location, length), length: 0)
                pendingSelectionAfterReference = nil
            } else {
                selection = NSRange(
                    location: min(previousSelection.location, length),
                    length: min(previousSelection.length, max(0, length - min(previousSelection.location, length)))
                )
            }
            textView.setSelectedRange(selection)
            lastAppliedState = state
        }

        private func adoptStateWithoutRebuild(note: StickyNote, state: AppliedState) {
            guard let textView else { return }
            referenceMap = [:]
            for run in note.bodyRuns {
                if let reference = run.reference {
                    referenceMap[reference.id] = reference
                }
            }
            textView.updateNumberAnchors(note.numberAnchors)
            applyNumberHighlight(to: textView)
            refreshReferenceAttachments(to: textView)
            refreshInlineCalculations(for: note, to: textView)
            lastAppliedState = state
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingStoreState, !isApplyingLocalEdit, let textView else { return }
            isApplyingLocalEdit = true
            defer { isApplyingLocalEdit = false }
            let runs = serialize(textView)
            _ = store.updateBodyRuns(noteID: noteID, runs: runs)
            guard let updated = store.note(noteID) else { return }
            let state = makeAppliedState(updated)
            textView.updateNumberAnchors(updated.numberAnchors)
            applyNumberHighlight(to: textView)
            refreshReferenceAttachments(to: textView)
            refreshInlineCalculations(for: updated, to: textView)
            lastAppliedState = state
        }

        private func refreshInlineCalculations(
            for note: StickyNote,
            to textView: InlineNoteTextView
        ) {
            textView.updateInlineCalculations(store.inlineCalculations(noteID: note.id))
        }

        // MARK: - Inline @AI command

        /// Invoked for Return. If the caret is at the end of a line beginning
        /// with `@AI` or `#AI`, consume the keystroke and call the model.
        private func beginInlineAIRequest() -> Bool {
            guard let textView, let storage = textView.textStorage else { return false }
            let selection = textView.selectedRange()
            guard selection.length == 0, selection.location <= storage.length else { return false }
            let nsText = storage.string as NSString
            guard nsText.length > 0 else { return false }
            let rawLineRange = nsText.lineRange(
                for: NSRange(location: min(selection.location, nsText.length), length: 0)
            )
            var contentRange = rawLineRange
            if contentRange.length > 0,
               nsText.character(at: NSMaxRange(contentRange) - 1) == 0x0A {
                contentRange.length -= 1
            }
            if contentRange.length > 0,
               nsText.character(at: NSMaxRange(contentRange) - 1) == 0x0D {
                contentRange.length -= 1
            }
            guard selection.location >= NSMaxRange(contentRange) else { return false }
            let line = nsText.substring(with: contentRange)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            guard lower.hasPrefix("@ai") || lower.hasPrefix("#ai") else { return false }
            let afterPrefix = String(trimmed.dropFirst(3))
            if let first = afterPrefix.unicodeScalars.first {
                let value = first.value
                let isASCIIWord = (value >= 48 && value <= 57)
                    || (value >= 65 && value <= 90)
                    || (value >= 97 && value <= 122)
                    || value == 95
                if isASCIIWord { return false }
            }
            let separators = CharacterSet.whitespacesAndNewlines
                .union(CharacterSet(charactersIn: ":：,，、"))
            let instruction = afterPrefix.trimmingCharacters(in: separators)
            guard !instruction.isEmpty else {
                inlineAIStatus.wrappedValue = .failure("在 @AI（或 #AI）后面写清楚要算什么，再按回车。")
                return true
            }

            let metadata = AIConfiguration.loadWithoutReadingKey()
            guard !metadata.apiKey.isEmpty,
                  metadata.endpointURL != nil,
                  !metadata.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                inlineAIStatus.wrappedValue = .failure(
                    "AI 尚未配置：请在菜单栏「设置…」里选择服务商并粘贴 API Key 后保存。"
                )
                return true
            }
            let configuration = AIConfiguration.load()
            guard configuration.isConfigured else {
                inlineAIStatus.wrappedValue = .failure(AIClientError.notConfigured.localizedDescription)
                return true
            }
            guard let note = store.note(noteID) else { return true }
            let noteText = renderedText(forAI: note)
            let request = AIInlineRequest(instruction: instruction, noteText: noteText)
            let requestID = UUID()
            inlineAIRequestID = requestID
            inlineAITask?.cancel()
            inlineAIStatus.wrappedValue = .loading(instruction)
            inlineAITask = Task { @MainActor [weak self] in
                do {
                    let plan = try await AIClient(configuration: configuration).translateInline(request)
                    guard let self, self.inlineAIRequestID == requestID else { return }
                    let replacement: String
                    let message: String
                    switch plan {
                    case .formula(let rawExpression):
                        let normalized = InlineCalculationDetector
                            .normalizeExpressionForEvaluation(rawExpression)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if let validation = InlineAIExpressionValidator.validate(
                            expression: normalized,
                            sourceText: noteText
                        ) {
                            self.inlineAIStatus.wrappedValue = .failure(validation)
                            return
                        }
                        let preview = self.store.evaluateInlineExpression(normalized)
                        if let error = preview.error, !error.isEmpty {
                            self.inlineAIStatus.wrappedValue = .failure("AI 返回的算式无法计算：\(error)")
                            return
                        }
                        replacement = normalized + " ="
                        message = "已由 AI 生成算式，结果已在行尾显示。"
                    case .answer(let rawAnswer):
                        let answer = rawAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let validation = InlineAIAnswerValidator.validate(answer) {
                            self.inlineAIStatus.wrappedValue = .failure(validation)
                            return
                        }
                        let prompt = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        replacement = prompt + "\nAI：" + answer
                        message = "AI 回答已写入便签。"
                    }
                    guard let tv = self.textView,
                          let currentStorage = tv.textStorage,
                          NSMaxRange(contentRange) <= currentStorage.length,
                          (currentStorage.string as NSString).substring(with: contentRange) == line else {
                        self.inlineAIStatus.wrappedValue = .failure("原句已改动，本次 AI 结果没有写入。")
                        return
                    }
                    guard self.replaceText(in: tv, range: contentRange, with: replacement) else {
                        self.inlineAIStatus.wrappedValue = .failure("无法替换这句请求，请手动重试。")
                        return
                    }
                    self.inlineAIStatus.wrappedValue = .applied(message)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                        if self?.inlineAIStatus.wrappedValue == .applied(message) {
                            self?.inlineAIStatus.wrappedValue = nil
                        }
                    }
                } catch {
                    guard let self, self.inlineAIRequestID == requestID else { return }
                    self.inlineAIStatus.wrappedValue = .failure(error.localizedDescription)
                }
            }
            return true
        }

        private func renderedText(forAI note: StickyNote) -> String {
            var result = ""
            for run in note.bodyRuns {
                switch run.kind {
                case .text:
                    result += run.text
                case .reference:
                    if let reference = run.reference {
                        let value = store.inlineValue(for: reference)
                        result += value.isBroken ? "[引用已失效]" : value.display
                    }
                }
            }
            return result
        }

        @discardableResult
        private func replaceText(
            in textView: InlineNoteTextView,
            range: NSRange,
            with replacement: String
        ) -> Bool {
            guard let storage = textView.textStorage,
                  NSMaxRange(range) <= storage.length,
                  textView.shouldChangeText(in: range, replacementString: replacement) else {
                return false
            }
            storage.replaceCharacters(in: range, with: replacement)
            textView.didChangeText()
            let newLocation = range.location + (replacement as NSString).length
            textView.setSelectedRange(NSRange(location: newLocation, length: 0))
            return true
        }

        private func sanitizeReferenceAttributes(in storage: NSTextStorage) {
            let full = NSRange(location: 0, length: storage.length)
            let nsString = storage.string as NSString
            storage.enumerateAttribute(.smartStickyReferenceID, in: full, options: []) { value, range, _ in
                guard value != nil else { return }
                for index in range.location..<(range.location + range.length) {
                    if nsString.character(at: index) != 0xFFFC {
                        storage.removeAttribute(
                            .smartStickyReferenceID,
                            range: NSRange(location: index, length: 1)
                        )
                    }
                }
            }
        }

        private func applyNumberHighlight(to textView: InlineNoteTextView) {
            guard let storage = textView.textStorage else { return }
            sanitizeReferenceAttributes(in: storage)
            let full = NSRange(location: 0, length: storage.length)
            guard full.length > 0 else { return }
            for key in [
                NSAttributedString.Key.backgroundColor,
                .smartStickyNumberAnchorID,
                .underlineStyle,
                .underlineColor
            ] {
                storage.removeAttribute(key, range: full)
            }
            storage.addAttributes(
                [
                    .font: InlineNoteAppearance.bodyFont,
                    .foregroundColor: InlineNoteAppearance.ink
                ],
                range: full
            )
            for anchor in textView.numberAnchors {
                let range = NSRange(location: anchor.utf16Location, length: anchor.utf16Length)
                guard range.location >= 0, range.location + range.length <= full.length else { continue }
                storage.addAttributes(
                    [
                        .font: InlineNoteAppearance.numberFont,
                        .foregroundColor: InlineNoteAppearance.ink,
                        .backgroundColor: InlineNoteAppearance.numberHighlight,
                        .smartStickyNumberAnchorID: anchor.id.uuidString
                    ],
                    range: range
                )
            }
            textView.needsDisplay = true
        }

        private func refreshReferenceAttachments(to textView: NSTextView) {
            guard let storage = textView.textStorage, let layoutManager = textView.layoutManager else { return }
            let full = NSRange(location: 0, length: storage.length)
            var referencesToRefresh: [InlineReference] = []
            storage.enumerateAttribute(.smartStickyReferenceID, in: full, options: []) { value, range, _ in
                guard let raw = value as? String,
                      let id = UUID(uuidString: raw),
                      range.length == 1,
                      let reference = self.referenceMap[id] else { return }
                referencesToRefresh.append(reference)
            }
            for reference in referencesToRefresh {
                guard let idString = Optional(reference.id.uuidString),
                      let range = Self.range(ofReference: idString, in: storage) else { continue }
                let value = store.inlineValue(for: reference)
                let appearance = InlineNoteAppearance.referenceImage(
                    display: value.display,
                    broken: value.isBroken
                )
                if let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment {
                    attachment.image = appearance.image
                    attachment.bounds = appearance.bounds
                }
            }
            if full.length > 0 {
                layoutManager.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
            }
            textView.needsDisplay = true
        }

        private static func range(ofReference id: String, in storage: NSTextStorage) -> NSRange? {
            var found: NSRange?
            storage.enumerateAttribute(
                .smartStickyReferenceID,
                in: NSRange(location: 0, length: storage.length),
                options: []
            ) { value, range, stop in
                if (value as? String) == id {
                    found = range
                    stop.pointee = true
                }
            }
            return found
        }

        private func serialize(_ textView: NSTextView) -> [BodyRun] {
            guard let storage = textView.textStorage else { return [] }
            let nsString = storage.string as NSString
            let length = nsString.length
            var runs: [BodyRun] = []
            var textStart = 0
            var index = 0
            var seen = Set<UUID>()
            while index < length {
                var reference: InlineReference?
                if nsString.character(at: index) == 0xFFFC,
                   let raw = storage.attribute(.smartStickyReferenceID, at: index, effectiveRange: nil) as? String,
                   let id = UUID(uuidString: raw),
                   let mapped = referenceMap[id] {
                    reference = mapped
                }
                if let mapped = reference {
                    if index > textStart {
                        runs.append(.literal(nsString.substring(with: NSRange(location: textStart, length: index - textStart))))
                    }
                    var reference = mapped
                    if seen.contains(reference.id) {
                        reference = InlineReference(
                            sourceNoteID: reference.sourceNoteID,
                            sourceAnchorID: reference.sourceAnchorID
                        )
                        referenceMap[reference.id] = reference
                        storage.addAttribute(
                            .smartStickyReferenceID,
                            value: reference.id.uuidString,
                            range: NSRange(location: index, length: 1)
                        )
                    }
                    seen.insert(reference.id)
                    runs.append(.link(reference))
                    index += 1
                    textStart = index
                } else {
                    index += 1
                }
            }
            if textStart < length {
                runs.append(.literal(nsString.substring(with: NSRange(location: textStart, length: length - textStart))))
            }
            return runs
        }

        private static func viewLocation(of referenceID: UUID, in runs: [BodyRun]) -> Int? {
            var offset = 0
            for run in runs {
                switch run.kind {
                case .text:
                    offset += (run.text as NSString).length
                case .reference:
                    if run.reference?.id == referenceID {
                        return offset + 1
                    }
                    offset += 1
                }
            }
            return nil
        }
    }
}
