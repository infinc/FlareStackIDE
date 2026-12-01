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

        try write("pkg/utils.py", "x = 1\n")
        try write("pkg/run.py", "import utils\nfrom utils import x\nfrom . import utils as u\nfrom .utils import x\nfrom django import utils\nimport os, utils\n")
        try write("app.py", "from pkg import utils\nfrom pkg.utils import x\nfrom django import utils\n")
        try write("other.py", "from django import utils\nimport utils\n")
        try write("venv/pyvenv.cfg", "home = /usr/bin\n")
        try write("venv/lib/m.py", "from . import utils\n")
        try write("node/app.js", "import utils from 'utils'\n")
        let oldPkg = base.appendingPathComponent("pkg/utils.py"), newPkg = base.appendingPathComponent("pkg/tools.py")
        try FileManager.default.moveItem(at: oldPkg, to: newPkg)
        _ = Refactor.apply(in: base, from: oldPkg, to: newPkg, isDirectory: false)
        check(try read("pkg/run.py"), "import tools\nfrom tools import x\nfrom . import tools as u\nfrom .tools import x\nfrom django import utils\nimport os, tools\n",
              "同じフォルダの import と相対 import を直し、別のパッケージは変えない")
        check(try read("app.py"), "from pkg import tools\nfrom pkg.tools import x\nfrom django import utils\n", "パッケージ経由の import を直す")
        check(try read("other.py"), "from django import utils\nimport utils\n", "別のフォルダの同名モジュールは変えない")
        check(try read("venv/lib/m.py"), "from . import utils\n", "仮想環境の中は変えない")
        check(try read("node/app.js"), "import utils from 'utils'\n", "別のフォルダの JS は変えない")

        let js = base.appendingPathComponent("web/app.js")
        let moved = base.appendingPathComponent("web/js/app.js")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: js, to: moved)
        _ = Refactor.move(in: base, from: js, to: moved, isDirectory: false)
        check(try read("web/index.html"), "<script src=\"js/app.js\"></script>\n", "移動したファイルへの相対パスを直す")
    }
}
