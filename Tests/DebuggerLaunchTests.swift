import Foundation

func debuggerLaunchTests() {
    suite("Debugger の起動構成") {
        check(SharedRunConfig.arguments(#"--name "a b" 'c d' e\ f"#), ["--name", "a b", "c d", "e f"], "引数の分割")
        check(SharedRunConfig.arguments("  "), [], "空の引数")
        check(SharedRunConfig.arguments(#"x """#), ["x", ""], "空の引用")
        check(SharedRunConfig.environment("export A=1\n# c\nB = 'two words'\n1X=bad\nC=\"q\""), ["A": "1", "B": "two words", "C": "q"], "環境変数")
        let base = URL(fileURLWithPath: "/tmp/project")
        let config = SharedRunConfig(id: "1", name: "n", directory: "sub", script: "main.py", environment: "K=V", parameters: "-v 2")
        let options = config.options(base: base)
        check(options.cwd.path, "/tmp/project/sub", "作業フォルダ")
        check(options.args, ["-v", "2"], "パラメータ")
        check(options.env, ["K": "V"], "起動構成の環境変数")
        check(SharedRunConfig(id: "2", name: "go", script: "go run .").program(base: base) == nil, "コマンドはデバッグしない")
        let defaults = UserDefaults(suiteName: "FlareStackTests.debugger")!
        defaults.removePersistentDomain(forName: "FlareStackTests.debugger")
        defaults.set(#"{"configs":[{"id":"a","name":"A","directory":"","script":"x.js"}],"selected":"a"}"#.data(using: .utf8), forKey: "Runner./p")
        let loaded = SharedRunConfig.load(project: "/p", defaults: defaults)
        check(loaded.configs.first?.script, "x.js", "Runner の保存形式を読む（古い項目なし）")
        check(loaded.selected, "a", "選んでいる起動構成")
        check(TypeScriptRuntime.nodeVersion("v22.11.0\n"), [22, 11, 0], "node の版")
        check(TypeScriptRuntime.needsFlag("v22.6.0"), true, "22.6 は型の除去にフラグが要る")
        check(TypeScriptRuntime.needsFlag("v24.1.0"), false, "24 はフラグなし")
        let ts = URL(fileURLWithPath: "/nonexistent/a.ts")
        let root = URL(fileURLWithPath: "/nonexistent")
        check(TypeScriptRuntime.choose(file: ts, root: root, nodeVersion: "v24.0.0", globalTsx: nil), .stripTypes, "Node 24 は型の除去")
        check(TypeScriptRuntime.choose(file: ts, root: root, nodeVersion: "v20.0.0", globalTsx: nil), .unavailable, "Node 20 は動かせない")
        check(TypeScriptRuntime.choose(file: URL(fileURLWithPath: "/nonexistent/a.tsx"), root: root, nodeVersion: "v24.0.0", globalTsx: nil), .unavailable, ".tsx は tsx が必要")
        check(TypeScriptRuntime.choose(file: ts, root: root, nodeVersion: "v20.0.0", globalTsx: "/usr/local/bin/tsx"), .tsx("/usr/local/bin/tsx"), "PATH の tsx")
    }
}
