import Foundation

func versionTests() {
    suite("Version") {
        check(isNewer("v1.4.1", than: "1.4.0"))
        check(isNewer("v1.10.0", than: "1.9.9"), "数として比べる")
        check(!isNewer("v1.4.0", than: "1.4.0"), "同じ版")
        check(!isNewer("v1.3.9", than: "1.4.0"))
        check(isNewer("v1.4", than: "1.3.9"), "桁数が違う")
        check(isNewer("v1.4.0", than: "1.4.0-beta.2"), "正式版はプレリリースより新しい")
        check(!isNewer("v1.4.0-beta.2", than: "1.4.0"))
        check(isNewer("v1.4.0-beta.10", than: "1.4.0-beta.9"), "プレリリースも数として比べる")
        check(!isNewer("v1.4.0", than: "1.4.0-debug"), "-debug はプレリリースではない")
        check(versionParts("v1.4.0"), [1, 4, 0])
        check(preRelease("v1.4.0-rc.1"), "rc.1")
        check(preRelease("v1.4.0-rc.1-debug"), "rc.1")
    }
}
