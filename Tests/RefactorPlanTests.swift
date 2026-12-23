import AppKit

private func refactored(_ files: [String: String], _ moves: [(String, String)], accept: Bool = false, _ body: ([String: String], RefactorPlan) throws -> Void) throws {
    let base = try temporaryFolder()
    let saved = RefactorTransaction.directory
    RefactorTransaction.directory = base.appendingPathComponent(".journal")
    defer {
        RefactorTransaction.directory = saved
        try? FileManager.default.removeItem(at: base)
    }
    let project = base.appendingPathComponent("p")
    try writeFiles(files, in: project)
    var plan = Refactor.plan(in: project, moves: moves.map { (project.appendingPathComponent($0.0), project.appendingPathComponent($0.1)) })
    if accept { plan.reviews.indices.forEach { plan.accept($0) } }
    let transaction = try plan.transaction(title: "t")
    for move in transaction.moves { try FileManager.default.createDirectory(atPath: (move.to as NSString).deletingLastPathComponent, withIntermediateDirectories: true) }
    try transaction.run()
    func read() -> [String: String] {
        Dictionary(uniqueKeysWithValues: ProjectFiles.list(ProjectFiles.root(project)).compactMap { item in
            (try? String(contentsOf: project.appendingPathComponent(item.path), encoding: .utf8)).map { (item.path, $0) }
        })
    }
    try body(read(), plan)
    try transaction.inverse().run()
    check(read(), files, "元に戻すと最初と同じ")
}

private func python(_ text: String, accept: Bool = false, _ extra: [String: String] = [:]) throws -> (text: String, reasons: [String]) {
    var result = ("", [String]())
    try refactored(extra.merging(["utils.py": "def run(): return 1\n", "m.py": text]) { $1 }, [("utils.py", "tools.py")], accept: accept) { result = ($0["m.py"] ?? "", $1.reviews.map(\.reason)) }
    return result
}

