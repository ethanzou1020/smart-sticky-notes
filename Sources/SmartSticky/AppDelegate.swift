import AppKit
import SwiftUI
import UniformTypeIdentifiers
import KeyboardShortcuts
import SmartStickyCore

extension KeyboardShortcuts.Name {
    static let newNote = Self("newNote", default: .init(.n, modifiers: [.option, .command]))
    static let newExcelNote = Self("newExcelNote", default: .init(.e, modifiers: [.option, .command]))
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let storageURL: URL
    private let stateFileExisted: Bool
    private let store: NoteStore
    private var windows: [UUID: NoteWindowController] = [:]
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var undoMenuItem: NSMenuItem!
    private var settingsWindow: NSWindow?
    private var lastDeletedNoteID: UUID?
    private let startupMessage: String?
    private var livePollTimer: Timer?
    private var livePollInFlight = false

    private lazy var actions: NoteActions = NoteActions(
        tear: { [weak self] noteID in self?.tearNote(noteID) },
        reloadExcelFromClipboard: { [weak self] noteID in
            self?.reloadExcelFromClipboard(noteID: noteID)
        },
        bindExcelFile: { [weak self] noteID in self?.bindExcelFile(noteID: noteID) },
        refreshExcelFile: { [weak self] noteID in self?.refreshExcelFile(noteID: noteID) },
        bindExcelLive: { [weak self] noteID in self?.bindExcelLive(noteID: noteID) }
    )

    override init() {
        let storageURL = NoteStore.defaultStorageURL()
        self.storageURL = storageURL
        self.stateFileExisted = FileManager.default.fileExists(atPath: storageURL.path)

        var startupMessage: String?
        var loadedStore: NoteStore?
        do {
            loadedStore = try NoteStore(storageURL: storageURL)
        } catch {
            let backupURL = storageURL.deletingLastPathComponent()
                .appendingPathComponent("state.corrupt-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).json")
            if FileManager.default.fileExists(atPath: storageURL.path),
               (try? FileManager.default.moveItem(at: storageURL, to: backupURL)) != nil {
                loadedStore = try? NoteStore(storageURL: storageURL)
                startupMessage = "上一份状态文件无法读取，已另存为 \(backupURL.lastPathComponent)，本次以空白状态启动。"
            }
        }
        if loadedStore == nil {
            // A readable empty fallback is better than refusing to launch.
            loadedStore = try? NoteStore(storageURL: storageURL)
        }
        guard let store = loadedStore else {
            fatalError("无法初始化智能便纸签状态：\(storageURL.path)")
        }
        self.store = store
        self.startupMessage = startupMessage
        super.init()
        // Deletion undo is an in-session affordance; do not resurrect a stale
        // undo from a previous run without its associated window identity.
        store.discardUndo()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Repair the recognizable DeepSeek web-chat / display-model mistake
        // from the first manual settings screen. Only UserDefaults change;
        // any saved keychain item is preserved untouched.
        AIConfiguration.migrateLegacyMisconfigurationIfNeeded()
        installMainMenu()
        installStatusItem()
        installHotKey()

        for note in store.state.notes {
            openWindow(for: note.id, focus: false)
        }

        if !stateFileExisted {
            createDesktopNote(centerOnMain: true)
        }
        ensureLivePolling()
        if let startupMessage {
            DispatchQueue.main.async {
                self.showAlert(title: "智能便纸签", message: startupMessage)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        livePollTimer?.invalidate()
        livePollTimer = nil
        store.saveNow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc private func showAbout() {
        showAlert(
            title: "智能便纸签",
            message: "0.2.5 · 自由书写版\n\n一张待在桌面的活便签：像平时一样随便写。句子里拖来的数字和行尾 “=” 算出的结果都是可拖拽的活值；便签默认普通窗口，可用图钉按张钉在最前。行首写 “@AI” 加问题再回车：计算题由 AI 生成算式、本机计算，评价/建议类问题由 AI 直接回答。"
        )
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(store: store)
            let controller = NSHostingController(rootView: view)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 580, height: 660),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "智能便纸签设置"
            window.contentViewController = controller
            window.setContentSize(NSSize(width: 580, height: 660))
            window.center()
            window.isReleasedWhenClosed = false
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    @objc private func newNoteFromMenu() {
        createDesktopNote()
    }

    @objc private func newExcelNoteFromMenu() {
        createExcelNoteFromClipboard()
    }

    @objc private func undoDeleteFromMenu() {
        guard store.undoDelete() else {
            NSSound.beep()
            return
        }
        if let noteID = lastDeletedNoteID {
            openWindow(for: noteID, focus: true)
        }
        lastDeletedNoteID = nil
        ensureLivePolling()
    }

    private func installHotKey() {
        KeyboardShortcuts.onKeyUp(for: .newNote) { [weak self] in
            self?.createDesktopNote()
        }
        KeyboardShortcuts.onKeyUp(for: .newExcelNote) { [weak self] in
            self?.createExcelNoteFromClipboard()
        }
    }

    private func createDesktopNote(centerOnMain: Bool = false) {
        let frame = noteFrame(centerOnMain: centerOnMain)
        let noteID = store.createNote(frame: frame)
        openWindow(for: noteID, focus: true)
    }

    private func noteFrame(
        centerOnMain: Bool,
        size: NSSize = NSSize(width: 380, height: 300)
    ) -> WindowFrame {
        if !centerOnMain {
            let mouse = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
                let visible = screen.visibleFrame
                var origin = NSPoint(x: mouse.x + 16, y: mouse.y + 16 - size.height)
                origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
                origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
                return WindowFrame(
                    x: Double(origin.x),
                    y: Double(origin.y),
                    width: Double(size.width),
                    height: Double(size.height)
                )
            }
        }
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let origin = NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2
            )
            return WindowFrame(
                x: Double(origin.x),
                y: Double(origin.y),
                width: Double(size.width),
                height: Double(size.height)
            )
        }
        return WindowFrame(width: Double(size.width), height: Double(size.height))
    }

