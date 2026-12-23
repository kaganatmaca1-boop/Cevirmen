import Foundation

enum Lang: String, CaseIterable, Identifiable, Codable, Sendable {
    case tr, zh, en
    var id: String { rawValue }
    var code: String { rawValue.uppercased() }
    var title: String { switch self { case .tr: "Türkçe"; case .zh: "Çince"; case .en: "İngilizce" } }
    var voice: String { switch self { case .tr: "tr-TR"; case .zh: "zh-CN"; case .en: "en-US" } }
    var english: String { switch self { case .tr: "Turkish"; case .zh: "Simplified Chinese"; case .en: "English" } }
    var chinese: String { switch self { case .tr: "土耳其语"; case .zh: "简体中文"; case .en: "英语" } }
}

func pinyinText(_ text: String) -> String? {
    text.applyingTransform(.mandarinToLatin,reverse:false)?
        .replacingOccurrences(of:"(?<=\\p{L})(?=\\d)|(?<=\\d)(?=\\p{L})",with:" ",options:.regularExpression)
}

struct Pair: Equatable, Sendable {
    var from: Lang
    var to: Lang
    var reversed: Pair { Pair(from: to, to: from) }
    func oriented(_ detected: String?) -> Pair {
        detected?.lowercased().split(separator:"-").first.map(String.init) == to.rawValue ? reversed : self
    }
    func prompt(_ text: String) -> String {
        let clean = text.replacingOccurrences(of:"\r", with:" ").replacingOccurrences(of:"\u{feff}",with:"")
            .replacingOccurrences(of:"<｜hy_",with:"< hy_")
        if from == .zh || to == .zh {
            return "将以下文本翻译为\(to.chinese)，注意只需要输出翻译后的结果，不要额外解释：\n\n" + clean
        }
        return "Translate the following text into \(to.english). Note that you should only output the translated result without any additional explanation:\n\n" + clean
    }
}

struct Line: Identifiable, Codable, Sendable {
    var id = UUID()
    let source: String
    var target: String
    let from: Lang
    let to: Lang
    var failed = false
}

// Running rate excludes already installed bytes and smooths brief CDN pauses.
struct Meter {
    var lastTime: TimeInterval?
    var lastBytes: Int64 = 0
    var bytesPerSecond = 0.0
    var fraction = 0.0
    var amount = ""
    var rate = ""
    var eta = ""
    mutating func update(bytes: Int64, total: Int64, now: TimeInterval) {
        guard total > 0 else { return }
        let n = min(total,max(0,bytes))
        fraction = Double(n) / Double(total)
        amount = "\(n / 1_000_000) / \(total / 1_000_000) MB"
        if lastTime == nil || n < lastBytes {
            lastBytes = n
            lastTime = now
            bytesPerSecond = 0
            rate = ""
            eta = ""
        }
        let elapsed = now - (lastTime ?? now)
        if elapsed >= 0.7 {
            let instant = Double(n - lastBytes) / elapsed
            bytesPerSecond = bytesPerSecond > 0 ? 0.72 * bytesPerSecond + 0.28 * instant : instant
            lastTime = now
            lastBytes = n
        }
        if bytesPerSecond > 0 && n < total {
            rate = bytesPerSecond >= 1_000_000
                ? String(format:"%.1f MB/sn", bytesPerSecond / 1e6).replacingOccurrences(of:".",with:",")
                : "\(max(1,Int(bytesPerSecond / 1000))) KB/sn"
            let s = max(1,Int(ceil(Double(total-n) / bytesPerSecond)))
            eta = s >= 3600 ? "≈ \(s/3600) sa \(s%3600/60) dk" :
                s >= 60 ? "≈ \(s/60) dk \(s%60) sn" : "≈ \(s) sn"
        } else { rate = ""; eta = "" }
    }
}

struct Asset: Decodable, Sendable {
    let src, path, digest, pack: String
    let bytes: Int64
    static func list(_ data: Data) throws -> [Asset] {
        let selected = try JSONDecoder().decode([Asset].self,from:data)
        guard selected.count == 26, selected.allSatisfy({ $0.src.hasPrefix("https://huggingface.co/") &&
            !$0.path.contains("..") && $0.bytes > 0 && $0.digest.count == 64 }) else { throw CocoaError(.fileReadCorruptFile) }
        return selected
    }
}
