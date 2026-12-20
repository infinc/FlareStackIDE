import Foundation

private func spin(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return done()
}

func pluginCompatibilityTests() {
    suite("Swift 版から C API 版へのプラグインの更新") {
        let folder = try temporaryFolder()
        let saved = PluginStore.directoryOverride
        PluginStore.directoryOverride = folder
        defer {
            PluginStore.directoryOverride = saved
            try? FileManager.default.removeItem(at: folder)
        }
        let id = "compat-\(UUID().uuidString.prefix(8).lowercased())"
        func manifest(_ fields: [String: Any]) throws -> Data {
            var base: [String: Any] = ["id": id, "name": "Compat", "author": "test", "symbol": "star", "summary": "", "fileExtensions": [String]()]
            base.merge(fields) { _, new in new }
            return try JSONSerialization.data(withJSONObject: base)
        }
        let swiftOld = try manifest(["version": "1.0.0", "apiVersion": NativePlugins.apiVersion - 1, "files": [NativePlugins.binary]])
        let cNew = try manifest(["version": "2.0.0", "abi": "c", "hostAPI": Int(HostAPI.version), "files": [NativePlugins.binary]])
        let cListed = try manifest(["version": "2.0.0", "abi": "c", "hostAPI": Int(HostAPI.version)])
        let cTooNew = try manifest(["version": "2.0.0", "abi": "c", "hostAPI": Int(HostAPI.version) + 1])

        let installed = PluginStore.folder(id)
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try swiftOld.write(to: installed.appendingPathComponent("plugin.json"))
        try Data().write(to: installed.appendingPathComponent(NativePlugins.binary))
        check(PluginStore.installed(id)?.version, "1.0.0", "古い Swift 版がインストール済み")

        let fetched = try JSONDecoder().decode(PluginInfo.self, from: cNew)
        check(PluginStore.compatibility(fetched) != nil, "インストール済みの plugin.json で調べると C API 版を非対応と誤る")
        check(PluginStore.compatibility(fetched, raw: PluginStore.manifestObject(cNew)) == nil, "取得した plugin.json で調べれば更新できる")

        let listed = try JSONDecoder().decode(PluginInfo.self, from: cListed)
        check(PluginStore.compatibility(listed, raw: PluginStore.manifestObject(cListed)) == nil, "files のない一覧の項目も C API 版は対応")
        let tooNew = try JSONDecoder().decode(PluginInfo.self, from: cTooNew)
        check(PluginStore.compatibility(tooNew, raw: PluginStore.manifestObject(cTooNew)) != nil, "files がなくても hostAPI が新しすぎれば非対応")

        let previous = PluginStore.previousFolder(id)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try cNew.write(to: previous.appendingPathComponent("plugin.json"))
        check(PluginStore.previousVersion(id)?.version, "2.0.0", "戻す版は .previous の plugin.json で調べる")
        check(PluginStore.rollbackableIDs.contains(id), "戻せる版のあるプラグインを一覧にする")
        let outcome = PluginStore.rollbackAll([id])
        check(outcome.done.count + outcome.failed.count, 1, "一括で戻す対象を1つずつ処理する")
        check(PluginStore.rollbackAll([]).done.count, 0, "対象が空なら何もしない")
    }

    suite("配布元から実際に更新する（Swift 版 → C API 版）") {
        let installedFolder = try temporaryFolder()
        let sourceFolder = try temporaryFolder()
        let savedDirectory = PluginStore.directoryOverride
        let savedSource = UserDefaults.standard.string(forKey: "Plugins.Source")
        let savedUnsigned = PluginTrust.allowUnsigned
        PluginStore.directoryOverride = installedFolder
        PluginTrust.allowUnsigned = true
        UserDefaults.standard.set(sourceFolder.absoluteString, forKey: "Plugins.Source")
        defer {
            PluginStore.directoryOverride = savedDirectory
            PluginTrust.allowUnsigned = savedUnsigned
            if let savedSource { UserDefaults.standard.set(savedSource, forKey: "Plugins.Source") } else { UserDefaults.standard.removeObject(forKey: "Plugins.Source") }
            try? FileManager.default.removeItem(at: installedFolder)
            try? FileManager.default.removeItem(at: sourceFolder)
        }
        let id = "e2e-\(UUID().uuidString.prefix(8).lowercased())"
        func manifest(_ fields: [String: Any]) throws -> Data {
            var base: [String: Any] = ["id": id, "name": "E2E", "author": "test", "symbol": "star", "summary": "", "fileExtensions": [String](), "files": [NativePlugins.binary]]
            base.merge(fields) { _, new in new }
            return try JSONSerialization.data(withJSONObject: base)
        }
        func publish(_ data: Data) throws {
            let folder = sourceFolder.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent("plugin.json"))
            try Data("binary".utf8).write(to: folder.appendingPathComponent(NativePlugins.binary))
        }
        func install() -> Error?? {
            var result: Error??
            PluginStore.install(id) { result = .some($0) }
            _ = spin(10) { result != nil }
            return result
        }
        let oldSwift = try manifest(["version": "1.0.0", "apiVersion": NativePlugins.apiVersion])
        try publish(oldSwift)
        let first = install()
        check(first != nil && first! == nil, "最初の Swift 版をインストールできる")
        check(PluginStore.installed(id)?.version, "1.0.0", "1.0.0 が入った")

        try publish(try manifest(["version": "2.0.0", "abi": "c", "hostAPI": Int(HostAPI.version)]))
        let update = install()
        check(update != nil && update! == nil, "インストール済みの Swift 版の上から C API 版へ更新できる")
        check(PluginStore.installed(id)?.version, "2.0.0", "2.0.0 に更新された")
        check(PluginStore.previousVersion(id)?.version, "1.0.0", "前の版を1世代残す")

        try publish(try manifest(["version": "3.0.0", "abi": "c", "hostAPI": Int(HostAPI.version) + 1]))
        let tooNew = install()
        check(tooNew != nil && tooNew! != nil, "新しすぎる hostAPI は更新を断る")
        check(PluginStore.installed(id)?.version, "2.0.0", "断られたときは今の版のまま")
    }

    suite("プラグインの更新失敗の分類") {
        check(PluginStore.failureKind(URLError(.notConnectedToInternet)), "通信", "通信の失敗")
        check(PluginStore.failureKind(NSError(domain: appName, code: 2)), "署名・ハッシュ", "署名・ハッシュの失敗")
        check(PluginStore.failureKind(NSError(domain: appName, code: 3)), "互換性", "互換性の失敗")
        check(PluginStore.failureKind(NSError(domain: appName, code: 1)), "取得", "それ以外")
    }
}
