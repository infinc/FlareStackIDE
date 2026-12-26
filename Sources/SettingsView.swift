import AppKit

final class LayoutPreview: NSView {
    var selected: Surface = .editor { didSet { needsDisplay = true } }
    var onSelect: ((Surface) -> Void)?

    override var isFlipped: Bool { true }

    private func regions() -> [(Surface, NSRect)] {
        let b = bounds.insetBy(dx: 1, dy: 1)
        let top: CGFloat = 20, strip: CGFloat = 18, bar: CGFloat = 13
        let body = NSRect(x: b.minX + strip, y: b.minY + top, width: b.width - strip, height: b.height - top)
        let leftW = body.width * 0.3
        let editorH = (body.height - bar) * 0.66
        let rightX = body.minX + leftW + 1
        let rightW = body.maxX - rightX
        return [
            (.bigTab, NSRect(x: b.minX, y: b.minY, width: b.width, height: top)),
            (.bigTab, NSRect(x: b.minX, y: b.minY + top, width: strip, height: b.height - top)),
            (.midTab, NSRect(x: body.minX, y: body.minY, width: leftW, height: bar)),
            (.feed, NSRect(x: body.minX, y: body.minY + bar, width: leftW, height: body.height - bar)),
            (.midTab, NSRect(x: rightX, y: body.minY, width: rightW, height: bar)),
            (.editor, NSRect(x: rightX, y: body.minY + bar, width: rightW, height: editorH)),
            (.midTab, NSRect(x: rightX, y: body.minY + bar + editorH + 1, width: rightW, height: bar)),
            (.feed, NSRect(x: rightX, y: body.minY + bar * 2 + editorH + 1, width: rightW, height: body.maxY - (body.minY + bar * 2 + editorH + 1))),
        ]
    }

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        Settings.borderColor.setFill()
        bounds.fill()
        for (surface, rect) in regions() {
            let color = Settings.surfaceColor(surface) ?? surface.systemColor
            (Settings.surfaceFill(surface) ?? color).setFill()
            rect.fill()
            let ink = (color.usingColorSpace(.sRGB).map { $0.isDark } ?? false) ? NSColor(white: 1, alpha: 0.35) : NSColor(white: 0, alpha: 0.25)
            ink.setFill()
            switch surface {
            case .bigTab where rect.height < rect.width:
                for i in 0..<3 { NSBezierPath(ovalIn: NSRect(x: rect.minX + 8 + CGFloat(i) * 10, y: rect.midY - 3, width: 6, height: 6)).fill() }
                NSRect(x: rect.minX + 50, y: rect.midY - 2, width: 60, height: 4).fill()
            case .bigTab:
                for i in 0..<3 { NSRect(x: rect.midX - 4, y: rect.minY + 8 + CGFloat(i) * 14, width: 8, height: 8).fill() }
            case .midTab:
                NSBezierPath(roundedRect: NSRect(x: rect.minX + 4, y: rect.minY + 3, width: min(42, rect.width - 8), height: rect.height - 6), xRadius: 2, yRadius: 2).fill()
            case .feed:
                var y = rect.minY + 7
                while y < rect.maxY - 6 {
                    NSRect(x: rect.minX + 8, y: y, width: min(rect.width * 0.55, 70), height: 3).fill()
                    y += 9
                }
            case .editor:
                let fg = Settings.surfaceColor(.editor) == nil ? NSColor.textColor : Settings.foreground
                let widths: [CGFloat] = [0.5, 0.7, 0.35, 0.6, 0.45, 0.8, 0.3, 0.55]
                var y = rect.minY + 8
                for (i, w) in widths.enumerated() where y < rect.maxY - 6 {
                    (i % 3 == 0 ? NSColor.systemPink : fg).withAlphaComponent(0.75).setFill()
                    NSRect(x: rect.minX + 10 + CGFloat(i % 2) * 10, y: y, width: (rect.width - 30) * w, height: 3).fill()
                    y += 10
                }
            case .border:
                break
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.controlAccentColor.setStroke()
        for (surface, rect) in regions() where surface == selected {
            let path = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.stroke()
        }
        NSColor.separatorColor.setStroke()
        outline.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = regions().first(where: { $0.1.contains(point) })?.0 ?? .border
        selected = hit
        onSelect?(hit)
    }
}

final class PreferencesView: NSView {
    private let preview = LayoutPreview()
    private let surfacePopup = NSPopUpButton()
    private let surfaceDetail = NSTextField(wrappingLabelWithString: "")
    private let well = NSColorWell()
    private let hexField = NSTextField()
    private let sliders = (0..<3).map { _ in NSSlider(value: 0, minValue: 0, maxValue: 255, target: nil, action: nil) }
    private let sliderValues = (0..<3).map { _ in NSTextField(labelWithString: "0") }
    private let systemButton = NSButton(title: "システム既定に戻す", target: nil, action: nil)
    private let transparencyToggle = NSButton(checkboxWithTitle: "透明化を使う", target: nil, action: nil)
    private let wallpaperToggle = NSButton(checkboxWithTitle: "全画面のとき壁紙を背景に表示する", target: nil, action: nil)
    private let wallpaperChoose = NSButton(title: "画像を選ぶ…", target: nil, action: nil)
    private let wallpaperReset = NSButton(title: "macOS の壁紙に戻す", target: nil, action: nil)
    private let wallpaperName = NSTextField(labelWithString: "")
    private let transparencySlider = NSSlider(value: 50, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let transparencyValue = NSTextField(labelWithString: "50%")
    private let accentToggle = NSButton(checkboxWithTitle: "アクセント色を使う", target: nil, action: nil)
    private let accentWell = NSColorWell()
    private let accentHexField = NSTextField()
    private let accentThemeButton = NSButton(title: "テーマに合わせる", target: nil, action: nil)
    private let fontPopup = NSPopUpButton()
    private let sizeField = NSTextField()
    private let sizeStepper = NSStepper()
    private let foregroundPopup = NSPopUpButton()
    private let spacingSlider = NSSlider(value: 0, minValue: Settings.lineSpacingRange.lowerBound, maxValue: Settings.lineSpacingRange.upperBound, target: nil, action: nil)
    private let spacingLabel = NSTextField(labelWithString: "")
    private let wrap = NSButton(checkboxWithTitle: "行を折り返す", target: nil, action: nil)
    private let durationSlider = NSSlider(value: 5, minValue: 2, maxValue: 30, target: nil, action: nil)
    private let durationLabel = NSTextField(labelWithString: "")
    private let sizeControl = NSSegmentedControl(labels: ToastSize.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let cursorBlink = NSButton(checkboxWithTitle: "カーソルを点滅させる", target: nil, action: nil)
    private let cursorShape = NSSegmentedControl(labels: ["四角", "棒線"], trackingMode: .selectOne, target: nil, action: nil)
    private let heightSlider = NSSlider(value: 32, minValue: Settings.bigTabHeightRange.lowerBound, maxValue: Settings.bigTabHeightRange.upperBound, target: nil, action: nil)
    private let heightLabel = NSTextField(labelWithString: "")
    private let widthSlider = NSSlider(value: 40, minValue: Settings.bigTabWidthRange.lowerBound, maxValue: Settings.bigTabWidthRange.upperBound, target: nil, action: nil)
    private let widthLabel = NSTextField(labelWithString: "")
    private let languagePopup = NSPopUpButton()
    private var loading = false
    private var baseline = Settings.editorSnapshot()
    private var rebase = true
    private let undo = NSButton(title: "変更を取り消す", target: nil, action: nil)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 660, height: 470))
        let tabs = NSTabView()
        tabs.translatesAutoresizingMaskIntoConstraints = false
        for (title, view) in [("背景色", colorPane()), ("フォント", fontPane()), ("通知", toastPane()), ("ターミナル", terminalPane()), ("大タブ", bigTabPane()), ("言語", languagePane())] {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            item.view = view
            tabs.addTabViewItem(item)
        }
        let reset = NSButton(title: "すべて初期値に戻す", target: self, action: #selector(resetClicked))
        reset.bezelStyle = .rounded
        reset.translatesAutoresizingMaskIntoConstraints = false
        reset.identifier = SettingsIndex.identifier("すべて初期値に戻す")
        undo.target = self
        undo.action = #selector(undoClicked)
        undo.bezelStyle = .rounded
        undo.isEnabled = false
        undo.translatesAutoresizingMaskIntoConstraints = false
        undo.identifier = SettingsIndex.identifier("変更を取り消す")
        addSubview(tabs)
        addSubview(reset)
        addSubview(undo)
        let search = SettingsSearchBox(overlayIn: self)
        addSubview(search)
        search.onPick = { [weak self, weak tabs] entry in
            guard let self else { return }
            if entry.plugin != nil { return SettingsIndex.openPlugin(entry, over: self.window) }
            if !entry.tab.isEmpty { tabs?.selectTabViewItem(withIdentifier: entry.tab) }
            DispatchQueue.main.async {
                if let view = SettingsIndex.find(entry.anchor, in: self) { SettingsIndex.flash(view) }
            }
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 660),
            heightAnchor.constraint(equalToConstant: 470),
            tabs.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            tabs.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            reset.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
            reset.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            reset.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            undo.trailingAnchor.constraint(equalTo: reset.leadingAnchor, constant: -8),
            undo.centerYAnchor.constraint(equalTo: reset.centerYAnchor),
            search.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            search.centerYAnchor.constraint(equalTo: reset.centerYAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(load), name: .settingsChanged, object: nil)
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed), name: NSWindow.willCloseNotification, object: window)
    }

    @objc private func windowBecameKey() {
        guard rebase else { return }
        rebase = false
        baseline = Settings.editorSnapshot()
        undo.isEnabled = false
    }

    @objc private func windowClosed() { rebase = true }

    @objc private func undoClicked() {
        Settings.restoreEditor(baseline)
        undo.isEnabled = false
    }

    private static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        label.identifier = SettingsIndex.identifier(text)
        return label
    }

    private static func grid(_ rows: [[NSView]]) -> NSGridView {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 12
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.translatesAutoresizingMaskIntoConstraints = false
        return grid
    }

    private static func pane(_ content: NSView, top: CGFloat = 16) -> NSView {
        let pane = NSView()
        pane.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: pane.topAnchor, constant: top),
            content.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(lessThanOrEqualTo: pane.trailingAnchor, constant: -16),
        ])
        return pane
    }

    private func colorPane() -> NSView {
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.onSelect = { [weak self] _ in self?.loadColor() }
        surfacePopup.addItems(withTitles: Surface.selectable.map(\.title))
        surfacePopup.target = self
        surfacePopup.action = #selector(surfaceChanged)
        surfaceDetail.font = .systemFont(ofSize: 11)
        surfaceDetail.textColor = .secondaryLabelColor
        surfaceDetail.preferredMaxLayoutWidth = 250
        well.target = self
        well.action = #selector(wellChanged)
        hexField.placeholderString = "#RRGGBB"
        hexField.target = self
        hexField.action = #selector(hexChanged)
        hexField.widthAnchor.constraint(equalToConstant: 90).isActive = true
        systemButton.bezelStyle = .rounded
        systemButton.identifier = SettingsIndex.identifier("システム既定に戻す")
        systemButton.target = self
        systemButton.action = #selector(systemClicked)
        var rows: [[NSView]] = [
            [Self.label("場所"), surfacePopup],
            [NSGridCell.emptyContentView, surfaceDetail],
            [Self.label("色"), NSStackView(views: [well, hexField])],
        ]
        for (i, name) in ["R", "G", "B"].enumerated() {
            sliders[i].target = self
            sliders[i].action = #selector(sliderChanged)
            sliders[i].isContinuous = true
            sliders[i].widthAnchor.constraint(equalToConstant: 150).isActive = true
            sliderValues[i].font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            sliderValues[i].widthAnchor.constraint(equalToConstant: 28).isActive = true
            rows.append([Self.label(name), NSStackView(views: [sliders[i], sliderValues[i]])])
        }
        transparencyToggle.identifier = SettingsIndex.identifier("透明化を使う")
        transparencyToggle.target = self
        transparencyToggle.action = #selector(transparencyToggled)
        transparencySlider.target = self
        transparencySlider.action = #selector(transparencyChanged)
        transparencySlider.isContinuous = true
        transparencySlider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        transparencyValue.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        transparencyValue.widthAnchor.constraint(equalToConstant: 36).isActive = true
        rows.append([Self.label("透明化"), transparencyToggle])
        rows.append([Self.label("透明度"), NSStackView(views: [transparencySlider, transparencyValue])])
        wallpaperToggle.identifier = SettingsIndex.identifier("全画面のとき壁紙を背景に表示する")
        wallpaperToggle.toolTip = "全画面では後ろのデスクトップが映らないため、代わりに壁紙の画像を描きます。どこかの場所で透明化を使っているときに選べます。"
        wallpaperToggle.target = self
        wallpaperToggle.action = #selector(wallpaperToggled)
        rows.append([Self.label("全画面"), wallpaperToggle])
        wallpaperChoose.identifier = SettingsIndex.identifier("画像を選ぶ…")
        wallpaperChoose.toolTip = "壁紙に「写真」アプリの画像を使っていると、macOS の標準の画像が表示されます。ここで選んだ画像はアプリの中にコピーします。"
        for (button, action) in [(wallpaperChoose, #selector(wallpaperChooseClicked)), (wallpaperReset, #selector(wallpaperResetClicked))] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = action
        }
        wallpaperName.font = .systemFont(ofSize: 11)
        wallpaperName.textColor = .secondaryLabelColor
        wallpaperName.lineBreakMode = .byTruncatingMiddle
        wallpaperName.widthAnchor.constraint(lessThanOrEqualToConstant: 250).isActive = true
        rows.append([NSGridCell.emptyContentView, NSStackView(views: [wallpaperChoose, wallpaperReset])])
        rows.append([NSGridCell.emptyContentView, wallpaperName])
        rows.append([NSGridCell.emptyContentView, systemButton])
        let grid = Self.grid(rows)
        let hint = NSTextField(wrappingLabelWithString: "プレビューの場所をクリックして選べます")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false
        accentToggle.identifier = SettingsIndex.identifier("アクセント色を使う")
        accentToggle.target = self
        accentToggle.action = #selector(accentToggled)
        accentWell.target = self
        accentWell.action = #selector(accentWellChanged)
        accentHexField.target = self
        accentHexField.action = #selector(accentHexChanged)
        accentHexField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        accentThemeButton.bezelStyle = .rounded
        accentThemeButton.controlSize = .small
        accentThemeButton.identifier = SettingsIndex.identifier("テーマに合わせる")
        accentThemeButton.target = self
        accentThemeButton.action = #selector(accentThemeClicked)
        let accentNote = NSTextField(wrappingLabelWithString: "ボタンと上のバーの文字に色を付けます。開いているフィードのアイコンはより強く表示します")
        accentNote.font = .systemFont(ofSize: 11)
        accentNote.textColor = .secondaryLabelColor
        accentNote.preferredMaxLayoutWidth = 280
        let accentControls = NSStackView(views: [accentWell, accentHexField, accentThemeButton])
        accentControls.spacing = 6
        let accent = NSStackView(views: [accentToggle, accentControls, accentNote])
        accent.orientation = .vertical
        accent.alignment = .leading
        accent.spacing = 6
        accent.translatesAutoresizingMaskIntoConstraints = false
        let pane = NSView()
        [preview, hint, grid, accent].forEach(pane.addSubview)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: pane.topAnchor, constant: 16),
            preview.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 16),
            preview.widthAnchor.constraint(equalToConstant: 280),
            preview.heightAnchor.constraint(equalToConstant: 210),
            hint.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            hint.widthAnchor.constraint(equalTo: preview.widthAnchor),
            accent.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 14),
            accent.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            accent.widthAnchor.constraint(equalTo: preview.widthAnchor),
            grid.topAnchor.constraint(equalTo: preview.topAnchor),
            grid.leadingAnchor.constraint(equalTo: preview.trailingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: pane.trailingAnchor, constant: -12),
        ])
        return pane
    }

    private func fontPane() -> NSView {
        fontPopup.target = self
        fontPopup.action = #selector(fontChanged)
        for (index, group) in [Settings.fontNames, Settings.installedFontNames].enumerated() where !group.isEmpty {
            if index > 0 { fontPopup.menu?.addItem(.separator()) }
            for entry in group {
                let item = NSMenuItem(title: entry.name, action: nil, keyEquivalent: "")
                item.representedObject = entry.postScript
                item.attributedTitle = NSAttributedString(string: entry.name, attributes: [
                    .font: NSFont(name: entry.postScript, size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular)])
                fontPopup.menu?.addItem(item)
            }
        }
        sizeField.formatter = {
            let f = NumberFormatter()
            f.minimum = 8
            f.maximum = 40
            f.maximumFractionDigits = 0
            return f
        }()
        sizeField.target = self
        sizeField.action = #selector(sizeFieldChanged)
        sizeField.widthAnchor.constraint(equalToConstant: 50).isActive = true
        sizeStepper.minValue = 8
        sizeStepper.maxValue = 40
        sizeStepper.increment = 1
        sizeStepper.target = self
        sizeStepper.action = #selector(stepperChanged)
        for entry in Settings.foregrounds {
            foregroundPopup.addItem(withTitle: entry.name)
            foregroundPopup.lastItem?.image = entry.hex.isEmpty ? nil : NSColor.swatch([entry.hex])
        }
        foregroundPopup.target = self
        foregroundPopup.action = #selector(foregroundChanged)
        spacingSlider.target = self
        spacingSlider.action = #selector(spacingChanged)
        spacingSlider.isContinuous = true
        spacingSlider.widthAnchor.constraint(equalToConstant: 220).isActive = true
        spacingLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        wrap.identifier = SettingsIndex.identifier("行を折り返す")
        wrap.target = self
        wrap.action = #selector(wrapChanged)
        return Self.pane(Self.grid([
            [Self.label("フォント"), fontPopup],
            [Self.label("フォントサイズ"), NSStackView(views: [sizeField, sizeStepper, NSTextField(labelWithString: "pt")])],
            [Self.label("文字色"), foregroundPopup],
            [Self.label("行間"), NSStackView(views: [spacingSlider, spacingLabel])],
            [NSGridCell.emptyContentView, wrap],
        ]))
    }

    private func toastPane() -> NSView {
        durationSlider.target = self
        durationSlider.action = #selector(durationChanged)
        durationSlider.numberOfTickMarks = 29
        durationSlider.allowsTickMarkValuesOnly = true
        durationSlider.widthAnchor.constraint(equalToConstant: 220).isActive = true
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        sizeControl.target = self
        sizeControl.action = #selector(toastSizeChanged)
        let test = NSButton(title: "テスト通知を表示", target: self, action: #selector(testClicked))
        test.bezelStyle = .rounded
        test.identifier = SettingsIndex.identifier("テスト通知を表示")
        let note = NSTextField(wrappingLabelWithString: "通知は右下に表示されます。× で閉じられ、下のバーが消えるまでの残り時間を表します（マウスを重ねている間は止まります）。")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 360
        let crashNote = NSTextField(wrappingLabelWithString: CrashReport.contentsNote)
        crashNote.font = .systemFont(ofSize: 11)
        crashNote.textColor = .secondaryLabelColor
        crashNote.preferredMaxLayoutWidth = 360
        return Self.pane(Self.grid([
            [Self.label("表示時間"), NSStackView(views: [durationSlider, durationLabel])],
            [Self.label("大きさ"), sizeControl],
            [NSGridCell.emptyContentView, test],
            [NSGridCell.emptyContentView, note],
            [Self.label("クラッシュ報告"), CrashReportToggle.checkbox()],
            [NSGridCell.emptyContentView, crashNote],
        ]))
    }

    private func terminalPane() -> NSView {
        cursorBlink.identifier = SettingsIndex.identifier("カーソルを点滅させる")
        cursorBlink.target = self
        cursorBlink.action = #selector(terminalChanged)
        cursorShape.target = self
        cursorShape.action = #selector(terminalChanged)
        return Self.pane(Self.grid([
            [Self.label("カーソルの形"), cursorShape],
            [NSGridCell.emptyContentView, cursorBlink],
        ]))
    }

    private func bigTabPane() -> NSView {
        heightSlider.action = #selector(bigTabHeightChanged)
        widthSlider.action = #selector(bigTabWidthChanged)
        for (slider, label) in [(heightSlider, heightLabel), (widthSlider, widthLabel)] {
            slider.target = self
            slider.isContinuous = true
            slider.widthAnchor.constraint(equalToConstant: 220).isActive = true
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        }
        let note = NSTextField(wrappingLabelWithString: "大タブは一番上のバー（太さ）と一番左のアイコン列（幅）です。アイコンの大きさは幅に合わせて変わります。ボタンは ⌘ を押しながらドラッグすると、左と上のどちらにも移せます。")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 360
        return Self.pane(Self.grid([
            [Self.label("上のバーの太さ"), NSStackView(views: [heightSlider, heightLabel])],
            [Self.label("左のアイコン列の幅"), NSStackView(views: [widthSlider, widthLabel])],
            [Self.label("ボタンの配置"), NSButton(title: "ボタンの配置を元に戻す", target: self, action: #selector(resetBigTabs))],
            [NSGridCell.emptyContentView, note],
        ]))
    }

    private func languagePane() -> NSView {
        languagePopup.addItems(withTitles: AppLanguage.allCases.map(\.title))
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)
        let note = NSTextField(wrappingLabelWithString: "メニュー・ボタン・通知などの表示の言語です。切り替えは再起動後に反映されます。プラグインの説明ページ（README）は日本語のままです。")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 360
        return Self.pane(Self.grid([
            [Self.label("表示の言語"), languagePopup],
            [NSGridCell.emptyContentView, note],
        ]))
    }

    @objc private func languageChanged() { L10n.language = AppLanguage.allCases[max(languagePopup.indexOfSelectedItem, 0)] }

    private var surface: Surface { preview.selected }

    @objc private func load() {
        loading = true
        defer { loading = false }
        preview.needsDisplay = true
        loadColor()
        fontPopup.selectItem(at: max(fontPopup.indexOfItem(withRepresentedObject: Settings.fontName), 0))
        sizeField.integerValue = Int(Settings.fontSize)
        sizeStepper.integerValue = Int(Settings.fontSize)
        foregroundPopup.selectItem(at: Settings.foregrounds.firstIndex { $0.hex == Settings.foregroundHex } ?? 0)
        spacingSlider.doubleValue = Double(Settings.editorLineSpacing)
        spacingLabel.stringValue = String(format: "%.1f pt", Double(Settings.editorLineSpacing))
        wrap.state = Settings.wrapLines ? .on : .off
        durationSlider.doubleValue = Settings.toastDuration
        durationLabel.stringValue = "\(Int(Settings.toastDuration)) 秒"
        sizeControl.selectedSegment = ToastSize.allCases.firstIndex(of: Settings.toastSize) ?? 1
        cursorBlink.state = Settings.terminalCursorBlink ? .on : .off
        cursorShape.selectedSegment = Settings.terminalCursorBar ? 1 : 0
        heightSlider.doubleValue = Double(Settings.bigTabHeight)
        heightLabel.stringValue = "\(Int(Settings.bigTabHeight)) pt"
        widthSlider.doubleValue = Double(Settings.bigTabWidth)
        widthLabel.stringValue = "\(Int(Settings.bigTabWidth)) pt"
        languagePopup.selectItem(at: AppLanguage.allCases.firstIndex(of: L10n.language) ?? 0)
        undo.isEnabled = !NSDictionary(dictionary: baseline).isEqual(to: Settings.editorSnapshot())
    }

    private func loadColor() {
        let wasLoading = loading
        loading = true
        defer { loading = wasLoading }
        surfacePopup.selectItem(at: Surface.selectable.firstIndex(of: surface) ?? 0)
        surfaceDetail.stringValue = surface.detail
        let custom = Settings.surfaceColor(surface)
        var color = custom ?? surface.systemColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = color.usingColorSpace(.sRGB) ?? color }
        well.color = color
        hexField.stringValue = custom == nil ? "" : Settings.surfaceHex(surface)
        hexField.placeholderString = custom == nil ? "システム既定" : "#RRGGBB"
        for (i, value) in [color.redComponent, color.greenComponent, color.blueComponent].enumerated() {
            sliders[i].doubleValue = Double(value * 255).rounded()
            sliderValues[i].stringValue = "\(Int(sliders[i].doubleValue))"
        }
        systemButton.isEnabled = custom != nil
        transparencyToggle.state = Settings.transparencyOn(surface) ? .on : .off
        transparencySlider.integerValue = Settings.transparency(surface)
        transparencySlider.isEnabled = Settings.transparencyOn(surface)
        transparencyValue.stringValue = "\(Settings.transparency(surface))%"
        wallpaperToggle.state = Settings.fullScreenWallpaper ? .on : .off
        wallpaperToggle.isEnabled = Settings.anyTranslucent
        let chosen = Wallpaper.chosenTitle
        wallpaperChoose.isEnabled = Settings.anyTranslucent && Settings.fullScreenWallpaper
        wallpaperReset.isEnabled = wallpaperChoose.isEnabled && !Settings.wallpaperImage.isEmpty
        wallpaperName.stringValue = chosen ?? L(Settings.wallpaperImage.isEmpty ? "macOS の壁紙を使用中" : "選んだ画像がないため、macOS の壁紙を使用中")
        wallpaperName.toolTip = chosen
        let accent = NSColor(hex: Settings.accentHex)
        accentToggle.state = Settings.accentEnabled ? .on : .off
        accentWell.color = accent ?? Settings.themeAccent
        accentHexField.stringValue = accent == nil ? "" : Settings.accentHex
        accentHexField.placeholderString = accent == nil ? "テーマに従う" : "#RRGGBB"
        [accentWell, accentHexField].forEach { $0.isEnabled = Settings.accentEnabled }
        accentThemeButton.isEnabled = Settings.accentEnabled && accent != nil
    }

    @objc private func transparencyToggled() {
        guard !loading else { return }
        Settings.setTransparencyOn(transparencyToggle.state == .on, for: surface)
    }

    @objc private func transparencyChanged() {
        guard !loading else { return }
        Settings.setTransparency(transparencySlider.integerValue, for: surface)
    }

    @objc private func wallpaperToggled() {
        guard !loading else { return }
        Settings.fullScreenWallpaper = wallpaperToggle.state == .on
    }

    @objc private func wallpaperChooseClicked() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        let window = window
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try Wallpaper.choose(url, keeping: Set([self.baseline["Surface.WallpaperImage"] as? String].compactMap { $0 }))
            } catch {
                Toasts.post("画像を設定できませんでした", message: error.localizedDescription, in: window)
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handle) } else { handle(panel.runModal()) }
    }

    @objc private func wallpaperResetClicked() { Settings.wallpaperImage = "" }

    @objc private func accentToggled() {
        guard !loading else { return }
        Settings.accentEnabled = accentToggle.state == .on
    }

    @objc private func accentWellChanged() {
        guard !loading else { return }
        Settings.accentHex = accentWell.color.hexString
    }

    @objc private func accentHexChanged() {
        guard !loading else { return }
        let text = accentHexField.stringValue.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return Settings.accentHex = "" }
        guard let color = NSColor(hex: text) else { return loadColor() }
        Settings.accentHex = color.hexString
    }

    @objc private func accentThemeClicked() { Settings.accentHex = "" }

    private func setColor(_ hex: String) {
        guard !loading else { return }
        Settings.setSurfaceHex(hex, for: surface)
    }

    @objc private func surfaceChanged() {
        preview.selected = Surface.selectable[max(surfacePopup.indexOfSelectedItem, 0)]
        loadColor()
    }

    @objc private func wellChanged() { setColor(well.color.hexString) }

    @objc private func hexChanged() {
        let text = hexField.stringValue.trimmingCharacters(in: .whitespaces)
        guard let color = NSColor(hex: text) else { return loadColor() }
        setColor(color.hexString)
    }

    @objc private func sliderChanged() {
        let c = sliders.map { Int($0.doubleValue.rounded()) }
        setColor(String(format: "#%02X%02X%02X", c[0], c[1], c[2]))
    }

    @objc private func systemClicked() { setColor("") }

    @objc private func fontChanged() { Settings.fontName = fontPopup.selectedItem?.representedObject as? String ?? "" }
    @objc private func sizeFieldChanged() { Settings.fontSize = CGFloat(sizeField.integerValue) }
    @objc private func stepperChanged() { Settings.fontSize = CGFloat(sizeStepper.integerValue) }
    @objc private func foregroundChanged() { Settings.foregroundHex = Settings.foregrounds[max(foregroundPopup.indexOfSelectedItem, 0)].hex }
    @objc private func spacingChanged() {
        let value = CGFloat((spacingSlider.doubleValue * 2).rounded() / 2)
        guard !loading, value != Settings.editorLineSpacing else { return }
        Settings.lineSpacing = value
    }

    @objc private func wrapChanged() { Settings.wrapLines = wrap.state == .on }
    @objc private func durationChanged() { Settings.toastDuration = durationSlider.doubleValue.rounded() }
    @objc private func toastSizeChanged() { Settings.toastSize = ToastSize.allCases[max(sizeControl.selectedSegment, 0)] }

    @objc private func terminalChanged() {
        guard !loading else { return }
        Settings.terminalCursorBlink = cursorBlink.state == .on
        Settings.terminalCursorBar = cursorShape.selectedSegment == 1
    }

    @objc private func bigTabHeightChanged() {
        guard !loading else { return }
        Settings.bigTabHeight = CGFloat(heightSlider.doubleValue.rounded())
    }

    @objc private func resetBigTabs() { BigTabLayout.reset() }

    @objc private func bigTabWidthChanged() {
        guard !loading else { return }
        Settings.bigTabWidth = CGFloat(widthSlider.doubleValue.rounded())
    }

    @objc private func testClicked() {
        Toasts.post("テスト通知", message: "\(Int(Settings.toastDuration)) 秒で消えます（大きさ: \(Settings.toastSize.title)）",
                    actions: [("OK", {})])
    }

    @objc private func resetClicked() { Settings.resetEditor() }
}

