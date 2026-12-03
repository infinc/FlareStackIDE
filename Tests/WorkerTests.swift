import Foundation

func workerTests() {
    suite("ワーカー") {
        let porcelain = """
        \(String(repeating: "a", count: 40)) 1 1 1
        author Alice
        author-time 1700000000
        summary first
        \tline one
        \(String(repeating: "0", count: 40)) 2 2 1
        author Not Committed Yet
        author-time 1700000100
        summary Version of a.txt from a.txt
        \tline two
        """
        let parsed = BlameCore.parse(porcelain)
        check(parsed[1]?["author"] as? String, "Alice", "作者")
        check(parsed[2]?["hash"] as? String, String(repeating: "0", count: 40), "未コミット")
        let round = BlameCore.decode(BlameCore.encode(parsed))
        check(round.keys.sorted(), [1, 2], "JSON を往復しても行番号が残る")
        check(JSONSerialization.isValidJSONObject(BlameCore.encode(parsed)), "JSON にできる")
    }
}
