import Foundation

func pluginTrustTests(root: URL) {
    suite("PluginTrust") {
        check(PluginTrust.sha256(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256")

        let data = Data("hello".utf8)
        let hash = PluginTrust.sha256(data)
        var threw = false
        do { try PluginTrust.checkFile("a.js", data: data, hashes: ["a.js": hash], name: "x") } catch { threw = true }
        check(!threw, "ハッシュが一致すれば通る")
        threw = false
        do { try PluginTrust.checkFile("a.js", data: Data("hellO".utf8), hashes: ["a.js": hash], name: "x") } catch { threw = true }
        check(threw, "1文字でも違えば止める")
        threw = false
        do { try PluginTrust.checkFile("b.js", data: data, hashes: ["a.js": hash], name: "x") } catch { threw = true }
        check(threw, "hashes にないファイルは止める")

        check(!PluginTrust.isSigned(data, signature: nil), "署名なし")
        check(!PluginTrust.isSigned(data, signature: Data("not base64!".utf8)), "壊れた署名")

        let catalog = root.appendingPathComponent("plugins")
        let manifest = try Data(contentsOf: catalog.appendingPathComponent("index.json"))
        let signature = try Data(contentsOf: catalog.appendingPathComponent("index.sig"))
        check(PluginTrust.isSigned(manifest, signature: signature), "公開中の index.json の署名は有効")
        var tampered = manifest
        tampered[tampered.startIndex] ^= 0x01
        check(!PluginTrust.isSigned(tampered, signature: signature), "1バイト変えると署名が合わない")

        threw = false
        do { try PluginTrust.checkManifest(tampered, signature: signature, name: "x") } catch { threw = true }
        check(threw || PluginTrust.allowUnsigned, "改ざんされた plugin.json は入れない")
    }
}
