import AppKit
import Network
import WebKit
#if canImport(FlareStackIDE)
@testable import FlareStackIDE
#endif

private func wait(_ seconds: Double = 5, until done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return done()
}

private final class FakeKernel: KernelLink {
    var onEvents: (([KernelEvent]) -> Void)?
    var executed: [(code: String, key: String, id: String)] = []
    var interrupts = 0, stops = 0
    var auto = true
    func start() throws { if auto { DispatchQueue.main.async { self.onEvents?([.ready]) } } }
    func execute(_ code: String, key: String) {
        let id = "m\(executed.count)"
        executed.append((code, key, id))
        onEvents?([.sent(key: key, id: id)])
    }
    func interrupt() { interrupts += 1 }
    func stop(_ done: (() -> Void)?) { stops += 1; done?() }
    func stopNow() { stops += 1 }
    func send(_ type: String, _ content: [String: Any], to id: String) { onEvents?([.message(id: id, KernelMessage(type, content))]) }
    func finish(_ id: String, ok: Bool = true, count: Int = 1) {
        onEvents?([.reply(id: id, ok: ok, count: count)])
        send("status", ["execution_state": "idle"], to: id)
    }
}

private func sample(_ sources: [String]) -> Data {
    let cells = sources.enumerated().map { index, text in
        "  {\n   \"cell_type\": \"code\",\n   \"execution_count\": null,\n   \"id\": \"c\(index)\",\n   \"metadata\": {},\n   \"outputs\": [],\n   \"source\": [\n    \"\(text)\"\n   ]\n  }"
    }.joined(separator: ",\n")
    return Data("{\n \"cells\": [\n\(cells)\n ],\n \"metadata\": {},\n \"nbformat\": 4,\n \"nbformat_minor\": 5\n}\n".utf8)
}

private func text(_ session: NotebookSession, _ index: Int) -> String { session.document.cells[index].outputs.map(\.text).joined(separator: "|") }

