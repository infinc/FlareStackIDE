import Foundation

func refactorSafetyTests() {
    suite("Refactor: 変えてはいけない語") {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let write = { (name: String, text: String) in try text.write(to: base.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let read = { (name: String) in try String(contentsOf: base.appendingPathComponent(name), encoding: .utf8) }
        let rename = { (from: String, to: String, folder: Bool) in
            let old = base.appendingPathComponent(from), new = base.appendingPathComponent(to)
            try FileManager.default.moveItem(at: old, to: new)
            _ = Refactor.apply(in: base, from: old, to: new, isDirectory: folder)
        }

        try write("button.js", "export default 1\n")
        try write("main.js", "import button from './button'\nimport x from 'button'\nimport { button as b } from './ui'\nconst c = require('./button.js')\nbutton()\n")
        try rename("button.js", "btn.js", false)
        check(try read("main.js"), "import button from './btn'\nimport x from 'button'\nimport { button as b } from './ui'\nconst c = require('./btn.js')\nbutton()\n",
              "パスだけを直し、変数名とパッケージ名は変えない")

        try write("chart.js", "1\n")
        try write("use.js", "import Chart from 'chart.js'\nnew Worker('chart.js')\n")
        try rename("chart.js", "graph.js", false)
        check(try read("use.js"), "import Chart from 'chart.js'\nnew Worker('graph.js')\n", "拡張子付きのパッケージ名は変えない")

        try write("theme.scss", "a{}\n")
        try write("app.scss", "@import 'theme';\n@import \"theme\";\n")
        try rename("theme.scss", "colors.scss", false)
        check(try read("app.scss"), "@import 'colors';\n@import \"colors\";\n", "SCSS の拡張子なしの名前は直す")

        try FileManager.default.createDirectory(at: base.appendingPathComponent("main"), withIntermediateDirectories: true)
        try write("main/x.js", "1\n")
        try write("package.json", "{ \"main\": \"main/x.js\" }\n")
        try write("page.html", "<main></main><script src=\"main/x.js\"></script>\n")
        try rename("main", "core", true)
        check(try read("package.json"), "{ \"main\": \"core/x.js\" }\n", "フォルダと同じ名前のキーは変えない")
        check(try read("page.html"), "<main></main><script src=\"core/x.js\"></script>\n", "フォルダと同じ名前のタグは変えない")
    }
}

func safeSaveTests() {
    suite("シンボリックリンクの保存") {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("real.sh"), link = base.appendingPathComponent("link.sh")
        try "one\n".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: real.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let buffer = Buffer(url: link)
        buffer.text = "two\n"
        try buffer.save()
        let attributes = { (url: URL) in try FileManager.default.attributesOfItem(atPath: url.path) }
        check(try attributes(link)[.type] as? FileAttributeType, .typeSymbolicLink, "リンクのまま残る")
        check(try String(contentsOf: real, encoding: .utf8), "two\n", "リンク先に書く")
        check(try attributes(real)[.posixPermissions] as? Int, 0o700, "リンク先の権限を保つ")
        check(!buffer.changedOnDisk, "保存した直後は変更なし")
        try "three!\n".write(to: real, atomically: true, encoding: .utf8)
        check(buffer.changedOnDisk, "リンク先の変更に気付く")
    }
}

func envDocumentTests() {
    suite("EnvDocument") {
        func edited(_ line: String, _ change: (inout EnvEntry) -> Void) -> String {
            var entry = EnvDocument.parse(line)
            change(&entry)
            return EnvDocument.line(entry)
        }
        for line in [#"P="a\tb\$c""#, #"P="a\\tb""#, #"P="x\ny""#, #"P="say \"hi\"""#, #"P='a\tb'"#, "P=plain", #"P="""#] {
            check(edited(line) { $0.comment = "note" }, line + " # note", "コメントだけの変更で値を変えない")
        }
        check(EnvDocument.parse(#"P="a\tb\$c""#).value, #"a\tb\$c"#, "知らないエスケープはそのまま見せる")
        check(edited(#"P="a\tb\$c""#) { $0.value += "!" }, #"P="a\tb\$c!""#, "変えていない部分は元の書き方を保つ")
        check(edited(#"P="a\\tb""#) { $0.value = "z" + $0.value }, #"P="za\\tb""#)
        check(edited(#"P="a""#) { $0.value = #"C:\new "x""# }, #"P="C:\\new \"x\"""#, "入力した記号はエスケープする")
        check(EnvDocument.parse(#"P="C:\\new \"x\"""#).value, #"C:\new "x""#)
        check(edited(#"P="aa""#) { $0.value = "a" }, #"P="a""#)
    }
}

func ptyTests() {
    suite("PTY への大きな書き込み") {
        let run = { (command: String, seconds: Double, done: (String) -> Bool) -> (blocked: Double, output: String) in
            let pty = PTY()
            var output = ""
            pty.onOutput = { output += $0 }
            guard pty.start(cwd: NSTemporaryDirectory(), cols: 80, rows: 24, command: "stty -echo; echo ready; " + command) else { return (999, "") }
            let wait = { (limit: Double, until: () -> Bool) in
                let end = Date().addingTimeInterval(limit)
                while Date() < end, !until() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            }
            wait(10) { output.contains("ready") }
            let start = Date()
            pty.write(String(repeating: String(repeating: "x", count: 79) + "\n", count: 1000) + "END\n")
            let blocked = Date().timeIntervalSince(start)
            wait(seconds) { done(output) }
            pty.terminate()
            return (blocked, output)
        }
        let cat = run("cat", 10) { $0.contains("END") }
        check(cat.blocked < 1, "cat に書いても止まらない")
        check(cat.output.filter { $0 == "x" }.count, 79_000, "全部届く")
        check(cat.output.contains("END"), "最後まで順に届く")
        check(run("sleep 20", 0.3) { _ in false }.blocked < 1, "読まないプログラムでも止まらない")
    }
}