func refactorPlanTests() {
    suite("リファクタリング: 確実な参照だけ") {
        try refactored([
            "src/a.js": "// './b' と import './b'\nimport './b'\nconst s = './b.js'\nconst t = 'b'\nif (x) import('./b.js')\nimport('./' + n)\n",
            "src/b.js": "import './a'\n", "src/same/b.js": "", "src/same/c.js": "import './b'\n", "memo.txt": "src/b.js を見る\n", "README.md": "[x](src/b.js) `src/b.js`\n",
        ], [("src/b.js", "lib/new.js")]) { files, plan in
            check(files["src/a.js"], "// './b' と import './b'\nimport '../lib/new'\nconst s = './b.js'\nconst t = 'b'\nif (x) import('../lib/new.js')\nimport('./' + n)\n", "コメント・文字列・動的な import は変えない")
            check(files["lib/new.js"], "import '../src/a'\n", "移動したファイル自身の参照")
            check(files["src/same/c.js"], "import './b'\n", "別の場所の同名ファイル")
            check(files["README.md"], "[x](lib/new.js) `src/b.js`\n", "Markdown のリンクだけ")
            check(plan.reviews.map { "\($0.path):\($0.line)" }, ["README.md:1", "memo.txt:1", "src/a.js:3", "src/a.js:6"], "要確認に出す")
        }
        try refactored(["a.ts": "import './b.js'\nimport './d'\nimport d from './d/index'\n", "b.ts": "", "d/index.ts": ""], [("b.ts", "c.ts"), ("d", "e")]) { files, _ in
            check(files["a.ts"], "import './c.js'\nimport './e'\nimport d from './e/index'\n", "拡張子と index の書き方を保つ")
        }
        try refactored(["a.js": "import './b'\n", "b.js": "", "c/d.js": ""], [("b.js", "c.js")]) { files, _ in check(files["a.js"], "import './c'\n") }
        try refactored(["a.js": "import './b'\n", "b.js": "", "c.ts": ""], [("b.js", "c.js")]) { files, plan in
            check(files["a.js"], "import './b'\n", "移動先が曖昧になるときは変えない")
            check(plan.reviews.map(\.reason), ["新しい場所を1つに決められません"])
        }
    }
    suite("リファクタリング: 大文字と小文字だけの変更") {
        try refactored(["a.js": "import './button'\n", "button.js": ""], [("button.js", "Button.js")]) { files, _ in
            check(files["a.js"], "import './Button'\n")
            check(files.keys.sorted(), ["Button.js", "a.js"])
        }
    }
    suite("リファクタリング: 別名と設定") {
        try refactored(["tsconfig.json": "{\n  // 別名\n  \"compilerOptions\": { \"paths\": { \"@/*\": [\"./src/*\"] } },\n  \"include\": [\"src/**/*\"]\n}\n", "src/a.ts": "import '@/x/b'\n", "src/x/b.ts": ""], [("src/x/b.ts", "src/y/c.ts")]) { files, _ in
            check(files["src/a.ts"], "import '@/y/c'\n", "別名を保つ")
        }
        try refactored(["tsconfig.json": "{\n  // 別名\n  \"compilerOptions\": { \"paths\": { \"@/*\": [\"./src/*\"] } },\n  \"include\": [\"src/**/*\"]\n}\n", "src/a.ts": "import '@/b'\n", "src/b.ts": ""], [("src", "core")]) { files, _ in
            check(files["core/a.ts"], "import '@/b'\n", "設定が追従すれば import は変えない")
            check(files["tsconfig.json"], "{\n  // 別名\n  \"compilerOptions\": { \"paths\": { \"@/*\": [\"./core/*\"] } },\n  \"include\": [\"core/**/*\"]\n}\n", "tsconfig のパス")
        }
        try refactored(["a.vue": "<template><img src=\"./i.png\"></template>\n<script>\nimport './b'\n</script>\n", "i.png": "x", "b.js": "", "m.md": "![](i.png)\n", "s.scss": "@use 'v';\n", "_v.scss": ""], [("i.png", "img/my i.png"), ("b.js", "c.js"), ("_v.scss", "x/_w.scss")]) { files, _ in
            check(files["a.vue"], "<template><img src=\"./img/my%20i.png\"></template>\n<script>\nimport './c'\n</script>\n", "Vue")
            check(files["m.md"], "![](img/my%20i.png)\n", "空白を含む名前")
            check(files["s.scss"], "@use 'x/w';\n", "SCSS の部分ファイルの書き方を保つ")
        }
        try refactored(["a.c": "#include \"b.h\"\nchar *s = \"b.h\";\n", "b.h": "", "r.rb": "require_relative 'q'\n", "q.rb": "", "l.lua": "require 'n'\n", "n.lua": ""], [("b.h", "inc/c.h"), ("q.rb", "z.rb"), ("n.lua", "k.lua")]) { files, plan in
            check(files["a.c"], "#include \"inc/c.h\"\nchar *s = \"b.h\";\n", "C")
            check(files["r.rb"], "require_relative 'z'\n", "Ruby")
            check(files["l.lua"], "require 'n'\n", "段階 B は変えない")
            check(plan.reviews.contains { $0.path == "l.lua" }, "段階 B は要確認")
        }
    }
    suite("リファクタリング: Python の名前") {
        check(try python("import utils\n\ndef f():\n    return utils.run() + x.utils.run()\n").text, "import tools\n\ndef f():\n    return tools.run() + x.utils.run()\n", "安全なら使用箇所も変える")
        check(try python("from utils import run\nimport utils as u\nu.run()\n").text, "from tools import run\nimport tools as u\nu.run()\n", "名前が変わらない書き方")
        let kept = [
            ("import utils\ndef example(utils):\n    utils.run()\n", "引数"), ("import utils\nutils = 1\n", "代入"), ("import utils\nx = [utils for utils in y]\nutils.run()\n", "内包表記"),
            ("import utils\nfor utils in y: pass\n", "for"), ("import utils\nwith a as utils: pass\n", "with"), ("import utils\ntry: pass\nexcept E as utils: pass\n", "except"),
            ("import utils\ndef f():\n    global utils\n", "global"), ("import utils\nclass utils: pass\n", "クラス"), ("import utils\ntools = 1\nutils.run()\n", "新しい名前との衝突"),
            ("import utils\n__all__ = ['utils']\n", "__all__"), ("import utils\neval('1')\n", "eval"), ("from os import *\nimport utils\n", "import *"), ("def f():\n    import utils\n    utils.run()\n", "関数の中の import"),
            ("import utils\nx = f'{utils.run()}'\n", "f 文字列"), ("import utils\nx: 'utils.T' = 1\n", "文字列の型注釈"), ("import utils\nfrom django import utils\nutils.run()\n", "別の import"), ("import utils\nf(utils)\n", "名前だけの使用"),
            ("try:\n    import utils\nexcept ImportError:\n    utils = None\n", "try"), ("import utils\nif (utils := 1): pass\n", "代入式"),
        ]
        for (text, label) in kept {
            let result = try python(text)
            check(result.text, text, label + ": 変えない")
            check(!result.reasons.isEmpty, label + ": 要確認に出す")
        }
        let chosen = try python("import utils\ndef example(utils):\n    utils.run()\nutils.run()\n", accept: true)
        check(chosen.text, "import tools as utils\ndef example(utils):\n    utils.run()\nutils.run()\n", "選んだときだけ as を使う")
        check(try python("import json\n", ["x.py": ""]).text, "import json\n")
        try refactored(["pkg/__init__.py": "", "pkg/a.py": "from . import b\nfrom .b import x\nb.x\n", "pkg/b.py": "x = 1\n", "m.py": "import pkg.b\nimport pkg.a\nfrom pkg import b, a\nfrom pkg import b as q\npkg.b.x\npkg.a\nb.x\n"], [("pkg/b.py", "pkg/c.py")]) { files, _ in
            check(files["pkg/a.py"], "from . import c\nfrom .c import x\nc.x\n", "パッケージの中")
            check(files["m.py"], "import pkg.c\nimport pkg.a\nfrom pkg import c, a\nfrom pkg import c as q\npkg.c.x\npkg.a\nc.x\n", "パッケージ経由")
        }
        try refactored(["pkg/__init__.py": "", "pkg/a.py": "from . import b\nfrom .b import x\n", "pkg/b.py": "x = 1\n", "m.py": "from pkg.a import x\nfrom pkg import a\nimport pkg.a\nprint(a.x, pkg.a.x)\n", "sub/__init__.py": ""], [("pkg/a.py", "sub/a.py")]) { files, _ in
            check(files["sub/a.py"], "from pkg import b\nfrom pkg.b import x\n", "別のパッケージへの移動")
            check(files["m.py"], "from sub.a import x\nfrom sub import a\nimport sub.a\nprint(a.x, sub.a.x)\n", "使う側")
        }
        try refactored(["utils.py": "", "m.py": "import utils\nutils.x\n", "s.py": "p = 'pkg.utils.x'\n"], [("utils.py", "my-tools.py")]) { files, plan in
            check(files["m.py"], "import utils\nutils.x\n", "使えない名前では変えない")
            check(plan.reviews.map(\.reason), ["Python の名前として使えません"])
        }
        try refactored(["foo.py": "", "m.py": "import json\n"], [("foo.py", "json.py")]) { _, plan in
            check(plan.reviews.first?.reason.contains("外部") ?? false, "標準ライブラリを隠す名前を知らせる")
        }
    }
    suite("リファクタリング: 文字コードと改行") {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let encoding = TextEncoding.all.first { $0.id == "shift_jis" }!
        let format = TextFormat(encoding: encoding, lineEnding: .crlf)
        let file = base.appendingPathComponent("a.py")
        try TextFile.write("# 日本語のコメントです\nfrom utils import x\n", to: file, format: format, atomically: true)
        try writeFiles(["utils.py": "x = 1\n"], in: base)
        let saved = RefactorTransaction.directory
        RefactorTransaction.directory = base.appendingPathComponent(".j")
        defer { RefactorTransaction.directory = saved }
        let plan = Refactor.plan(in: base, moves: [(base.appendingPathComponent("utils.py"), base.appendingPathComponent("tools.py"))])
        try plan.transaction(title: "t").run()
        let read = TextFile.read(file)
        check(read?.text, "# 日本語のコメントです\nfrom tools import x\n")
        check(read?.format, format, "Shift_JIS と CRLF を保つ")
    }
}