func notebookTests() {
    suite("ノートブック: 読み書き") {
        let source = """
        {
         "cells": [
          {
           "attachments": {},
           "cell_type": "markdown",
           "id": "a1",
           "metadata": {
            "x-custom": [1, 2.50, 1e-7]
           },
           "source": [
            "# 見出し\\n",
            "本文 \\u00e9 \\ud83d\\ude00"
           ]
          },
          {
           "cell_type": "code",
           "execution_count": 3,
           "future_field": {"keep": true},
           "id": "b2",
           "metadata": {},
           "outputs": [{"name": "stdout", "output_type": "stream", "text": ["a\\n", "b"]}, {"output_type": "new_kind", "z": null}],
           "source": "print(1)"
          }
         ],
         "extra": "残す",
         "metadata": {"kernelspec": {"display_name": "P", "language": "python", "name": "python3"}},
         "nbformat": 4,
         "nbformat_minor": 5
        }
        """
        var document = try NotebookDocument(data: Data(source.utf8))
        check(document.cells.map(\.source), ["# 見出し\n本文 é 😀", "print(1)"])
        let written = String(decoding: document.data, as: UTF8.self)
        for part in ["2.50", "1e-7", "future_field", "new_kind", "\"extra\": \"残す\"", "x-custom", "\"source\": \"print(1)\""] { check(written.contains(part), "残す: \(part)") }
        check(try NotebookDocument(data: document.data).data, document.data, "2回目は同じ")
        let plain = sample(["x = 1", "y"])
        check(try NotebookDocument(data: plain).data, plain, "変更しなければ1バイトも変わらない")
        document.cells[1].source = "a\n\nb"
        check(document.cells[1].json["source"], .array([.string("a\n"), .string("\n"), .string("b")]))
        check((try? NotebookDocument(data: Data("{\"nbformat\": 3, \"worksheets\": []}".utf8))) == nil, "v3 は断る")
        check((try? NotebookDocument(data: Data("{\"nbformat\": 4, \"cells\": [{\"cell_type\": \"mystery\"}]}".utf8))) == nil, "知らないセルは壊さずに断る")
        check((try? NotebookDocument(data: Data(String(repeating: "[", count: 5000).utf8))) == nil, "深い入れ子")
        check(try NotebookDocument(data: Data()).cells.count, 1, "空のファイル")
        check(document.fresh(.code).json["id"] != nil, "4.5 は id を付ける")
    }
    suite("ノートブック: カーネルのイベント") {
        var cell = NotebookCell(kind: .code, withID: true), run = CellRun()
        func apply(_ type: String, _ content: [String: Any]) { _ = KernelMessages.apply(KernelMessage(type, content), to: &cell, run: &run) }
        apply("stream", ["name": "stdout", "text": "a"])
        apply("stream", ["name": "stdout", "text": "b\n"])
        apply("stream", ["name": "stderr", "text": "e"])
        check(cell.outputs.map(\.text), ["ab\n", "e"], "同じ種類だけ結合")
        apply("clear_output", ["wait": true])
        check(cell.outputs.count, 2, "wait の間は残す")
        apply("stream", ["name": "stdout", "text": "new"])
        check(cell.outputs.map(\.text), ["new"], "次の出力で消す")
        apply("clear_output", ["wait": false])
        check(cell.outputs.count, 0)
        apply("display_data", ["data": ["text/plain": "v1"], "metadata": [:], "transient": ["display_id": "d"]])
        _ = KernelMessages.update(KernelMessage("update_display_data", ["data": ["text/plain": "v2"], "metadata": [:], "transient": ["display_id": "d"]]), cell: &cell)
        check(cell.outputs[0].raw["data"]?["text/plain"]?.joined, "v2")
        check(cell.outputs[0].json["transient"] == nil, "transient は保存しない")
        apply("execute_result", ["data": ["text/plain": "4"], "metadata": [:], "execution_count": 7])
        check(cell.outputs[1].raw["execution_count"]?.int, 7)
        apply("comm_open", [:])
        check(cell.outputs.count, 2)
        check(NotebookText.carriage("10%\r50%\r100%\nab\rc\r\n"), "100%\ncb\n")
        let chunk = String(repeating: "x", count: 1_000_000)
        for _ in 0..<30 { apply("stream", ["name": "stdout", "text": chunk]) }
        check(run.full && run.recorded <= CellRun.limit, "記録の上限")
        check(cell.outputs.last?.text.contains("20 MB") == true, "省略したことを残す")
        check(NotebookText.display(chunk + "abc").cut, true)
        var big = NotebookCell(kind: .code, withID: false), bigRun = CellRun()
        _ = KernelMessages.apply(KernelMessage("stream", ["name": "stdout", "text": "x" + String(repeating: "あ", count: 7_000_000)]), to: &big, run: &bigRun)
        check(big.outputs.count == 2 && big.outputs[0].text.utf8.count == 19_999_999, "1回で上限を超えても、収まる分は残す")
        check(big.outputs.last?.text.contains("20 MB") == true && bigRun.full)
        let ansi = NotebookANSI.render("\u{1B}[0;31mErr\u{1B}[0m ok \u{1B}[38;5;12mz\u{1B}[2K", font: .systemFont(ofSize: 11), color: .black)
        check(ansi.string, "Err ok z")
        check(ansi.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .systemRed)
    }
    suite("ノートブック: 表示の選び方") {
        func render(_ data: [String: Any]) -> [NotebookRender] { NotebookRender.of(NotebookOutput(raw: NotebookJSON(any: ["output_type": "display_data", "data": data, "metadata": [:]]))) }
        check(render(["image/png": "これは壊れている", "text/plain": "代わり"]), [.broken("image/png の画像は表示できません"), .text("代わり", error: false, cut: false)])
        check(render(["image/png": ["a": 1]]), [.broken("image/png の画像は表示できません")], "不正な型")
        check(render(["image/png": Data(count: 40).base64EncodedString()]).count, 1)
        check(render(["text/html": "<div><script>x()</script></div>", "text/plain": "図"]).last, .text("図", error: false, cut: false))
        check(render(["text/html": 5, "text/plain": "p"]), [.text("p", error: false, cut: false)])
        check(render([:]).count, 1)
        check(NotebookRender.of(NotebookOutput(raw: NotebookJSON(any: ["output_type": "display_data"]))).count, 1, "data がない")
        let side = 9000
        let context = CGContext(data: nil, width: side, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        check(render(["image/png": png.base64EncodedString()]), [.image(png)])
        check(NotebookRender.image(png)?.size.width, 4096, "大きな画像は縮める")
    }
    suite("ノートブック: 実行の待ち行列") {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.ipynb")
        try sample(["one", "two", "three"]).write(to: file)
        let session = try NotebookSession(url: file)
        var kernels: [FakeKernel] = []
        session.makeLink = { _ in kernels.append(FakeKernel()); return kernels.last! }
        let keys = session.document.cells.map(\.key)
        session.run(keys)
        session.run([keys[0], keys[1]])
        check(kernels.count, 1, "カーネルは1つ")
        check(wait { kernels[0].executed.count == 1 })
        session.run(keys)
        check(kernels[0].executed.map(\.code), ["one"], "1つずつ送り、二重に積まない")
        check(session.marks[keys[1]], .queued)
        let kernel = kernels[0]
        kernel.onEvents?([.reply(id: "m0", ok: true, count: 1)])
        check(kernel.executed.count, 1, "idle が来るまで次を送らない")
        kernel.send("stream", ["name": "stdout", "text": "A"], to: "m0")
        kernel.send("status", ["execution_state": "idle"], to: "m0")
        check(kernel.executed.count, 2)
        kernel.send("stream", ["name": "stdout", "text": "B"], to: "m1")
        kernel.send("stream", ["name": "stdout", "text": "late"], to: "m0")
        kernel.send("stream", ["name": "stdout", "text": "?"], to: "unknown")
        check([text(session, 0), text(session, 1), text(session, 2)], ["Alate", "B", ""], "出力が混ざらない")
        session.setSource(keys[1], "changed")
        check(kernel.executed[1].code, "two")
        check(session.edited(keys[1]), "実行の後の変更")
        kernel.send("status", ["execution_state": "idle"], to: "m1")
        check(kernel.executed.count, 2, "reply が来るまで次を送らない")
        kernel.onEvents?([.reply(id: "m1", ok: false, count: 2)])
        check(kernel.executed.count, 2, "エラーで残りを取り消す")
        check(session.marks[keys[1]], .failed)
        check(session.marks[keys[2]] == nil && session.state == .idle)
        session.run([keys[2]])
        let gone = session.remove(keys[2])
        kernel.send("stream", ["name": "stdout", "text": "ghost"], to: "m2")
        check(gone != nil && session.document.cells.count == 2 && !session.document.cells.contains { !$0.outputs.isEmpty && $0.outputs[0].text == "ghost" }, "削除したセルの出力は捨てる")
        kernel.finish("m2")
        check(session.state, .idle)

        session.run(Array(keys[0...1]))
        kernel.onEvents?([.died])
        check(session.state, .dead)
        check([session.marks[keys[0]], session.marks[keys[1]]], [.interrupted, nil])
        kernel.send("stream", ["name": "stdout", "text": "old"], to: "m3")
        check(text(session, 0), "", "終わったカーネルの出力は受けない")
        session.restart()
        check(kernels.count, 2)
        check(wait { session.state == .idle })
        session.run([keys[0]])
        kernels[1].send("error", ["ename": "StdinNotImplementedError", "evalue": "", "traceback": []], to: "m0")
        kernels[1].finish("m0", ok: false)
        check(session.notice?.contains("input()") == true && session.state == .idle, "input() で止まらない")
        session.run([keys[0]])
        kernels[1].onEvents?([.input(id: "m1")])
        check(kernels[1].interrupts, 1, "別のカーネルの input_request は中断")
        session.interrupt()
        check(session.marks[keys[0]], .interrupted)
        kernels[1].finish("m1", ok: false)
        check(session.marks[keys[0]], .interrupted)
        session.flush()
    }
    suite("ノートブック: 保存と競合") {
        let saved = Recovery.directoryOverride
        let dir = try temporaryFolder()
        Recovery.directoryOverride = dir.appendingPathComponent("recovery")
        defer { Recovery.directoryOverride = saved; try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.ipynb"), first = sample(["one"]), other = sample(["outside"])
        func disk() -> Data { (try? Data(contentsOf: file)) ?? Data() }
        try first.write(to: file)
        chmod(file.path, 0o640)
        var session = try NotebookSession(url: file)
        session.saveDelay = 0.05
        var key = session.document.cells[0].key
        session.setSource(key, "edited")
        check(wait { disk() != first }, "自動保存")
        check(try NotebookDocument(data: disk()).cells[0].source, "edited")
        check((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0, 0o640, "権限を保つ")
        session.diskChanged()
        check(session.store.conflict, false, "自分の書き込みでは競合にならない")

        session.setSource(key, "mine")
        try other.write(to: file)
        check(session.flush(), false, "保存の直前に外部の変更を見つける")
        check(session.store.conflict && disk() == other, "上書きしない")
        session.setSource(key, "mine 2")
        _ = wait(0.3) { false }
        check(disk(), other, "競合の間は自動保存しない")
        session.resolveWithMine()
        check(try NotebookDocument(data: disk()).cells[0].source, "mine 2")
        check(try Recovery.pending().map { try Data(contentsOf: $0.text) }, [other], "上書きされる側を退避")

        session.setSource(key, "mine 3")
        session.store.beforeSwap = { try? other.write(to: file) }
        check(session.flush(), false, "照合と入れ替えの間の変更")
        session.store.beforeSwap = nil
        check(disk(), other, "外の内容に戻す")
        session.resolveWithDisk()
        check(session.document.cells[0].source, "outside")
        check(try Recovery.pending().contains { try NotebookDocument(data: Data(contentsOf: $0.text)).cells[0].source == "mine 3" }, "自分の版を退避")
        key = session.document.cells[0].key

        session.setSource(key, "a")
        session.store.beforeSwap = { session.setSource(key, "b") }
        session.flush()
        session.store.beforeSwap = nil
        check(wait { (try? NotebookDocument(data: disk()).cells[0].source) == "b" }, "保存中の編集も保存する")
        try first.write(to: file)
        session.diskChanged()
        check(session.document.cells[0].source, "one", "未保存の編集がなければ読み直す")
        key = session.document.cells[0].key
        session.setSource(key, "z")
        try other.write(to: file)
        session.diskChanged()
        check(session.store.conflict, "編集中なら競合にする")
        let copy = dir.appendingPathComponent("copy.ipynb")
        try session.resolveBySaving(to: copy)
        check(try NotebookDocument(data: Data(contentsOf: copy)).cells[0].source, "z")
        check(session.document.cells[0].source, "outside")

        session.store.swap = { _, _ in ENOTSUP }
        session.setSource(session.document.cells[0].key, "fallback")
        check(session.flush() && session.store.swapUnsupported, "入れ替えに対応しない保存先")
        check(try NotebookDocument(data: disk()).cells[0].source, "fallback")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".tmp") }
        check(names, [], "一時ファイルを残さない")

        let locked = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let inside = locked.appendingPathComponent("a.ipynb")
        try first.write(to: inside)
        chmod(locked.path, 0o555)
        session = try NotebookSession(url: inside)
        session.setSource(session.document.cells[0].key, "keep me")
        check(session.flush(), false)
        check(session.saveError != nil && Recovery.pending().contains { $0.entry.path == inside.path }, "失敗したら退避")
        chmod(locked.path, 0o755)
        check(session.flush() && !Recovery.pending().contains { $0.entry.path == inside.path })
    }
    suite("ノートブック: HTML の隔離") {
        _ = NSApplication.shared
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("secret".utf8).write(to: dir.appendingPathComponent("s.txt"))
        let lock = NSLock()
        var hits: [String] = []
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 2000) { data, _, _, _ in
                lock.withLock { hits.append(String(decoding: (data ?? Data()).prefix(60), as: UTF8.self)) }
                connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        check(wait { listener.port != nil && listener.port != 0 })
        let base = "http://127.0.0.1:\(listener.port!.rawValue)"
        _ = try? Data(contentsOf: URL(string: base + "/probe")!)
        check(lock.withLock { hits.count }, 1, "待ち受けが動いている")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close(); listener.cancel() }
        let attacks = [
            "<img src='\(base)/img'><p>ok</p>", "<iframe src='\(base)/frame'></iframe>", "<iframe srcdoc=\"<img src='\(base)/doc'>\"></iframe>",
            "<link rel='stylesheet' href='\(base)/css'>", "<style>@import url('\(base)/import'); body{background:url('\(base)/bg')}</style>",
            "<meta http-equiv='refresh' content='0;url=\(base)/meta'>", "<object data='\(base)/object'></object><embed src='\(base)/embed'>",
            "<video src='\(base)/video' autoplay></video><audio src='\(base)/audio' autoplay></audio>", "<script>fetch('\(base)/js')</script><img src=x onerror=\"location='\(base)/onerror'\">",
            "</body></html><base href='\(base)/'><img src='rel'>", "<iframe src='file://\(dir.path)/s.txt'></iframe><img src='file://\(dir.path)/s.txt'>",
            "<link rel='preconnect' href='\(base)'><link rel='prefetch' href='\(base)/prefetch'><link rel='dns-prefetch' href='\(base)'>",
        ]
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' width='20' height='20'><script>fetch('\(base)/svgjs')</script><image xlink:href='\(base)/svgimg' width='9' height='9'/><style>@import url('\(base)/svgcss');</style></svg>"
        let views = attacks.map(NotebookHTML.init(html:)) + [NotebookHTML(svg: svg)]
        for view in views {
            view.frame = window.contentView!.bounds
            window.contentView!.addSubview(view)
            view.start()
        }
        check(wait(15) { views.allSatisfy(\.finished) }, "すべて表示し終える \(views.filter { !$0.finished }.count)")
        _ = wait(1.5) { false }
        check(lock.withLock { Array(hits.dropFirst()) }, [], "外部への通信がない")
        check(views[5].refused.contains { $0.contains("/meta") } || views[5].refused.isEmpty, "meta refresh")
        var opened: [String] = []
        let links = NotebookHTML(html: "<a id='a' href='https://example.com/x'>a</a><a id='b' href='file:///etc/hosts'>b</a><a id='c' href='flarestack-plugin://x'>c</a>")
        links.openLink = { opened.append($0.absoluteString) }
        links.frame = window.contentView!.bounds
        window.contentView!.addSubview(links)
        links.start()
        check(wait { links.finished })
        if let web = links.subviews.first as? WKWebView {
            for id in ["b", "c", "a"] {
                web.evaluateJavaScript("document.getElementById('\(id)').click()", in: nil, in: .defaultClient) { _ in }
                _ = wait(0.4) { false }
            }
        }
        check(opened, ["https://example.com/x"], "http / https / mailto だけを渡す")
        check(NotebookHTML.page("", color: .black).contains(NotebookHTML.policy))
    }
    suite("ノートブック: 画面") {
        _ = NSApplication.shared
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.ipynb")
        try sample(["one", "two"]).write(to: file)
        let session = try NotebookSession.open(file)
        check(try NotebookSession.open(file) === session, "同じファイルは1つのセッション")
        let kernel = FakeKernel()
        session.makeLink = { _ in kernel }
        var a: NotebookView? = NotebookView(session: session)
        let b = NotebookView(session: session)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        a!.container.frame = window.contentView!.bounds
        a!.container.autoresizingMask = [.width, .height]
        window.contentView!.addSubview(a!.container)
        let key = session.document.cells[0].key
        a!.runCell(key, advance: true)
        check(a!.focused, session.document.cells[1].key, "次のセルへ")
        check(wait { kernel.executed.count == 1 })
        kernel.send("stream", ["name": "stdout", "text": "hello"], to: "m0")
        kernel.finish("m0")
        window.layoutIfNeeded()
        func strings(_ view: NSView) -> [String] { ((view as? NSTextView).map { [$0.string] } ?? []) + view.subviews.flatMap(strings) }
        check(strings(a!.container).contains("hello") && strings(b.container).contains("hello"), "両方の画面に出す")
        a!.runCell(session.document.cells[1].key, advance: true)
        check(session.document.cells.count, 3, "最後のセルの次に追加")
        if let folder = ProcessInfo.processInfo.environment["NOTEBOOK_SNAPSHOTS"] {
            window.displayIfNeeded()
            let content = window.contentView!, rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            content.cacheDisplay(in: content.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("notebook.png"))
        }
        let open = NotebookSession.isOpen
        defer { NotebookSession.isOpen = open }
        NotebookSession.isOpen = { _ in true }
        NotebookSession.sweep()
        check(kernel.stops, 0, "開いている間は止めない")
        a!.container.removeFromSuperview()
        a = nil
        session.setSource(key, "last edit")
        NotebookSession.isOpen = { _ in false }
        check(wait { kernel.stops == 1 }, "どこにも開かれていなければ止める")
        check(try NotebookDocument(data: Data(contentsOf: file)).cells[0].source, "last edit", "閉じるときに書く")
        check(NotebookSession.sessions.isEmpty)
    }
    suite("ノートブック: 分割とタブ") {
        _ = NSApplication.shared
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.ipynb")
        try sample(["one"]).write(to: file)
        let editor = EditorWindowController(project: Project(name: "t", path: dir.path))
        check(NotebookSession.isOpen(file), false)
        editor.open(file)
        check(NotebookSession.isOpen(file), "通常のタブ")
        editor.closeTab(file)
        check(NotebookSession.isOpen(file), false)
        editor.window?.close()
        _ = try NotebookSession.open(file)
        check(NotebookSession.isOpen(file), false, "閉じたウィンドウは数えない")
        NotebookSession.sweep()
        check(NotebookSession.sessions.isEmpty)
    }
}

