import Foundation
import MLX
import WhisperKit

@main struct Check {
    static func main() async {
        setvbuf(stdout,nil,_IOLBF,0)
        do {
            let root = URL.temporaryDirectory.appendingPathComponent("SesKopruTests")
            let data = try Data(contentsOf: URL(fileURLWithPath:"App/Models.json"))
            let mode = CommandLine.arguments[1]
            let speech = mode == "speech"
            let files = try Models.files(at:root, manifest:data).filter { ($0.group != "Hy-MT3") == speech }
            precondition(!files.isEmpty)
            try await Transfer.fetch(files) { name, bytes, total in
                if bytes == total { print("VERIFIED \(name) \(bytes)") }
            }
            try await Transfer.fetch(files) {_,_,_ in }
            if speech {
                let kit = try await Models.whisper(at:root, first:true)
                for (name,lang) in [("tr1",Lang.tr),("tr2",.tr),("zh",.zh),("en",.en)] {
                    let file = "tests/audio/" + name
                    let ref = try String(contentsOfFile:file + ".txt",encoding:.utf8)
                    let raw = try Data(contentsOf:URL(fileURLWithPath:file+".wav"))
                    guard let range = raw.range(of:Data("data".utf8)) else { throw InterpreterError.silence }
                    let audio = raw.dropFirst(range.upperBound+4).withUnsafeBytes { buf -> [Float] in
                        (0..<(buf.count/2)).map { Float(buf.loadUnaligned(fromByteOffset:$0*2,as:Int16.self))/32768 }
                    }
                    let pair = Pair(from:lang,to:lang == .tr ? .zh : .tr)
                    let began = ProcessInfo.processInfo.systemUptime
                    let result = try await Models.recognize(audio, kit:kit, pair:pair, auto:false)
                    print("REF \(name) \(ref)")
                    print("RESULT \(name) \(result.0)")
                    print(String(format:"TIME \(name) %.1f s audio, %.1f s",Double(audio.count)/16000,ProcessInfo.processInfo.systemUptime-began))
                    let detected = try await Models.recognize(audio,kit:kit,pair:pair.reversed,auto:true)
                    print("AUTO \(name) \(detected.1.from.code) \(detected.0)")
                    precondition(detected.1.from == lang)
                }
            } else {
                try await Device.withDefaultDevice(.cpu) {
                    let model = try await Models.translation(at:root)
                    if mode == "label" { for text in ["小心轻放","品名：不锈钢法兰","数量：300 件","严禁烟火","请存放在干燥通风的仓库内，避免阳光直射。","净重","生产日期：2026年12月1日"] {
                        let answer = try await Models.convert(text,pair:Pair(from:.zh,to:.tr),model:model) { _ in }
                        print("LABEL \(text) => \(answer)")
                    }; return }
                    for (from,text) in [(Lang.tr,"Toplantı saat üçte başlayacak."),(.zh,"会议将在三点开始。"),(.en,"The meeting starts at three.")] {
                        for to in Lang.allCases where from != to {
                            let answer = try await Models.convert(text,pair:Pair(from:from,to:to), model:model) { _ in }
                            print("TRANSLATE \(from.code) \(to.code) \(answer)")
                        }
                    }
                }
            }
        } catch {
            print("ERROR \(error) \(error.localizedDescription)")
            exit(1)
        }
    }
}
