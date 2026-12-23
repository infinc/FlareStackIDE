import Foundation

func writeFiles(_ files: [String: String], in base: URL) throws {
    for (name, text) in files {
        let url = base.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

private func resolutions(_ files: [String: String], _ source: String) -> [String] {
    let resolver = DependencyResolver(tree: FileTree(Set(files.keys)), content: { files[$0] },
                                      bound: { files[$0].map { DependencyParser.parse($0, name: "x.py").bound } ?? [] })
    let parsed = DependencyParser.parse(files[source]!, name: ProjectPath.name(source))
    if let failure = parsed.failure { return ["失敗: " + failure] }
    let ns = files[source]! as NSString
    return parsed.references.compactMap { raw in
        guard let found = resolver.resolve(raw, from: source) else { return nil }
        if raw.problem == nil, raw.form != .phpInclude { check(ns.substring(with: raw.range), raw.text, "範囲と文字が合う") }
        let mark = raw.conditional ? "?" : ""
        if let name = found.external { return "\(mark)<\(name)>" }
        return "\(mark)\(found.confidence) \(found.target ?? "-")"
    }
}

private func one(_ text: String, _ name: String, _ others: [String: String] = [:]) -> [String] {
    resolutions(others.merging([name: text]) { $1 }, name)
}

func dependencyTests() {
    suite("依存関係: JavaScript / TypeScript") {
        let tree = ["src/a.js": "", "src/b.ts": "", "src/dir/index.tsx": "", "src/style.css": "", "src/both.js": "", "src/both.ts": "", "src/t.ts": "", "src/t.d.ts": ""]
        check(one("import a from './a'\nimport './style.css'\nexport * from './b'\nexport { x } from './dir'\nconst c = require('./a.js')\nimport r, { y as z } from \"react\"\nimport type { T } from './t'\n", "src/m.ts", tree),
              ["exact src/a.js", "exact src/style.css", "exact src/b.ts", "exact src/dir/index.tsx", "exact src/a.js", "<react>", "exact src/t.ts"], "基本の構文")
        check(one("import('./modules/' + name)\nimport(`./x/${n}.js`)\nimport(name)\n", "src/m.js", tree), ["unresolved -", "unresolved -", "unresolved -"], "動的な import は未解決")
        check(one("import('./a.js')\nimport(`./a.js`)\nif (x) {\n  import('./a.js')\n}\nif (x) import('./a.js')\nfunction f() { return require('./a') }\n", "src/m.js", tree),
              ["exact src/a.js", "exact src/a.js", "?exact src/a.js", "?exact src/a.js", "exact src/a.js"], "条件付きは印を付けて確実")
        check(one("import './both'\nimport './b.js'\nimport './none'\nimport '../../x'\n", "src/m.ts", tree), ["probable src/both.ts", "exact src/b.ts", "unresolved -", "unresolved -"], "候補の数で確信度を変える")
        check(one("// import './a'\n/* import './a' */\nconst s = \"import './a'\"\nconst t = `import './a'`\nconst r = /import '.\\/a'/\nx.import('./a')\nx.require('./a')\nobj = { import: './a' }\n", "src/m.js", tree), [], "コメント・文字列・正規表現の中は見ない")
        check(one("const a = b / c; const q = \"x\" / 2\nif (y) /'/.test(z)\nimport './a'\n", "src/m.js", tree), ["exact src/a.js"], "割り算と正規表現を区別する")
        check(one("const v = <p title=\"import './a'\">Don't import x from './a' {f('it')}<b/> it's</p>\nconst w = <><A.B {...p} on={() => import('./a')}>'</A.B></>\nimport './a'\n", "src/m.jsx", tree),
              ["exact src/a.js", "exact src/a.js"], "JSX の文は見ない")
        check(one("const f = <T,>(x: T) => x\nconst g = <T extends X>(x: T) => x\nconst h = <T>(x: T) => x\nimport './a'\n", "src/m.tsx", tree), ["exact src/a.js"], "TSX の型引数")
        check(one("for (; i++<n; ) a<<b\nconst g = (x) => x\nexport { a }\nimport './a'\n", "src/m.jsx", tree).last, "exact src/a.js", "比較とビット演算をタグと間違えない")
        check(one("import './a'\nconst s = 'abc\n", "src/m.js", tree), ["失敗: 文字列が閉じていません"], "壊れたファイルは読まない")
        check(one("import './a'\nfoo(]\n", "src/m.js", tree), ["失敗: カッコの対応が取れません"], "カッコの不一致")
        check(one("const x = [...require('./a')]\njest.mock('./a')\nnew Worker(new URL('./a.js', import.meta.url))\nexport default function from() {}\nexport const from = './a'\n", "src/m.js", tree),
              ["exact src/a.js", "exact src/a.js", "exact src/a.js"], "そのほかの呼び出し")
        check(one("import a from './a' with { type: 'json' }\nimport x from './a?raw'\nimport fs from 'node:fs'\nimport q from '@scope/pkg/deep'\nimport u from 'https://x.dev/a.js'\n", "src/m.js", tree),
              ["exact src/a.js", "exact src/a.js", "<node:fs>", "<@scope/pkg>"], "属性・クエリ・外部")
    }
    suite("依存関係: 別名の設定") {
        let base = ["tsconfig.json": "{ // メモ\n \"extends\": \"./config/base\", \"compilerOptions\": { \"strict\": true, } }",
                    "config/base.json": "{\"compilerOptions\":{\"baseUrl\":\"..\",\"paths\":{\"@/*\":[\"src/*\"],\"two/*\":[\"src/*\",\"lib/*\"],\"one\":[\"src/a.ts\"]}}}",
                    "src/a.ts": "", "src/c.ts": "", "lib/c.ts": ""]
        check(one("import '@/a'\nimport 'one'\nimport 'two/c'\nimport 'two/a'\nimport '@/none'\nimport 'lib/c'\nimport 'react'\n", "src/m.ts", base),
              ["exact src/a.ts", "exact src/a.ts", "probable src/c.ts", "exact src/a.ts", "unresolved -", "exact lib/c.ts", "<react>"], "extends と paths")
        check(one("import '@/a'\n", "src/m.ts", ["src/a.ts": ""]), ["unresolved -"], "設定のない別名は未解決")
        let vite = ["tsconfig.json": "{\"files\":[],\"references\":[{\"path\":\"./tsconfig.app.json\"}]}", "tsconfig.app.json": "{\"compilerOptions\":{\"paths\":{\"@/*\":[\"./src/*\"]}}}", "src/a.ts": ""]
        check(one("import '@/a'\n", "src/m.ts", vite), ["exact src/a.ts"], "references の先の paths")
        let work = ["packages/ui/package.json": "{\"name\":\"@me/ui\",\"main\":\"src/index.ts\"}", "packages/ui/src/index.ts": ""]
        check(one("import '@me/ui'\n", "app/m.ts", work), ["probable packages/ui/src/index.ts"], "ワークスペースのパッケージは推定")
    }
    suite("依存関係: Vue / Svelte / HTML") {
        let tree = ["src/a.js": "", "src/p.png": "", "src/v.css": "", "src/b.vue": ""]
        check(one("<template><img src=\"./p.png\"><p>import x from './a'</p></template>\n<script setup lang=\"ts\">\nimport B from './b.vue'\nconst a: number = 1\n</script>\n<style lang=\"scss\">\n// './x'\n@import './v';\n</style>\n", "src/m.vue", tree),
              ["exact src/p.png", "exact src/b.vue", "exact src/v.css"], "Vue の3つの部分")
        check(one("<script>\nimport './a'\n</script>\n{#if a < b}<img src={x > 1 ? 'y' : 'z'} alt=\"q\"><img src=\"./p.png\">{/if}\n", "src/m.svelte", tree), ["exact src/a.js", "exact src/p.png"], "Svelte の式")
        check(one("<!-- <script src=\"a.js\"></script> -->\n<script src=\"a.js\"></script><link rel=stylesheet href=v.css><a href=\"#x\">1</a><a href=\"mailto:a@b\">2</a><img srcset=\"p.png 1x, p.png 2x\"><img src=\"{{ x }}\"><img src=\"/p.png\"><script>import './a.js'</script><div style=\"background:url(p.png)\"></div>", "src/m.html", tree),
              ["exact src/a.js", "exact src/v.css", "exact src/p.png", "exact src/p.png", "unresolved -", "probable src/p.png", "exact src/a.js", "exact src/p.png"], "HTML の属性")
        check(one("<base href=\"/x/\"><script src=\"a.js\"></script>", "src/m.html", tree), ["unresolved -"], "<base> があると確定しない")
    }
    suite("依存関係: CSS / Markdown / 設定") {
        check(one("/* @import 'a.css'; */\n@import 'a.css';\n@import url(\"a.css\") screen;\nx{background:url(i.png);content:'a.css'}\ny{background:url(data:image/png;base64,AA==)}\nz{background:url(https://x/y.png)}", "m.css", ["a.css": "", "i.png": ""]),
              ["exact a.css", "exact a.css", "exact i.png"], "CSS")
        check(one("// @use 'theme';\n@use 'theme' with ($a: 'b');\n@use 'sass:math';\n@import 'parts/x', 'dup';\nx{background:url('#{$p}/i.png')}", "m.scss", ["_theme.scss": "", "parts/_x.scss": "", "dup.scss": "", "_dup.scss": ""]),
              ["exact _theme.scss", "exact parts/_x.scss", "probable dup.scss", "unresolved -"], "SCSS の部分ファイル")
        check(one("[a](docs/a.md#x \"t\") ![i](<docs/my i.png>) [b](docs/my%20i.png) `[c](docs/a.md)`\n```\n[d](docs/a.md)\n```\n[r]: docs/a.md\n<img src=\"docs/a.md\"> [f](docs/) [g](x(1).md) [h](https://a.b/c.md)\n<!-- [k](docs/a.md) -->\n", "m.md", ["docs/a.md": "", "docs/my i.png": "", "x(1).md": ""]),
              ["exact docs/a.md", "exact docs/a.md", "exact docs/my i.png", "exact docs/my i.png", "exact docs/a.md", "exact docs", "exact x(1).md"], "Markdown")
        check(one("{\"name\":\"main\",\"main\":\"lib/x\",\"exports\":{\".\":{\"import\":\"./lib/x.js\"}},\"scripts\":{\"a\":\"lib/x.js\"},\"files\":[\"lib\",\"lib/**/*.js\"]}", "package.json", ["lib/x.js": ""]),
              ["exact lib/x.js", "exact lib/x.js", "exact lib", "exact lib"], "package.json は決まったキーだけ")
    }
    suite("依存関係: Python") {
        let tree = ["utils.py": "", "pkg/__init__.py": "from .inner import helper\n", "pkg/inner.py": "", "pkg/helper.py": "", "pkg/sub/deep.py": "", "ns/x.py": "", "types.py": "", "dual.py": "", "dual/__init__.py": ""]
        check(one("import utils\nimport os, pkg.inner as i\nfrom pkg import inner\nfrom pkg.sub.deep import a, b\nfrom ns import x\nimport requests.api\n", "m.py", tree),
              ["exact utils.py", "<os>", "exact pkg/inner.py", "exact pkg", "exact pkg/inner.py", "exact pkg/sub/deep.py", "exact ns", "exact ns/x.py", "<requests>"], "絶対 import")
        check(one("from . import inner\nfrom .inner import x\nfrom ..utils import y\nfrom .... import z\n", "pkg/m.py", tree), ["exact pkg", "exact pkg/inner.py", "exact pkg/inner.py", "exact utils.py", "unresolved -"], "相対 import")
        check(one("import types\nimport dual\nfrom pkg import helper\nimport pkg.none\n", "m.py", tree), ["probable types.py", "probable dual.py", "exact pkg", "probable pkg/helper.py", "unresolved -"], "決められないものは推定")
        check(one("\"\"\"\nimport utils\n\"\"\"\n# import utils\ns = 'import utils'\nx = f\"{a}\"\nif TYPE_CHECKING:\n    import utils\ntry: import utils\nexcept ImportError: pass\ndef f():\n    from utils import (a,\n        b)\n    yield from utils\n", "m.py", tree),
              ["?exact utils.py", "?exact utils.py", "exact utils.py"], "文字列とコメントを除き、条件付きに印")
        check(one("importlib.import_module('utils')\nimport_module(name)\n", "m.py", tree), ["unresolved -", "unresolved -"], "動的な import")
        check(one("import inner\n", "pkg/m.py", tree), ["probable pkg/inner.py"], "パッケージ内の素の import は推定")
        check(one("import a.b\n", "m.py", ["a/b.py": "", "src/a/b.py": ""]), ["probable a/b.py"], "名前空間パッケージの候補が複数")
    }
    suite("依存関係: そのほかの言語") {
        check(one("#ifndef A_H\n#define A_H\n#include \"b.h\"\n#include <stdio.h>\n#include \"far.h\"\n// #include \"b.h\"\n#if X\n#include \"b.h\"\n#endif\n#include MACRO\nconst char *s = \"#include \\\"b.h\\\"\";\n#endif\n", "src/a.h", ["src/b.h": "", "include/far.h": ""]),
              ["exact src/b.h", "<stdio.h>", "probable include/far.h", "?exact src/b.h", "unresolved -"], "C の include")
        check(one("require_relative 'b'\nrequire_relative \"b.rb\"\nrequire 'json'\n# require_relative 'b'\n=begin\nrequire_relative 'b'\n=end\nx = <<~T\n  require_relative 'b'\nT\nrequire_relative \"#{x}/b\"\n", "a.rb", ["b.rb": ""]),
              ["exact b.rb", "exact b.rb", "<json>", "unresolved -"], "Ruby")
        check(one("package main\nimport (\n\t\"fmt\"\n\tu \"example.com/app/util\"\n)\n", "main.go", ["go.mod": "module example.com/app\n", "util/u.go": ""]), ["<fmt>", "probable util"], "Go は推定まで")
        check(one("mod a;\nuse crate::a::B;\nuse std::io;\nfn f<'a>(x: &'a str) -> char { '\"' }\n", "src/main.rs", ["Cargo.toml": "", "src/a.rs": ""]), ["probable src/a.rs", "probable src/a.rs", "<std>"], "Rust は推定まで")
        check(one("package a.b;\nimport a.c.D;\nimport java.util.List;\n", "src/a/b/E.java", ["src/a/c/D.java": ""]), ["probable src/a/c/D.java", "<java.util>"], "Java は推定まで")
        check(one("<?php\nrequire __DIR__ . '/b.php';\ninclude $x . 'b.php';\n", "a.php", ["b.php": ""]), ["probable b.php", "unresolved -"], "PHP は推定まで")
        check(one("source ./b.sh\n. \"$X/b.sh\"\n", "a.sh", ["b.sh": ""]), ["probable b.sh", "unresolved -"], "シェルは推定まで")
    }
    suite("依存関係: キャッシュ") {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        try writeFiles(["a.ts": "import './b'\n", "b.ts": "", "c.ts": "import '@/b'\n", "tsconfig.json": "{}", "A.swift": "struct Alpha {}\n", "B.swift": "let x = Alpha()\n", "node_modules/z/i.js": "import './q'\n"], in: base)
        let project = DependencyProject(base)
        var graph = project.refresh()
        check(graph.files, ["A.swift", "B.swift", "a.ts", "b.ts", "c.ts", "tsconfig.json"], "除外フォルダは見ない")
        check(graph.edges.map { "\($0.from)>\($0.to) \($0.confidence) \($0.kind)" }, ["a.ts>b.ts exact module", "B.swift>A.swift probable symbol"], "確実な線と推定の線")
        check(graph.issues["c.ts"]?.count, 1, "未解決を残す")
        _ = project.refresh()
        check(project.work, DependencyProject.Work(parsed: 0, resolved: 0), "変更がなければ何もしない")

        let b = base.appendingPathComponent("a.ts")
        let date = try FileManager.default.attributesOfItem(atPath: b.path)[.modificationDate] as! Date
        try Data("import './c'\n".utf8).write(to: b)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: b.path)
        graph = project.refresh()
        check(graph.edges.contains { $0.from == "a.ts" && $0.to == "c.ts" }, "更新日時を戻した同じ大きさの変更に気付く")
        check(project.work, DependencyProject.Work(parsed: 1, resolved: 1), "変わったファイルだけ")
        try Data("import './c'\n".utf8).write(to: b)
        _ = project.refresh()
        check(project.work, DependencyProject.Work(parsed: 0, resolved: 0), "同じ内容なら解析し直さない")
        try writeFiles(["tsconfig.json": "{\"compilerOptions\":{\"paths\":{\"@/*\":[\"./*\"]}}}"], in: base)
        graph = project.refresh()
        check(graph.edges.contains { $0.from == "c.ts" && $0.to == "b.ts" }, "設定の変更で解決をやり直す")
        check(project.work.resolved > 3, "設定の変更は全ファイルに効く")
        try writeFiles(["b.js": ""], in: base)
        graph = project.refresh()
        check(graph.edges.first { $0.from == "c.ts" }?.confidence, .probable, "ファイルの追加で解決をやり直す")
    }
}