    private func openWindow(for noteID: UUID, focus: Bool) {
        guard store.note(noteID) != nil else { return }
        if let existing = windows[noteID] {
            existing.show(focus: focus)
            return
        }
        let controller = NoteWindowController(store: store, noteID: noteID, actions: actions)
        windows[noteID] = controller
        controller.show(focus: focus)
    }

    private func tearNote(_ noteID: UUID) {
        lastDeletedNoteID = noteID
        if let controller = windows.removeValue(forKey: noteID) {
            controller.closeForDeletion()
        }
        store.deleteNote(noteID: noteID)
        ensureLivePolling()
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "智能便纸签") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "签"
            }
            button.toolTip = "智能便纸签"
        }

        let menu = NSMenu()
        menu.delegate = self

        let newItem = NSMenuItem(title: "新建便签", action: #selector(newNoteFromMenu), keyEquivalent: "")
        newItem.target = self
        newItem.setShortcut(for: .newNote)
        menu.addItem(newItem)

        let newExcelItem = NSMenuItem(
            title: "从剪贴板新建表格便签",
            action: #selector(newExcelNoteFromMenu),
            keyEquivalent: ""
        )
        newExcelItem.target = self
        newExcelItem.setShortcut(for: .newExcelNote)
        menu.addItem(newExcelItem)

        menu.addItem(.separator())

        let undoItem = NSMenuItem(title: "撤销删除", action: #selector(undoDeleteFromMenu), keyEquivalent: "")
        undoItem.target = self
        menu.addItem(undoItem)
        self.undoMenuItem = undoItem

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "退出智能便纸签", action: #selector(quitApp), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        self.statusMenu = menu
        self.statusItem = item
        item.menu = menu
        updateMenuState()
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu(title: "智能便纸签")
        appItem.submenu = appMenu

        let about = NSMenuItem(title: "关于智能便纸签", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        appMenu.addItem(about)
        appMenu.addItem(.separator())

        let settings = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())

        let quit = NSMenuItem(title: "退出智能便纸签", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editItem.submenu = editMenu

        func addEdit(_ title: String, _ selector: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = [.command]) {
            let item = NSMenuItem(title: title, action: Selector((selector)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            editMenu.addItem(item)
        }

        addEdit("撤销", "undo:", "z")
        addEdit("重做", "redo:", "z", [.command, .shift])
        editMenu.addItem(.separator())
        addEdit("剪切", "cut:", "x")
        addEdit("复制", "copy:", "c")
        addEdit("粘贴", "paste:", "v")
        addEdit("全选", "selectAll:", "a")

        NSApp.mainMenu = mainMenu
    }

    private func updateMenuState() {
        guard undoMenuItem != nil else { return }
        if store.canUndoDelete {
            let name = store.lastDeletedName ?? "便签"
            undoMenuItem.title = "撤销删除「\(name)」"
            undoMenuItem.isEnabled = true
        } else {
            undoMenuItem.title = "撤销删除"
            undoMenuItem.isEnabled = false
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusMenu {
            updateMenuState()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === statusMenu {
            KeyboardShortcuts.disable(.newNote)
            KeyboardShortcuts.disable(.newExcelNote)
            updateMenuState()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === statusMenu {
            KeyboardShortcuts.enable(.newNote)
            KeyboardShortcuts.enable(.newExcelNote)
        }
    }

    // MARK: - Excel clipboard, file, and live sources

    private func createExcelNoteFromClipboard() {
        guard let table = clipboardTable() else {
            showAlert(
                title: "剪贴板里没有可用的表格",
                message: "先在 Excel 中选中一个矩形区域并复制（⌘C），再重试。剪贴板应包含多行或多列。"
            )
            return
        }
        let frame = noteFrame(centerOnMain: false, size: NSSize(width: 440, height: 330))
        let noteID = store.createExcelNote(table: table, frame: frame, mode: .paste)
        openWindow(for: noteID, focus: true)
    }

    private func reloadExcelFromClipboard(noteID: UUID) {
        guard store.note(noteID) != nil else { return }
        guard let table = clipboardTable() else {
            showAlert(
                title: "剪贴板里没有可用的表格",
                message: "先在 Excel 中复制一个新的矩形选区，再重试。"
            )
            return
        }
        store.updateExcelSnapshot(noteID: noteID, table: table, mode: .paste)
        ensureLivePolling()
    }

    private func clipboardTable() -> TableData? {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            return nil
        }
        let rows = TableParser.parseTSV(text)
        guard rows.count >= 2 || (rows.first?.count ?? 0) >= 2 else { return nil }
        guard let table = TableParser.table(fromTSV: text), table.rowCount >= 1 else {
            return nil
        }
        return table
    }

    private func bindExcelFile(noteID: UUID) {
        guard store.note(noteID) != nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        guard let url = pickXLSXFile() else { return }

        let sheetNames: [String]
        do {
            sheetNames = try ExcelFileReader.sheetNames(at: url)
        } catch {
            showAlert(title: "无法读取 Excel 文件", message: error.localizedDescription)
            return
        }
        guard !sheetNames.isEmpty else {
            showAlert(title: "无法读取 Excel 文件", message: "这个工作簿里没有可读取的工作表。")
            return
        }

        let existing = store.note(noteID)?.excel
        let initialSheet = existing?.sheetName.flatMap { sheetNames.contains($0) ? $0 : nil }
        let initialRange = existing?.mode == .file ? existing?.range : nil
        guard let choice = askSheetAndRange(
            fileName: url.lastPathComponent,
            sheetNames: sheetNames,
            initialSheet: initialSheet,
            initialRange: initialRange
        ) else {
            return
        }

        do {
            let snapshot = try ExcelFileReader.read(
                url: url,
                sheetName: choice.sheet,
                range: choice.range.isEmpty ? nil : choice.range,
                capturedAt: Date()
            )
            store.updateExcelSnapshot(
                noteID: noteID,
                table: snapshot.table,
                mode: .file,
                fileName: snapshot.fileName,
                filePath: snapshot.filePath,
                sheetName: snapshot.sheetName,
                range: snapshot.range
            )
            ensureLivePolling()
        } catch {
            showAlert(title: "无法读取 Excel 文件", message: error.localizedDescription)
        }
    }

    private func refreshExcelFile(noteID: UUID) {
        guard let binding = store.note(noteID)?.excel,
              binding.mode == .file,
              let path = binding.filePath,
              let sheetName = binding.sheetName else {
            showAlert(title: "无法刷新", message: "这张便签还没有绑定 .xlsx 文件。")
            return
        }
        do {
            let snapshot = try ExcelFileReader.read(
                url: URL(fileURLWithPath: path),
                sheetName: sheetName,
                range: binding.range,
                capturedAt: Date()
            )
            store.updateExcelData(noteID: noteID, table: snapshot.table)
        } catch {
            store.setExcelError(noteID: noteID, message: error.localizedDescription)
            showAlert(title: "Excel 文件刷新失败", message: error.localizedDescription)
        }
    }

    private func bindExcelLive(noteID: UUID) {
        guard store.note(noteID) != nil else { return }
        guard ExcelLiveReader.isExcelRunning else {
            showAlert(
                title: "无法绑定实时选区",
                message: "请先打开 Microsoft Excel，并在工作表中选中一个连续的矩形区域（不要选图表等对象），再重试。"
            )
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let selection = try ExcelLiveReader.captureSelection()
                DispatchQueue.main.async {
                    guard let self, self.store.note(noteID) != nil else { return }
                    let ok = self.store.updateExcelSnapshot(
                        noteID: noteID,
                        table: selection.table,
                        mode: .live,
                        fileName: selection.workbookName,
                        sheetName: selection.sheetName,
                        range: selection.range
                    )
                    if ok { self.ensureLivePolling() }
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { [weak self] in
                    self?.showAlert(title: "无法读取当前 Excel 选区", message: message)
                }
            }
        }
    }

    private func pickXLSXFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择 Excel 文件"
        panel.message = "只读取 .xlsx 文件中保存的值，不会修改或写回文件。"
        panel.prompt = "选择"
        panel.allowedContentTypes = [UTType(filenameExtension: "xlsx") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func askSheetAndRange(
        fileName: String,
        sheetNames: [String],
        initialSheet: String?,
        initialRange: String?
    ) -> (sheet: String, range: String)? {
        let alert = NSAlert()
        alert.messageText = "绑定 \(fileName)"
        alert.informativeText = "选择工作表与读取区域。区域留空时读取已用区域；公式单元格使用文件中的保存值。"
        alert.addButton(withTitle: "读取")
        alert.addButton(withTitle: "取消")

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 430, height: 78))

        let sheetLabel = NSTextField(labelWithString: "工作表")
        sheetLabel.alignment = .right
        sheetLabel.frame = NSRect(x: 0, y: 46, width: 64, height: 20)
        let popup = NSPopUpButton(
            frame: NSRect(x: 74, y: 41, width: 350, height: 27),
            pullsDown: false
        )
        popup.addItems(withTitles: sheetNames)
        if let initialSheet, let index = sheetNames.firstIndex(of: initialSheet) {
            popup.selectItem(at: index)
        }

        let rangeLabel = NSTextField(labelWithString: "区域")
        rangeLabel.alignment = .right
        rangeLabel.frame = NSRect(x: 0, y: 10, width: 64, height: 20)
        let rangeField = NSTextField(string: initialRange ?? "")
        rangeField.placeholderString = "A1:F200；留空 = 已用区域"
        rangeField.frame = NSRect(x: 74, y: 6, width: 350, height: 26)

        accessory.addSubview(sheetLabel)
        accessory.addSubview(popup)
        accessory.addSubview(rangeLabel)
        accessory.addSubview(rangeField)
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = rangeField

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let sheet = popup.titleOfSelectedItem ?? sheetNames[0]
        let range = rangeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return (sheet, range)
    }

    // MARK: - Live Excel polling

    private func ensureLivePolling() {
        let hasLiveNotes = store.state.notes.contains { $0.excel?.mode == .live }
        guard hasLiveNotes else {
            livePollTimer?.invalidate()
            livePollTimer = nil
            return
        }
        guard livePollTimer == nil else { return }
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollLiveNotes()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        livePollTimer = timer
        pollLiveNotes()
    }

    private func pollLiveNotes() {
        guard !livePollInFlight else { return }
        let liveNotes: [(UUID, String, String, String)] = store.state.notes.compactMap { note in
            guard let binding = note.excel,
                  binding.mode == .live,
                  let workbook = binding.fileName,
                  let sheet = binding.sheetName,
                  let range = binding.range else {
                return nil
            }
            return (note.id, workbook, sheet, range)
        }
        guard !liveNotes.isEmpty else {
            livePollTimer?.invalidate()
            livePollTimer = nil
            return
        }
        guard ExcelLiveReader.isExcelRunning else {
            for target in liveNotes {
                store.setExcelError(noteID: target.0, message: "Microsoft Excel 没有运行")
            }
            return
        }

        livePollInFlight = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var updates: [(UUID, TableData?, String?)] = []
            for target in liveNotes {
                do {
                    let table = try ExcelLiveReader.read(
                        workbookName: target.1,
                        sheetName: target.2,
                        range: target.3,
                        capturedAt: Date()
                    )
                    updates.append((target.0, table, nil))
                } catch {
                    updates.append((target.0, nil, error.localizedDescription))
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                for (noteID, table, error) in updates {
                    guard self.store.note(noteID)?.excel?.mode == .live else { continue }
                    if let table {
                        if let current = self.store.note(noteID)?.excel?.table,
                           current.hasSameContent(as: table) {
                            self.store.setExcelError(noteID: noteID, message: nil)
                        } else {
                            self.store.updateExcelData(noteID: noteID, table: table)
                        }
                    } else if let error {
                        self.store.setExcelError(noteID: noteID, message: error)
                    }
                }
                self.livePollInFlight = false
            }
        }
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