func refactorWindowTests() {
    NativePlugins.enabled = false
    _ = NSApplication.shared
    suite("リファクタリング: 画面からの移動と元に戻す") {
        let base = try temporaryFolder(), saved = RefactorTransaction.directory
        RefactorTransaction.directory = base.appendingPathComponent(".journal")
        defer {
            RefactorTransaction.directory = saved
            try? FileManager.default.removeItem(at: base)
        }
        let project = base.appendingPathComponent("p"), main = project.appendingPathComponent("main.js")
        for folder in ["lib", "ui"] { try FileManager.default.createDirectory(at: project.appendingPathComponent(folder), withIntermediateDirectories: true) }
        let before = "import './lib/a'\n// ./lib/a\n"
        try before.write(to: main, atomically: true, encoding: .utf8)
        let old = project.appendingPathComponent("lib/a.js"), new = project.appendingPathComponent("ui/a.js")
        try "export {}\n".write(to: old, atomically: true, encoding: .utf8)
        let editor = EditorWindowController(project: Project(name: "t", path: project.path)), window = editor.window!
        defer { window.close() }
        func wait(_ done: () -> Bool) -> Bool {
            let limit = Date().addingTimeInterval(5)
            while !done(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return done()
        }
        func buttons(_ view: NSView) -> [NSButton] { view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons($0) } }
        func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

        editor.relocate([(old, new)], title: "移動", refactor: true)
        check(wait { window.attachedSheet != nil }, "差分の画面が出る")
        check(read(main), before, "実行するまで変えない")
        let run = window.attachedSheet?.contentView.map(buttons)?.first { $0.title == L("実行") }
        check(run != nil, "実行ボタンがある")
        run?.performClick(nil)
        check(wait { FileManager.default.fileExists(atPath: new.path) }, "実行すると移動する")
        check(read(main), "import './ui/a'\n// ./lib/a\n", "依存している参照だけ書き換える")
        check(editor.refactorCommands.count, 1)
        editor.refactorCommands.first?.perform()
        check(read(main), before, "コマンドパレットから元に戻す")
        check(FileManager.default.fileExists(atPath: old.path) && !FileManager.default.fileExists(atPath: new.path), "場所も戻る")
    }
}
