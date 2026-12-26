import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, WelcomeDelegate {
    private var splash: NSWindow?
    private var splashMonitor: Any?
    private var splashStatus: NSTextField?
    private var mainWindow: NSWindow?
    private let welcome = WelcomeViewController()
    private var editors: [EditorWindowController] = []
    private var settingsWindow: NSWindow?
    private var cloneSheet: CloneWindowController?
    private var updateButton: NSButton?
    private var lightEditors: [FileWindow] = []
    private var pendingURLs: [URL] = []
    private var launched = false

    private var currentVersion: String { AppUpdate.shared.currentVersion }

    func applicationDidFinishLaunching(_ notification: Notification) {
        showSplash()
        splashStep("Checking previous session")
        PluginGuard.install()
        PluginDev.cleanUp()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { Recovery.offer(); RefactorRecovery.offer(); Updater.reportRestored() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { LocalHistory.pruneAll() }
        ButtonHover.install()
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { _ in MenuKeys.apply() }
        EditorWindowController.installSplitHooks()
        TabItemView.droppedOutside = { [weak self] tab, point in
            guard let url = tab.url, let editor = tab.window?.windowController as? EditorWindowController else { return }
            let inside = tab.window?.frame.contains(point) == true
            if inside { return }
            if NativePlugins.active.contains(where: { $0.opensFiles }) {
                if let error = editor.saveAll() { return editor.showError(error) }
                editor.closeTab(url)
                self?.openLight(url)
            } else {
                editor.openRight(url)
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(appUpdateChanged), name: .appUpdateChanged, object: nil)
        AppUpdate.shared.check()
        KeyBindings.install()
        splashStep("Installing bundled plugins")
        PluginStore.installBundled { [weak self] in
            PluginStore.retireBuiltIn()
            var pending = ["Refreshing plugin catalog", "Verifying plugins"]
            let finished: (String) -> Void = { step in
                pending.removeAll { $0 == step }
                self?.splashStep(pending.first ?? "Ready")
            }
            self?.splashStep(pending[0])
            PluginStore.refreshCatalog { finished("Refreshing plugin catalog") }
            NativePlugins.prewarm { finished("Verifying plugins") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.finishLaunch() }
    }

    private func finishLaunch() {
        guard !launched else { return }
        splashStep("Ready")
        if let monitor = splashMonitor { NSEvent.removeMonitor(monitor) }
        splashMonitor = nil
        splash?.orderOut(nil)
        splash = nil
        splashStatus = nil
        showMainWindow()
        launched = true
        RelaunchSession.restore(RelaunchSession.take()) { self.openEditor($0) }
        PluginStore.startPeriodicCheck()
        let urls = pendingURLs
        pendingURLs = []
        urls.forEach(openFromFinder)
    }

    @objc private func appUpdateChanged() {
        let update = AppUpdate.shared
        updateButton?.isHidden = update.latest == nil
        updateButton?.isEnabled = !update.installing
        updateButton?.toolTip = update.installing ? "インストール中…" : "アップデート"
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let center = ProcessCenter.shared
        if !center.criticalTitles.isEmpty {
            let alert = NSAlert()
            alert.messageText = "アップデートを置き換えています"
            alert.informativeText = "途中で終了すると、アップデートが完了しません。終わるまで待ちますか？"
            alert.addButton(withTitle: "終わるまで待つ")
            alert.addButton(withTitle: "今すぐ終了")
            alert.addButton(withTitle: "キャンセル")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                center.whenIdle([.critical]) { center.quit { sender.reply(toApplicationShouldTerminate: true) } }
                return .terminateLater
            case .alertSecondButtonReturn: break
            default: return .terminateCancel
            }
        }
        guard center.needsQuitWait else { return .terminateNow }
        center.quit { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        editors.forEach { $0.saveAll() }
        lightEditors.forEach { $0.save() }
        PluginGuard.cleanExit()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard launched else {
            pendingURLs += urls
            return
        }
        urls.forEach(openFromFinder)
    }

    private func openFromFinder(_ url: URL) {
        NSApp.activate(ignoringOtherApps: true)
        if let project = askSaveProject(Project(name: url.lastPathComponent, path: url.path)) { openEditor(project) }
    }

    func openLight(_ url: URL) {
        if let existing = lightEditors.first(where: { $0.documentURL.standardizedFileURL == url.standardizedFileURL }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        guard let editor = NativePlugins.fileWindow(for: url) else { return }
        editor.onClose = { [weak self, weak editor] in
            guard let self else { return }
            self.lightEditors.removeAll { $0 === editor }
            if self.editors.isEmpty, self.lightEditors.isEmpty { self.showWelcome() }
        }
        lightEditors.append(editor)
        editor.showWindow(nil)
        closeWelcome()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func showSplash() {
        guard let url = Bundle.main.url(forResource: "interpolate", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return }
        let pixels = image.representations.first.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size
        let size = NSSize(width: pixels.width / 2, height: pixels.height / 2)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSImageView(frame: NSRect(origin: .zero, size: size))
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown
        let status = NSTextField(labelWithString: "")
        status.font = .systemFont(ofSize: 8)
        status.textColor = NSColor(white: 0.55, alpha: 1)
        status.frame = NSRect(x: 8, y: 6, width: size.width - 16, height: 12)
        status.autoresizingMask = [.width, .maxYMargin]
        view.addSubview(status)
        splashStatus = status
        window.contentView = view
        window.level = .floating
        window.center()
        window.makeKeyAndOrderFront(nil)
        splash = window
        splashMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            self?.finishLaunch()
            return event
        }
    }

    private func splashStep(_ text: String) {
        splashStatus?.stringValue = text
    }

    private func showMainWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.title = "\(appName) v\(currentVersion)"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 420)
        welcome.delegate = self
        window.contentViewController = welcome
        window.setContentSize(NSSize(width: 900, height: 600))
        window.addTitlebarAccessoryViewController(makeToolbarAccessory())
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        mainWindow = window
    }

    private func showWelcome() {
        guard let window = mainWindow else { return showMainWindow() }
        window.makeKeyAndOrderFront(nil)
    }

    private func closeWelcome() {
        guard let window = mainWindow else { return }
        mainWindow = nil
        updateButton = nil
        window.delegate = nil
        window.orderOut(nil)
        window.close()
        window.contentViewController = nil
    }

    @objc func openDocument(_ sender: Any?) {
        welcomeOpenFile()
    }

    func welcomeOpenFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "編集するファイルまたはフォルダを選択してください"
        panel.prompt = "開く"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if let project = askSaveProject(Project(name: url.lastPathComponent, path: url.path)) { openEditor(project) }
    }

    private func askSaveProject(_ project: Project, allowLight: Bool = true) -> Project? {
        if let saved = ProjectStore.all.first(where: { $0.path == project.path }) { return saved }
        switch Settings.projectAddMode {
        case .never:
            return project
        case .always:
            ProjectStore.touch(project)
            welcome.reload()
            return project
        case .ask:
            break
        }
        let alert = NSAlert()
        alert.messageText = "プロジェクトとして保存しますか？"
        alert.informativeText = "保存すると、次回から初期画面の左側から開けます。\n\(project.path)"
        alert.addButton(withTitle: "保存する")
        alert.addButton(withTitle: "保存しない")
        var isDir: ObjCBool = false
        let light = allowLight && NativePlugins.opensFiles
            && FileManager.default.fileExists(atPath: project.path, isDirectory: &isDir) && !isDir.boolValue
        if light { alert.addButton(withTitle: "Light Editorで開く") }
        let response = alert.runModal()
        if light, response == .alertThirdButtonReturn {
            openLight(project.url)
            return nil
        }
        if response == .alertFirstButtonReturn {
            ProjectStore.touch(ProjectStore.all.first { $0.path == project.path } ?? project)
            welcome.reload()
        }
        return ProjectStore.all.first { $0.path == project.path } ?? project
    }

    func welcomeClone() {
        guard let window = mainWindow, cloneSheet == nil else { return }
        let sheet = CloneWindowController()
        sheet.onClone = { [weak self] request in self?.startClone(request) }
        cloneSheet = sheet
        window.beginSheet(sheet.window!) { [weak self] _ in self?.cloneSheet = nil }
    }

    private func startClone(_ request: CloneRequest) {
        do {
            try FileManager.default.createDirectory(at: request.destination, withIntermediateDirectories: true)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        let project = askSaveProject(Project(name: request.name, path: request.destination.path), allowLight: false)
            ?? Project(name: request.name, path: request.destination.path)
        openEditor(project).clone(request)
    }

    func welcomeOpen(_ project: Project) {
        guard FileManager.default.fileExists(atPath: project.path) else {
            let alert = NSAlert()
            alert.messageText = "「\(project.name)」が見つかりません"
            alert.informativeText = "\(project.path)\n一覧から削除しますか？"
            alert.addButton(withTitle: "削除")
            alert.addButton(withTitle: "キャンセル")
            if alert.runModal() == .alertFirstButtonReturn {
                ProjectStore.remove(project)
                welcome.reload()
            }
            return
        }
        ProjectStore.touch(project)
        welcome.reload()
        openEditor(project)
    }

    @discardableResult
    private func openEditor(_ project: Project, tabbedWith host: NSWindow? = nil, separate: Bool = false) -> EditorWindowController {
        if let existing = editors.first(where: { $0.project.path == project.path }) {
            if let window = existing.window {
                if let host, host !== window, host.tabbedWindows?.contains(window) != true {
                    host.addTabbedWindow(window, ordered: .above)
                } else if separate, (window.tabbedWindows?.count ?? 0) > 1 {
                    window.moveTabToNewWindow(nil)
                }
            }
            existing.window?.makeKeyAndOrderFront(nil)
            closeWelcome()
            return existing
        }
        let editor = EditorWindowController(project: project)
        editor.onClose = { [weak self, weak editor] in
            guard let self else { return }
            self.editors.removeAll { $0 === editor }
            if self.editors.isEmpty, self.lightEditors.isEmpty {
                self.welcome.reload()
                self.showWelcome()
            }
        }
        editor.onBack = { [weak self] in
            self?.welcome.reload()
            self?.showWelcome()
        }
        editor.onProjectRenamed = { [weak self] in self?.welcome.reload() }
        editor.onOpenProject = { [weak self, weak editor] target, newWindow in
            guard let self, let editor else { return }
            ProjectStore.touch(target)
            self.welcome.reload()
            if newWindow {
                self.openEditor(target, separate: true)
                return
            }
            if let window = editor.window, let error = editor.saveAll() {
                NSAlert(error: error).beginSheetModal(for: window)
                return
            }
            let old = editor.window
            self.openEditor(target)
            if self.editors.contains(where: { $0 === editor }), old?.isVisible == true { old?.close() }
        }
        editors.append(editor)
        if let host, let window = editor.window {
            host.addTabbedWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
        } else if separate, let window = editor.window {
            window.tabbingMode = .disallowed
            editor.showWindow(nil)
            window.tabbingMode = .automatic
        } else {
            editor.showWindow(nil)
        }
        closeWelcome()
        return editor
    }

    private func makeToolbarAccessory() -> NSTitlebarAccessoryViewController {
        let update = NSButton(image: NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "アップデート")!,
                              target: self, action: #selector(updateClicked))
        update.bezelStyle = .texturedRounded
        update.isBordered = false
        update.toolTip = "アップデート"
        update.isHidden = AppUpdate.shared.latest == nil
        updateButton = update

        let gear = NSButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "設定")!,
                            target: self, action: #selector(settingsClicked))
        gear.bezelStyle = .texturedRounded
        gear.isBordered = false
        gear.toolTip = "設定"

        let stack = NSStackView()
        stack.addView(update, in: .trailing)
        stack.addView(gear, in: .trailing)
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        stack.frame = NSRect(x: 0, y: 0, width: 150, height: 28)

        let controller = NSTitlebarAccessoryViewController()
        controller.view = stack
        controller.layoutAttribute = .trailing
        return controller
    }

    @objc private func settingsClicked() {
        if settingsWindow == nil {
            let view = BaseSettingsView(version: currentVersion)
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "設定"
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.center()
            settingsWindow = window
            NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak window] _ in
                window?.paint(.feed)
            }
        }
        settingsWindow?.paint(.feed)
        (settingsWindow?.contentView as? BaseSettingsView)?.load()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func updateClicked() {
        guard let window = mainWindow else { return }
        AppUpdate.shared.present(in: window)
    }
}

