import Foundation

func projectPluginsTests() {
    suite("プロジェクトごとのプラグイン") {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: NativePlugins.projectDisabledKey)
        defer { defaults.set(saved, forKey: NativePlugins.projectDisabledKey) }
        defaults.removeObject(forKey: NativePlugins.projectDisabledKey)
        let project = URL(fileURLWithPath: "/tmp/fs-project")
        check(NativePlugins.disabled(in: project).isEmpty, "最初は全部使う")
        NativePlugins.setEnabled("lines", false, in: project)
        check(NativePlugins.disabled(in: URL(fileURLWithPath: "/tmp/fs-project/")), ["lines"], "外したものを覚える（末尾の / は同じ扱い）")
        check(NativePlugins.disabled(in: URL(fileURLWithPath: "/tmp/other")).isEmpty, "ほかのプロジェクトには効かない")
        check(NativePlugins.disabled(in: nil).isEmpty, "単一ファイルには効かない")
        NativePlugins.setEnabled("lines", true, in: project)
        check((defaults.dictionary(forKey: NativePlugins.projectDisabledKey) ?? [:]).isEmpty, "全部戻すとキーを消す")
    }
}
