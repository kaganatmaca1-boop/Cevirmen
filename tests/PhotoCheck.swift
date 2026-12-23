import Foundation
import CoreGraphics
import CoreText

// Draws labels, reads them back with Vision and checks what would be translated.
@main struct PhotoCheck {
    static func draw(_ lines: [(String,CGFloat,CGFloat)]) -> CGImage {
        let c = CGContext(data:nil,width:1400,height:1400,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red:0.93,green:0.86,blue:0.74,alpha:1))
        c.fill(CGRect(x:0,y:0,width:1400,height:1400))
        for (text,y,size) in lines {
            let font = CTFontCreateWithName("PingFangSC-Regular" as CFString,size,nil)
            let s = NSAttributedString(string:text,attributes:[NSAttributedString.Key(kCTFontAttributeName as String):font])
            c.textPosition = CGPoint(x:80,y:1400-y-size)
            CTLineDraw(CTLineCreateWithAttributedString(s),c)
        }
        return c.makeImage()!
    }
    static func main() throws {
        let label = try Reader.read(draw([("小心轻放",80,120),("品名：不锈钢法兰",330,64),("数量：300 件",450,64),("SG-MR-028",570,64),
            ("请将本产品存放在干燥通风的仓库内避免阳光直射",800,50),("并且不要与酸性或者碱性的化学物品混放在一起",872,50)]))
        for b in label { print("BLOCK",b.lines,b.source,b.box) }
        let all = label.map(\.source).joined(separator:"\n")
        precondition(Reader.language(all) == .zh)
        precondition(label.contains { $0.source == "小心轻放" && $0.box.minY < 0.12 })
        precondition(label.contains { $0.source.contains("不锈钢法兰") && $0.lines == 1 })
        precondition(label.contains { $0.source.contains("300") && $0.lines == 1 })
        precondition(label.contains { $0.source.contains("028") && !Reader.translatable($0.source,.zh) })
        precondition(label.contains { $0.lines == 2 && $0.source.contains("阳光直射并且") })

        let turkish = try Reader.read(draw([("Şarj ünitesi çalışırken kapağı açmayınız",300,54)]))
        print("TR",turkish.map(\.source))
        precondition(Reader.language(turkish.map(\.source).joined()) == .tr)
        precondition(turkish.contains { $0.source.contains("açmayınız") })
        let blank = try Reader.read(draw([]))
        precondition(blank.isEmpty)

        let pair = Pair(from:.tr,to:.zh)
        precondition(Reader.direction(.zh,pair) == Pair(from:.zh,to:.tr))
        precondition(Reader.direction(.tr,pair) == Pair(from:.tr,to:.zh))
        precondition(Reader.direction(.en,pair) == Pair(from:.en,to:.tr))
        precondition(Reader.direction(.zh,Pair(from:.en,to:.zh)) == Pair(from:.zh,to:.en))
        print("Photo reading verified")
    }
}