func buildMainMenu() -> NSMenu {
    let main = NSMenu()

    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "\(appName) について", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "\(appName) を隠す", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "\(appName) を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    let fileMenu = NSMenu(title: "ファイル")
    fileMenu.addItem(withTitle: "開く…", action: #selector(AppDelegate.openDocument(_:)), keyEquivalent: "o")
    fileMenu.addItem(withTitle: "保存", action: #selector(EditorWindowController.saveDocument(_:)), keyEquivalent: "s")
    fileMenu.addItem(.separator())
    fileMenu.addItem(withTitle: "設定を書き出す…", action: #selector(SettingsTransfer.exportClicked(_:)), keyEquivalent: "").target = SettingsTransfer.shared
    fileMenu.addItem(withTitle: "設定を読み込む…", action: #selector(SettingsTransfer.importClicked(_:)), keyEquivalent: "").target = SettingsTransfer.shared
    fileMenu.addItem(withTitle: "設定を JSON で編集…", action: #selector(SettingsTransfer.editJSONClicked(_:)), keyEquivalent: "").target = SettingsTransfer.shared
    fileMenu.addItem(.separator())
    fileMenu.addItem(withTitle: "閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

    let editMenu = NSMenu(title: "編集")
    editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
    let redo = editMenu.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "検索…", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "f").tag = Int(NSFindPanelAction.showFindPanel.rawValue)
    let projectFind = editMenu.addItem(withTitle: "プロジェクト内を検索…", action: #selector(EditorWindowController.findInProject(_:)), keyEquivalent: "f")
    projectFind.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(.separator())
    let lineMenu = NSMenu(title: "行")
    for (title, action, key, modifiers) in [
        ("行を上へ移動", #selector(NSTextView.moveLinesUp(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!), NSEvent.ModifierFlags.option),
        ("行を下へ移動", #selector(NSTextView.moveLinesDown(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), .option),
        ("行を複製", #selector(NSTextView.duplicateLines(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.option, .shift]),
        ("行を結合", #selector(NSTextView.joinLines(_:)), "j", .control),
    ] {
        lineMenu.addItem(withTitle: title, action: action, keyEquivalent: key).keyEquivalentModifierMask = modifiers
    }
    let lineItem = editMenu.addItem(withTitle: "行", action: nil, keyEquivalent: "")
    lineItem.submenu = lineMenu
    let cursorMenu = NSMenu(title: "複数カーソル")
    for (title, action, key, modifiers) in [
        ("次の一致を選択に追加", #selector(NSTextView.addNextOccurrence(_:)), "d", NSEvent.ModifierFlags.command),
        ("すべての一致を選択", #selector(NSTextView.selectAllOccurrences(_:)), "l", [.command, .shift]),
        ("選択した各行の末尾にカーソル", #selector(NSTextView.addCaretsToLineEnds(_:)), "i", [.option, .shift]),
    ] {
        cursorMenu.addItem(withTitle: title, action: action, keyEquivalent: key).keyEquivalentModifierMask = modifiers
    }
    let cursorItem = editMenu.addItem(withTitle: "複数カーソル", action: nil, keyEquivalent: "")
    cursorItem.submenu = cursorMenu

    let viewMenu = NSMenu(title: "表示")
    let palette = viewMenu.addItem(withTitle: "コマンドパレット…", action: #selector(EditorWindowController.showCommandPalette(_:)),
                                   keyEquivalent: CommandPalette.defaultKey)
    palette.keyEquivalentModifierMask = CommandPalette.defaultModifiers
    CommandPalette.menuItem = palette
    viewMenu.addItem(withTitle: "ファイルへ移動…", action: #selector(EditorWindowController.showFileSearch(_:)), keyEquivalent: "p")
    viewMenu.addItem(withTitle: "シンボルへ移動…", action: #selector(EditorWindowController.showSymbolSearch(_:)), keyEquivalent: "t")
    viewMenu.addItem(.separator())
    viewMenu.addItem(withTitle: "分割を上下 / 左右に切り替え", action: #selector(EditorWindowController.toggleSplitOrientation(_:)), keyEquivalent: "")
    for (title, action) in [("右に分割", #selector(EditorWindowController.splitRight(_:))), ("下に分割", #selector(EditorWindowController.splitDown(_:))),
                            ("次の画面へ移動", #selector(EditorWindowController.focusNextPane(_:))),
                            ("左の画面へ移動", #selector(EditorWindowController.focusPaneLeft(_:))),
                            ("右の画面へ移動", #selector(EditorWindowController.focusPaneRight(_:))),
                            ("上の画面へ移動", #selector(EditorWindowController.focusPaneUp(_:))),
                            ("下の画面へ移動", #selector(EditorWindowController.focusPaneDown(_:)))] {
        viewMenu.addItem(withTitle: title, action: action, keyEquivalent: "")
    }
    viewMenu.addItem(withTitle: "同じファイルを並べて開く", action: #selector(EditorWindowController.openBesideItem(_:)), keyEquivalent: "")
    viewMenu.addItem(withTitle: "今のファイルを新しい分割で開く", action: #selector(EditorWindowController.splitCurrentFile(_:)), keyEquivalent: "")
    viewMenu.addItem(withTitle: "分割の幅をそろえる", action: #selector(EditorWindowController.evenSplits(_:)), keyEquivalent: "")
    viewMenu.addItem(withTitle: "プロセスの一覧…", action: #selector(ProcessOpener.showClicked(_:)), keyEquivalent: "").target = ProcessListView.opener
    viewMenu.addItem(.separator())
    Zoom.addItems(to: viewMenu)
    viewMenu.addItem(.separator())
    viewMenu.addItem(withTitle: "VS Code テーマを読み込む…", action: #selector(ThemeImport.importClicked(_:)), keyEquivalent: "").target = ThemeImport.shared

    let helpMenu = NSMenu(title: "ヘルプ")
    helpMenu.addItem(withTitle: "キーボードショートカット", action: #selector(EditorWindowController.showShortcuts(_:)), keyEquivalent: "")
    helpMenu.addItem(withTitle: "診断情報をコピー", action: #selector(Diagnostics.copyReport(_:)), keyEquivalent: "").target = Diagnostics.shared

    for (title, submenu) in [(appName, appMenu), ("ファイル", fileMenu), ("編集", editMenu), ("表示", viewMenu), ("ヘルプ", helpMenu)] {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        main.addItem(item)
    }
    return main
}

if let index = CommandLine.arguments.firstIndex(of: "--self-test") {
    exit(SelfTest.run(Array(CommandLine.arguments[(index + 1)...])))
}
setenv("PATH", (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin") + ":"
    + PluginStore.directory.deletingLastPathComponent().appendingPathComponent("Tools/bin").path, 1)
L10n.install()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.mainMenu = buildMainMenu()
MenuKeys.apply()
app.setActivationPolicy(.regular)
app.run()
