// Simulator-only visual fixtures. These sources are never part of SesKopru.
import SwiftUI
@main struct Screens:App {
    @StateObject var studio = Studio()
    @State private var taps = 0
    var body:some Scene { WindowGroup {
        ContentView(studio:studio)
            .onReceive(NotificationCenter.default.publisher(for:Haptic.played)) { _ in taps += 1 }
            .overlay(alignment:.bottom) {
                if CommandLine.arguments.last == "controls" { Text("TAPS \(taps)").font(.caption) }
            }
    } }
}
@MainActor final class Studio:ObservableObject {
    @Published var ready = true
    @Published var live = true
    @Published var automatic = true
    @Published var source = Lang.tr { didSet { if source == target { target = oldValue } } }
    @Published var target = Lang.zh
    @Published var autoSpeak = false
    @Published var remember = false
    @Published var haptics = true
    @Published var speed = 0.48
    @Published var oldModel = "3,09 GB"
    func removeOldModel(){ oldModel = "" }
    @Published var photo: Photo?
    func read(_ image:UIImage){ photo = Photo(image) }
    func closePhoto(){ photo = nil }
    // A drawn carton label with the blocks recognition would return.
    private func label() -> Photo {
        let size = CGSize(width:900,height:1100)
        let lines:[(String,String,CGFloat,CGFloat)] = [("小心轻放","Dikkatli taşıyın",90,96),("品名：不锈钢法兰","Ürün: paslanmaz çelik flanş",300,54),
            ("数量：300 件","Miktar: 300 adet",420,54),("SG-MR-028","",540,54),("请存放在干燥通风的仓库内，避免阳光直射","Kuru ve havalandırılan depoda saklayın, güneşten koruyun",700,40)]
        let image = UIGraphicsImageRenderer(size:size).image { c in
            UIColor(red:0.86,green:0.74,blue:0.58,alpha:1).setFill(); c.fill(CGRect(origin:.zero,size:size))
            for l in lines { (l.0 as NSString).draw(at:CGPoint(x:60,y:l.2),withAttributes:[.font:UIFont.boldSystemFont(ofSize:l.3)]) }
        }
        var photo = Photo(image)
        photo.blocks = lines.map { l in
            let w = (l.0 as NSString).size(withAttributes:[.font:UIFont.boldSystemFont(ofSize:l.3)])
            var b = PhotoBlock(box:CGRect(x:60/900,y:l.2/1100,width:w.width/900,height:w.height/1100),source:l.0,lines:1)
            b.target = l.1; b.fixed = l.1.isEmpty
            return b
        }
        photo.stage = .done
        return photo
    }
    @Published var rows = [Line]()
    @Published var listening = false
    var loading=false, busy=false, paused=false, canPause=true, denied=false
    var sizeLabel = "1,64 GB", status = "", stage = "Hy-MT3", partial = ""
    var amount = "388 / 1642 MB", rate = "6,2 MB/sn", eta = "≈ 3 dk 22 sn"
    var fraction = 0.236, queueCount = 0
    var speakingID: UUID?
    var level:Float = 0.63
    var waveform = (0..<44).map { i in Float(abs(sin(Double(i)*0.51)*cos(Double(i)*0.17))) }
    var activeLanguage:Lang?
    init(){
        switch CommandLine.arguments.last {
        case "setup": ready=false; loading=true
        case "photo": photo = label()
        case "silent": listening=true; level=0
        case "live": listening=true; activeLanguage = .tr; partial = "Toplantıyı yarın sabah saat ona alabilir miyiz?"
        case "thread":
            rows = (1...12).map { Line(source:"Toplantı saat \($0)'te.",target:"会议在\($0)点开始。",from:.tr,to:.zh) }
        case "result", "controls": rows = [Line(source:"Toplantıyı yarın sabah saat ona alabilir miyiz?", target:"我们可以把会议改到明天上午十点吗？", from:.tr,to:.zh)]
        default: break
        }
    }
    func clear(){}; func pause(){}; func swap(){ source = target }; func prepare(){}
    func speak(_ line:Line){}; func translate(_ text:String){}; func remove(_ line:Line){}
    func hold(_ lang:Lang){ listening=true; status="HELD" }
    func release(cancel:Bool){ status=cancel ? "CANCELLED" : "SUBMITTED"; listening=false }
    func retranslate(_ text:String,line:Line){}
    // Adds a line the way a live translation arrives, empty first and then growing.
    func toggle(){
        let n = rows.count + 1
        rows.append(Line(source:"Toplantı saat \(n)'te.",target:"",from:.tr,to:.zh))
        Task {
            for size in 1...4 {
                try? await Task.sleep(nanoseconds:200_000_000)
                rows[n-1].target = String(repeating:"我们可以把会议改到明天上午\(n)点吗？",count:size)
            }
        }
    }
}
