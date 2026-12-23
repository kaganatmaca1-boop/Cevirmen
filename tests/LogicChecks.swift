import Foundation
@main struct Checks {
    static func main() throws {
        for a in Lang.allCases {
            for b in Lang.allCases where a != b {
                let p = Pair(from:a,to:b)
                precondition(p.oriented(b.rawValue) == p.reversed)
                precondition(p.oriented(a.rawValue) == p)
                precondition(p.oriented("fr") == p)
                precondition(!p.prompt("X\rY").contains("\r"))
                precondition(p.prompt("123").contains(a == .zh || b == .zh ? b.chinese : b.english))
            }
        }
        precondition(pinyinText("会议在11点开始。")?.contains("zài 11 diǎn") == true)
        var m = Meter()
        m.update(bytes: 4000000,total:10000000,now:0)
        precondition(m.eta.isEmpty)
        m.update(bytes: 6000000,total:10000000,now:1)
        precondition(m.eta == "≈ 2 sn" && m.fraction == 0.6)
        m.update(bytes: 10000000,total:10000000,now:3)
        precondition(m.eta.isEmpty && m.rate.isEmpty)
        let data = try Data(contentsOf:URL(fileURLWithPath:"App/Models.json"))
        let items = try Asset.list(data)
        precondition(items.reduce(Int64(0)) { $0+$1.bytes } == 1642433640)
        precondition(Set(items.map(\.path)).count == items.count)
        print("Language pairs, prompt, ETA, model manifest verified")
    }
}
