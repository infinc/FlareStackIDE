import Foundation

func refactorTests() {
    suite("Refactor") {
        let base = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: base) }
        let write = { (name: String, text: String) in
            let url = base.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let read = { (name: String) in try String(contentsOf: base.appendingPathComponent(name), encoding: .utf8) }

        try write("utils.py", "def f(): pass\n")
        try write("main.py", "from utils import f\nimport utils\nprint('utils is a word')\n")
        try write("web/index.html", "<script src=\"app.js\"></script>\n")
        try write("web/app.js", "console.log(1)\n")

        let old = base.appendingPathComponent("utils.py"), new = base.appendingPathComponent("helpers.py")
        try FileManager.default.moveItem(at: old, to: new)
        _ = Refactor.apply(in: base, from: old, to: new, isDirectory: false)
        let main = try read("main.py")
        check(main.contains("from helpers import f"), "from の行を直す")
        check(main.contains("import helpers\n"), "import の行を直す")
        check(main.contains("'utils is a word'"), "import 以外の行は変えない")

        let js = base.appendingPathComponent("web/app.js")
        let moved = base.appendingPathComponent("web/js/app.js")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: js, to: moved)
        _ = Refactor.move(in: base, from: js, to: moved, isDirectory: false)
        check(try read("web/index.html"), "<script src=\"js/app.js\"></script>\n", "移動したファイルへの相対パスを直す")
    }
}