func notebookKernelTests(python: String, script: URL) {
    func alive(_ pid: Int32) -> Bool { pid > 1 && kill(pid, 0) == 0 }
    func session(_ sources: [String]) throws -> (NotebookSession, () -> KernelBridge, URL) {
        let dir = try temporaryFolder(), file = dir.appendingPathComponent("a.ipynb")
        try sample(sources.map { $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n") }).write(to: file)
        let made = try NotebookSession(url: file)
        var bridge: KernelBridge!
        made.makeLink = { session in
            bridge = KernelBridge(python: python, script: script, folder: dir, language: session.document.language, name: "python3")
            return bridge
        }
        return (made, { bridge }, dir)
    }
    func idle(_ session: NotebookSession, _ seconds: Double = 40) -> Bool { wait(seconds) { session.state == .idle } }

    suite("本物のカーネル: 実行・input・中断・停止") {
        let (nb, bridge, dir) = try session([
            "import sys, os\nprint('こんにちは'); print('err', file=sys.stderr); os.getcwd()", "x = input('名前')", "print('next', 1 + 1)", "1/0", "print('never')",
            "import time\ntime.sleep(60)", "from IPython.display import display, clear_output, HTML\nh = display('v1', display_id=True); h.update('v2')\nfor i in range(3):\n    clear_output(wait=True); print('step', i)",
            "import threading, time\nthreading.Thread(target=lambda: (time.sleep(.3), print('late'))).start(); print('now')", "for i in range(3000): print('line', i)",
        ])
        let keys = nb.document.cells.map(\.key)
        func texts(_ i: Int) -> String { nb.document.cells[i].outputs.map { $0.text + ($0.raw["evalue"]?.string ?? "") + ($0.raw["data"]?["text/plain"]?.joined ?? "") }.joined(separator: "|") }
        let begin = Date()
        nb.run([keys[0]])
        check(idle(nb), "起動 \(nb.state)")
        print("  カーネルの起動と最初の実行: \(String(format: "%.1f", Date().timeIntervalSince(begin))) 秒")
        check(texts(0).contains("こんにちは") && texts(0).contains("err") && texts(0).contains(dir.lastPathComponent), texts(0))
        nb.run([keys[1]])
        check(idle(nb, 5), "input() ですぐ戻る")
        check(nb.marks[keys[1]], .failed)
        check(nb.notice?.contains("input()") == true)
        nb.run([keys[2]])
        check(idle(nb, 5) && texts(2) == "next 2\n", texts(2))
        nb.run([keys[3], keys[4]])
        check(idle(nb, 5) && texts(3).contains("division") && nb.document.cells[4].outputs.isEmpty, "エラーで後を取り消す")
        nb.run([keys[5]])
        _ = wait(0.5) { false }
        let stop = Date()
        nb.interrupt()
        check(idle(nb, 5) && texts(5).contains("KeyboardInterrupt") || nb.document.cells[5].outputs.first?.raw["ename"]?.string == "KeyboardInterrupt", "中断 \(texts(5))")
        print("  中断: \(String(format: "%.2f", Date().timeIntervalSince(stop))) 秒")
        nb.run([keys[6]])
        check(idle(nb, 5) && texts(6) == "step 2\n", texts(6))
        nb.run([keys[7]])
        check(wait(5) { texts(7) == "now\nlate\n" }, "終わった後の遅い出力も元のセルへ \(texts(7))")
        nb.run([keys[8]])
        check(idle(nb, 10) && texts(8).hasPrefix("line 0\n") && texts(8).hasSuffix("line 2999\n"), "大量の出力")
        let pids = [bridge().bridgeID, bridge().kernelID]
        check(pids.allSatisfy(alive), "動いている")
        var done = false
        nb.shutdown { done = true }
        check(wait(9) { done } && wait(2) { !pids.contains(where: alive) }, "停止の後にプロセスが残らない")
    }
    suite("本物のカーネル: 異常終了と再起動") {
        let (nb, bridge, _) = try session(["a = 1\nimport os\nos._exit(1)", "print('alive', 'a' in dir())"])
        let keys = nb.document.cells.map(\.key)
        nb.run(keys)
        check(wait(40) { nb.state == .dead }, "異常終了 \(nb.state)")
        check(nb.marks[keys[0]], .interrupted)
        check(nb.notice?.contains("失われ") == true)
        nb.restart()
        check(idle(nb))
        nb.run([keys[1]])
        check(idle(nb, 5) && text(nb, 1) == "alive False\n", text(nb, 1))
        let kernel = bridge().kernelID, link = bridge()
        kill(link.bridgeID, SIGKILL)
        check(wait(10) { !alive(kernel) }, "bridge だけが落ちてもカーネルが残らない")
        check(wait(5) { nb.state == .dead })
        func leftovers() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: "/tmp")) ?? []).filter { $0.hasPrefix("fsnb-\(link.bridgeID)-") } }
        check(leftovers().count, 1, "強制終了では片付けられない")
        nb.restart()
        check(idle(nb) && leftovers().isEmpty, "次の起動で片付ける")
    }
    suite("本物のカーネル: 終わらない出力と閉じ方") {
        let (nb, bridge, _) = try session(["while True: print('x' * 2000)"])
        nb.run([nb.document.cells[0].key])
        check(wait(40) { nb.document.cells[0].outputs.last?.text.contains("20 MB") == true }, "上限で記録を止める")
        check((nb.document.cells[0].outputs.first?.text.utf8.count ?? 0) > 19_000_000, "上限までの出力は残す")
        nb.interrupt()
        check(idle(nb, 8), "上限の後も中断できる")
        let pids = [bridge().bridgeID, bridge().kernelID]
        bridge().stopNow()
        check(wait(9) { !pids.contains(where: alive) }, "アプリの終了と同じ閉じ方でも残らない")
    }
    suite("本物のカーネル: ipykernel がない Python") {
        let (nb, _, dir) = try session(["1"])
        nb.makeLink = { _ in KernelBridge(python: "/usr/bin/python3", script: script, folder: dir, language: "python", name: "python3") }
        nb.run([nb.document.cells[0].key])
        check(wait(20) { if case .missing = nb.state { return true } else { return false } }, "\(nb.state)")
    }
}
