import Foundation
import CoreGraphics
import NaturalLanguage
import Vision

struct PhotoBlock: Identifiable, Sendable {
    let id = UUID()
    /// Unit coordinates from the top left corner.
    let box: CGRect
    let source: String
    let lines: Int
    var target = ""
    var failed = false
    /// Codes and numbers that stay as they are.
    var fixed = false
}

enum Reader {
    static func read(_ image: CGImage) throws -> [PhotoBlock] {
        var rows = try recognize(image, ["zh-Hans","en-US"])
        // Turkish letters need their own pass; Chinese recognition drops the accents.
        if language(rows.map(\.source).joined(separator:"\n")) != .zh {
            let latin = try recognize(image, ["tr-TR","en-US"])
            if !latin.isEmpty { rows = latin }
        }
        return group(rows, aspect:CGFloat(image.width) / CGFloat(max(1,image.height)))
    }

    private static func recognize(_ image: CGImage, _ wanted: [String]) throws -> [PhotoBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.008
        let known = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = wanted.filter(known.contains)
        try VNImageRequestHandler(cgImage:image, orientation:.up).perform([request])
        return (request.results ?? []).compactMap { item in
            guard let best = item.topCandidates(1).first, best.confidence > 0.2 else { return nil }
            let text = best.string.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let b = item.boundingBox
            return PhotoBlock(box:CGRect(x:b.minX,y:1-b.maxY,width:b.width,height:b.height), source:text, lines:1)
        }
    }

    /// Joins the wrapped lines of one paragraph. Label fields and short items stay separate.
    static func group(_ rows: [PhotoBlock], aspect: CGFloat) -> [PhotoBlock] {
        var out = [PhotoBlock]()
        var last = [CGRect]()
        for row in rows.sorted(by:{ ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }) {
            let match = out.indices.last { i in
                let tail = last[i], h = max(tail.height,row.box.height)
                let gap = row.box.minY - tail.maxY
                let overlap = min(tail.maxX,row.box.maxX) - max(tail.minX,row.box.minX)
                let field = [":","："].contains { out[i].source.contains($0) || row.source.contains($0) }
                return !field && gap > -0.4*h && gap < 0.8*h
                    && min(tail.height,row.box.height) > 0.7*h
                    && abs(tail.minX-row.box.minX)*aspect < 1.5*h
                    && overlap > 0.5*min(tail.width,row.box.width)
                    && tail.width > 0.85*row.box.width
                    && out[i].source.count >= 8 && out[i].source.count + row.source.count <= 300
                    && !"。.!?！？".contains(out[i].source.last ?? " ")
            }
            if let i = match {
                let space = han(out[i].source) > 0 || han(row.source) > 0 ? "" : " "
                out[i] = PhotoBlock(box:out[i].box.union(row.box), source:out[i].source + space + row.source, lines:out[i].lines + 1)
                last[i] = row.box
            } else {
                out.append(row)
                last.append(row.box)
            }
        }
        return out
    }

    static func han(_ text: String) -> Int {
        text.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }.count
    }

    static func language(_ text: String) -> Lang? {
        let chinese = han(text)
        let letters = text.unicodeScalars.filter(CharacterSet.letters.contains).count
        if chinese >= 2 && Double(chinese) >= 0.12 * Double(letters) { return .zh }
        guard letters >= 3 else { return nil }
        if text.unicodeScalars.contains(where:{ "ğĞşŞıİ".unicodeScalars.contains($0) }) { return .tr }
        let guess = NLLanguageRecognizer()
        guess.languageConstraints = [.turkish,.english]
        guess.processString(text)
        return guess.dominantLanguage == .turkish ? .tr : .en
    }

    /// Turkish is preferred as the reading language, otherwise the other side of the chosen pair.
    static func direction(_ from: Lang, _ pair: Pair) -> Pair {
        let sides = [pair.from,pair.to]
        if from != .tr, sides.contains(.tr) { return Pair(from:from,to:.tr) }
        return Pair(from:from,to:sides.first { $0 != from } ?? .tr)
    }

    static func translatable(_ text: String, _ from: Lang) -> Bool {
        if from == .zh { return han(text) > 0 }
        return text.split(whereSeparator:{ !$0.isLetter && !$0.isNumber }).contains { word in
            word.count >= 3 && word.allSatisfy(\.isLetter) && (word.count >= 4 || word.contains(where:\.isLowercase))
        }
    }
}
