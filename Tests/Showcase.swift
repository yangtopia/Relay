import AppKit

// Compose the app's offscreen views on an original backdrop for the listing.
// Text samples are synthetic. No third-party call or user desktop is captured.
@MainActor enum Showcase {
    static func canvas(_ name:String, size:CGSize, dark:Bool, paint:() -> Void) throws {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width*2),pixelsHigh:Int(size.height*2),
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)!
        let rect = CGRect(origin:.zero,size:size)
        let shades = dark ? [0x112a42,0x16233f,0x422965] : [0x124955,0x142b46,0x34316a]
        NSGradient(colors:shades.map { color($0) })!.draw(in:rect,angle:-22)
        for i in 0...32 {
            let wave = NSBezierPath()
            let top = CGFloat(i) / 32
            for px in stride(from:0,through:Int(size.width)+4,by:4) {
                let x = CGFloat(px) / size.width
                let y = 0.20 + 0.09 * sin(x * 8.6 + top * 2.3) + top * (0.20 + x * 0.45)
                let point = CGPoint(x:CGFloat(px),y:size.height * y)
                if px == 0 { wave.move(to:point) } else { wave.line(to:point) }
            }
            wave.lineWidth = 0.8
            color(dark ? 0xd2b4ff : 0x76ffee,0.035 + cos(top*6.28)*0.02).setStroke()
            wave.stroke()
        }
        paint()
        let file = URL(fileURLWithPath:"docs/screenshots/\(name).jpg")
        try bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.96])!.write(to:file)
    }
    static func color(_ rgb:Int,_ alpha:CGFloat = 1) -> NSColor {
        NSColor(srgbRed:CGFloat(rgb >> 16)/255,green:CGFloat(rgb >> 8 & 255)/255,blue:CGFloat(rgb & 255)/255,alpha:alpha)
    }
    static func label(_ s:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ weight:NSFont.Weight,_ ink:NSColor) {
        (s as NSString).draw(at:NSPoint(x:x,y:y),withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:ink])
    }
    static func example(_ overlay:NSBitmapImageRep, meeting:Bool) throws {
        let scene = NSImage(contentsOfFile:meeting ? "docs/art/meeting.png" : "docs/art/video.png")!
        try canvas(meeting ? "meeting" : "youtube",size:CGSize(width:1280,height:800),dark:meeting) {
            let accent = color(meeting ? 0xd3baff : 0x84f7dc)
            NSApp.applicationIconImage.draw(in:NSRect(x:68,y:691,width:86,height:86))
            label(meeting ? "말하는 사람 옆에 뜨는 한국어 말풍선" : "YouTube 영상도 한국어 자막으로",171,727,37,.bold,.white)
            label(meeting ? "Google Meet 등 화상회의에서 화자의 목소리와 입 움직임을 따라갑니다." :
                "한 번 켜 두면 브라우저와 동영상 앱에서 들리는 말이 화면 아래에 표시됩니다.",173,694,21,.medium,color(0xd8e5f3))
            label("Relay",1099,731,30,.bold,accent)
            label("사용 예시",1102,702,17,.medium,color(0xd8e5f3))
            let area = CGRect(x:76,y:33,width:1128,height:634.5)
            let clip = NSBezierPath(roundedRect:area,xRadius:24,yRadius:24)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setShadow(offset:CGSize(width:0,height:-10),blur:26,color:color(0x020b1c,0.40).cgColor)
            color(0x151929).setFill()
            clip.fill()
            NSGraphicsContext.restoreGraphicsState()
            clip.addClip()
            scene.draw(in:area)
            let display = meeting ? area : area.offsetBy(dx:0,dy:36)
            overlay.draw(in:display,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:false,hints:nil)
        }
    }
    static func preview(_ ui:NSBitmapImageRep,overlay:NSBitmapImageRep,dark:Bool) throws {
        try canvas(dark ? "speech" : "meet",size:CGSize(width:1280,height:800),dark:dark) {
            NSApp.applicationIconImage.draw(in:NSRect(x:58,y:649,width:76,height:76))
            label("Relay",144,661,38,.bold,.white)
            label(dark ? "말하는 사람 옆에" : "한국어로 말하면",66,530,55,.bold,.white)
            label(dark ? "한국어 말풍선" : "영어·일본어로 통역",66,457,55,.bold,color(dark ? 0xd3baff : 0x84f7dc))
            label(dark ? "화면 속 입 움직임과 음성을 분석해" : "통화 앱에서 마이크를",68,380,26,.medium,color(0xe1eaf7))
            label(dark ? "화자 옆에 번역을 띄웁니다." : "BlackHole 2ch로 선택하세요.",68,341,26,.medium,color(0xe1eaf7))
            label(dark ? "말풍선 예시" : "하단 자막 예시",69,233,17,.semibold,color(0xc5d4e7))
            let overlayArea = dark ? CGRect(x:38,y:60,width:598,height:143) : CGRect(x:15,y:75,width:590,height:147.5)
            overlay.draw(in:overlayArea,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:false,hints:nil)
            let box = CGRect(x:650,y:(800-ui.size.height)/2,width:560,height:ui.size.height)
            let rounded = NSBezierPath(roundedRect:box,xRadius:23,yRadius:23)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setShadow(offset:CGSize(width:0,height:-16),blur:48,color:color(0x020b1c,0.40).cgColor)
            color(0x151929).setFill()
            rounded.fill()
            NSGraphicsContext.restoreGraphicsState()
            rounded.addClip()
            ui.draw(in:box)
        }
    }
}