final class BaseSettingsView: NSView {
    private let git = NSButton(checkboxWithTitle: "Git連携を有効にする（ブランチ表示・ツリーの色分け・Gitパネル）", target: nil, action: nil)
    private let projectAdd = NSPopUpButton()
    private let autosave = NSButton(checkboxWithTitle: "自動保存する", target: nil, action: nil)
    private let interval = NSPopUpButton()
    private let trim = NSButton(checkboxWithTitle: "⌘S で行末の空白を消す", target: nil, action: nil)
    private let finalNewline = NSButton(checkboxWithTitle: "⌘S で最終行に改行を足す", target: nil, action: nil)
    private let account = NSTextField(labelWithString: "")
    private let unlink = NSButton(title: "連携を解除", target: nil, action: nil)
    private let language = NSPopUpButton()
    private let crashReport = NSButton(checkboxWithTitle: "プラグインのクラッシュを GitHub の Issue に自動で報告する", target: nil, action: nil)

    init(version: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 520))
        git.target = self
        git.action = #selector(changed)
        projectAdd.addItems(withTitles: ProjectAddMode.allCases.map(\.title))
        projectAdd.target = self
        projectAdd.action = #selector(changed)
        autosave.target = self
        autosave.action = #selector(changed)
        interval.addItems(withTitles: Settings.autosaveIntervals.map(Settings.intervalTitle))
        interval.target = self
        interval.action = #selector(changed)
        trim.target = self
        trim.action = #selector(changed)
        finalNewline.target = self
        finalNewline.action = #selector(changed)
        account.textColor = .secondaryLabelColor
        unlink.bezelStyle = .rounded
        unlink.target = self
        unlink.action = #selector(unlinkClicked)
        language.addItems(withTitles: AppLanguage.allCases.map(\.title))
        language.target = self
        language.action = #selector(languageChanged)
        crashReport.target = self
        crashReport.action = #selector(changed)
        let crashNote = NSTextField(wrappingLabelWithString: "次の起動時に、公開の Issue へプラグイン名・版・macOS の版・クラッシュした関数名を送ります。ファイルの内容やパスは送りません。")
        crashNote.font = .systemFont(ofSize: 11)
        crashNote.textColor = .secondaryLabelColor
        crashNote.preferredMaxLayoutWidth = 500
        let exportButton = NSButton(title: "書き出す…", target: SettingsTransfer.shared, action: #selector(SettingsTransfer.exportClicked(_:)))
        let importButton = NSButton(title: "読み込む…", target: SettingsTransfer.shared, action: #selector(SettingsTransfer.importClicked(_:)))
        let jsonButton = NSButton(title: "JSON で編集…", target: SettingsTransfer.shared, action: #selector(SettingsTransfer.editJSONClicked(_:)))
        [exportButton, importButton, jsonButton].forEach { $0.bezelStyle = .rounded }

        func section(_ title: String) -> NSTextField {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            return label
        }
        func row(_ views: [NSView]) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.orientation = .horizontal
            stack.spacing = 8
            return stack
        }
        let scoped = NSButton(title: "言語ごとの設定…", target: self, action: #selector(scopedClicked))
        scoped.bezelStyle = .rounded
        let fileNote = NSTextField(wrappingLabelWithString: "外観・エディタ・プラグインの設定を1つのファイルに")
        fileNote.preferredMaxLayoutWidth = 500
        let versionLabel = NSTextField(labelWithString: "\(appName) v\(version)")
        versionLabel.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [
            section("Git"), git, row([account, unlink]),
            section("プロジェクト"), row([NSTextField(labelWithString: "開いたファイル・フォルダを一覧に"), projectAdd]),
            section("保存"), row([autosave, interval]), row([trim, finalNewline]), scoped,
            section("言語"), row([NSTextField(labelWithString: "表示の言語（再起動後に反映）"), language]),
            section("設定ファイル"), fileNote, row([exportButton, importButton, jsonButton]),
            section("クラッシュ報告"), crashReport, crashNote,
            versionLabel,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(18, after: stack.views[2])
        stack.setCustomSpacing(18, after: stack.views[4])
        stack.setCustomSpacing(18, after: stack.views[8])
        stack.setCustomSpacing(18, after: stack.views[10])
        stack.setCustomSpacing(6, after: stack.views[12])
        stack.setCustomSpacing(18, after: stack.views[13])
        stack.setCustomSpacing(24, after: stack.views[16])
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: 560),
        ])
        setFrameSize(fittingSize)
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    func load() {
        git.state = Settings.gitEnabled ? .on : .off
        projectAdd.selectItem(at: ProjectAddMode.allCases.firstIndex(of: Settings.projectAddMode) ?? 0)
        autosave.state = Settings.autosaveEnabled ? .on : .off
        interval.selectItem(at: Settings.autosaveIntervals.firstIndex(of: Settings.autosaveInterval) ?? 2)
        interval.isEnabled = Settings.autosaveEnabled
        trim.state = Settings.trimTrailingWhitespace ? .on : .off
        finalNewline.state = Settings.insertFinalNewline ? .on : .off
        language.selectItem(at: AppLanguage.allCases.firstIndex(of: L10n.language) ?? 0)
        crashReport.state = CrashReport.automatic ? .on : .off
        loadAccount()
    }

    @objc private func languageChanged() { L10n.language = AppLanguage.allCases[max(language.indexOfSelectedItem, 0)] }

    @objc private func scopedClicked() {
        Popups.show("scoped-settings", title: "言語ごとの設定", over: window) { ScopedSettingsView(project: nil) }
    }

    private func loadAccount() {
        let saved = GitHub.hasSavedToken
        unlink.isHidden = !saved
        account.stringValue = saved ? "GitHub: トークンで連携中" : "GitHub: 確認中…"
        guard !saved else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let gh = GitHub.ghToken() != nil
            DispatchQueue.main.async {
                self?.account.stringValue = gh ? "GitHub: gh CLI のログインを使用中" : "GitHub: 未連携（クローン画面から連携できます）"
            }
        }
    }

    @objc private func changed() {
        let everywhere = L("すべてのプロジェクト")
        if (autosave.state == .on) != Settings.autosaveEnabled, !SettingImpact.autosave(autosave.state == .on, scope: everywhere) { return load() }
        if (trim.state == .on && !Settings.trimTrailingWhitespace) || (finalNewline.state == .on && !Settings.insertFinalNewline),
           !SettingImpact.format(scope: everywhere) { return load() }
        Settings.gitEnabled = git.state == .on
        Settings.projectAddMode = ProjectAddMode.allCases[max(projectAdd.indexOfSelectedItem, 0)]
        Settings.autosaveEnabled = autosave.state == .on
        Settings.autosaveInterval = Settings.autosaveIntervals[max(interval.indexOfSelectedItem, 0)]
        interval.isEnabled = Settings.autosaveEnabled
        Settings.trimTrailingWhitespace = trim.state == .on
        Settings.insertFinalNewline = finalNewline.state == .on
        CrashReport.automatic = crashReport.state == .on
    }

    @objc private func unlinkClicked() {
        GitHub.forget()
        loadAccount()
    }
}
