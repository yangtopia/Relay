import AppKit
import CoreVideo

@main struct SpeakerTest {
    // Optional user-supplied two-person still. Nothing is written to disk.
    static func checkProfileFrame(_ path:String) {
        let url = URL(fileURLWithPath:path) as CFURL
        let original = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url,nil)!,0,nil)!
        let width = 1280
        let height = Int(Double(original.height)*Double(width)/Double(original.width)/2)*2
        var buffer: CVPixelBuffer?
        let flags = [kCVPixelBufferCGImageCompatibilityKey:true,kCVPixelBufferCGBitmapContextCompatibilityKey:true]
        CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,flags as CFDictionary,&buffer)
        let pixel = buffer!
        CVPixelBufferLockBaseAddress(pixel,[])
        let bitmap = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = CGContext(data:CVPixelBufferGetBaseAddress(pixel),width:width,height:height,bitsPerComponent:8,
                            bytesPerRow:CVPixelBufferGetBytesPerRow(pixel),space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:bitmap)!
        ctx.interpolationQuality = .high
        ctx.draw(original,in:CGRect(x:0,y:0,width:width,height:height))
        CVPixelBufferUnlockBaseAddress(pixel,[])
        let faces = FaceFeed.detect(pixel).sorted { $0.rect.midX < $1.rect.midX }
        print("Detected faces",faces.map { String(format:"x=%.3f gap=%.3f",$0.rect.midX,$0.gap) })
        guard let left = faces.first, left.rect.midX < 0.5, let right = faces.last, right.rect.midX > 0.5 else {
            fatalError("Missing the profile or the frontal face")
        }
        var tracker = SpeakerTracker()
        for i in 0...8 { tracker.observe(faces,at:Double(i)/15,audible:true) }
        precondition(tracker.speaker(ending:0.54,at:0.54) == nil)
        // A single frame has no timing. Simulate motion on either side in
        // turn, using the actual locations and gaps from the still.
        for side in 0...1 {
            let moving = side == 0 ? left : right
            let other = side == 0 ? right : left
            for i in 0...14 {
                let opening = i.isMultiple(of:2) ? moving.gap : (moving.gap > 0.10 ? 0.01 : 0.18)
                let time = Double(side+1)+Double(i)/15
                tracker.observe([Mouth(rect:moving.rect,gap:opening),other],at:time,audible:true)
            }
            let end = Double(side+1)+0.94
            precondition((tracker.speaker(ending:end,at:end)!.rect.midX < 0.5) == (side == 0))
        }
        print("PASS: two faces at capture resolution, no static speaker, simulated turns on both sides")
    }

    @MainActor static func main() async throws {
        _ = NSApplication.shared
        if CommandLine.arguments.count == 2 { checkProfileFrame(CommandLine.arguments[1]) }
        let left = CGRect(x:0.15,y:0.4,width:0.18,height:0.28)
        let right = CGRect(x:0.67,y:0.4,width:0.18,height:0.28)
        var anchor = BalloonAnchor()
        let start = CGRect(x:300,y:300,width:240,height:300)
        precondition(anchor.update(start,at:0) == start)
        for frame in 1...90 {
            let delta: CGFloat = frame.isMultiple(of:2) ? 48 : -48
            let jitter = start.offsetBy(dx:delta,dy:-delta).insetBy(dx:delta/3,dy:delta/3)
            precondition(anchor.update(jitter,at:Double(frame)/15) == start)
        }
        let shifted = start.offsetBy(dx:100,dy:0)
        for frame in 1...5 {
            precondition(anchor.update(shifted,at:6+Double(frame)/15) == start)
        }
        precondition(anchor.update(start,at:6.4) == start)
        var settled = start
        var intermediate = false
        for frame in 1...15 {
            let wobble: CGFloat = frame > 6 ? 25 : 0
            let next = anchor.update(shifted.offsetBy(dx:wobble,dy:0),at:6.4+Double(frame)/15)
            if frame <= 5 { precondition(next == start) }
            if next.midX > start.midX && next.midX < shifted.midX { intermediate = true }
            precondition(next.midX >= settled.midX && next.midX <= shifted.midX)
            settled = next
        }
        precondition(intermediate && settled == shifted)
        precondition(anchor.update(shifted.offsetBy(dx:40,dy:0),at:7.5) == settled)
        let cut = start.offsetBy(dx:600,dy:0)
        precondition(anchor.update(cut,at:7.6) == cut)
        print("PASS: 48pt jitter and brief 100pt moves ignored, sustained 100pt move eased once, scene cut snapped")
        var tracker = SpeakerTracker()
        func step(_ start: Double, _ a: Bool, _ b: Bool, audible: Bool = true) {
            for i in 0...9 {
                let gap: CGFloat = i % 2 == 0 ? 0.02 : 0.17
                let pair = [Mouth(rect:left,gap:a ? gap:0.02), Mouth(rect:right,gap:b ? gap:0.02)]
                tracker.observe(i % 2 == 0 ? pair : Array(pair.reversed()),at:start+Double(i)*0.1,audible:audible)
            }
        }
        let panel = NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let overlay = Subtitle(panel:panel)
        let live = panel.contentView as! CaptionView
        overlay.setBubbles(true)
        let session = SpeakerSession(overlay:overlay)
        session.displayID = NSScreen.main!.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
        session.show("화자 감지 테스트",revision:false,end:0)
        precondition(overlay.showingBalloon && live.balloon?.tail == nil)
        func checkCenter() {
            let rect = panel.convertToScreen(live.convert(live.balloon!.body,to:nil))
            let screen = panel.screen!.frame
            precondition(abs(rect.midX-screen.midX) <= 0.5 && abs(rect.midY-screen.midY) <= 0.5)
            precondition(live.balloon?.tail == nil)
        }
        checkCenter()
        for i in 0..<3 {
            session.observe([Mouth(rect:left,gap:i == 1 ? 0.2 : 0.02)],at:Double(i)/15,audible:true)
        }
        session.correct("화자 정정 테스트",replacing:1)
        precondition(live.history.current == "화자 정정 테스트" && live.history.previous == nil)
        let attached = live.balloon!.body
        precondition(live.balloon?.tail != nil && attached.midX < live.bounds.midX)
        precondition(live.balloon?.tail?.side == .right)
        let jitter = left.offsetBy(dx:10/NSScreen.main!.frame.width,dy:8/NSScreen.main!.frame.height)
        session.observe([Mouth(rect:jitter,gap:0.2)],at:0.2,audible:true)
        session.show("화자 감지 테스트",revision:true,end:0.2)
        precondition(live.balloon?.body == attached && live.balloon?.tail != nil)
        session.observe([],at:0.39,audible:true)
        precondition(live.balloon?.tail == nil && live.balloon?.body == attached)
        for i in 4...26 { session.observe([],at:Double(i)/10,audible:true) }
        session.show("계속 말해요",revision:true,end:2.6)
        precondition(overlay.showingBalloon && live.balloon!.body.midX == attached.midX)
        precondition(live.balloon!.body.midY == attached.midY)
        session.show("잘 들리나요?",revision:false,end:2.7)
        precondition(live.balloon!.body.midX == attached.midX && live.balloon?.tail == nil)
        session.observe([Mouth(rect:right,gap:0.02)],at:2.8,audible:true)
        session.observe([Mouth(rect:right,gap:0.02)],at:3.0,audible:true)
        precondition(live.balloon?.tail == nil && live.balloon!.body.midX == attached.midX)
        // Reacquire without a new translation or a new sentence.
        session.observe([Mouth(rect:right,gap:0.2)],at:3.1,audible:true)
        session.observe([Mouth(rect:right,gap:0.02)],at:3.2,audible:true)
        precondition(live.history.current == "잘 들리나요?" && live.history.previous == nil && live.priorBox.isEmpty)
        let moved = live.balloon!.body
        precondition(live.balloon?.tail != nil && moved.midX > live.bounds.midX)
        precondition(live.balloon?.tail?.side == .left)
        try await Task.sleep(for:.milliseconds(350))
        precondition(live.balloon?.tail == nil && live.balloon?.body == moved)
        session.observe([],at:4.3,audible:false)
        for i in 0..<3 {
            session.observe([Mouth(rect:left,gap:i == 1 ? 0.2 : 0.02)],at:4.4+Double(i)/15,audible:true)
        }
        precondition(live.balloon?.body == moved && live.balloon?.tail == nil)
        session.show("다시 시작합니다.",revision:false,end:4.54)
        precondition(live.balloon?.tail != nil && live.balloon!.body.midX < live.bounds.midX)
        let beforePause = live.balloon!.body
        precondition(live.history.previous == nil && live.priorBox.isEmpty)
        overlay.hide(keepPosition:true)
        overlay.show("다시 시작합니다.")
        precondition(live.balloon?.body.midX == beforePause.midX && live.balloon?.body.midY == beforePause.midY)
        precondition(live.balloon?.tail == nil && live.priorBox.isEmpty)
        overlay.setBubbles(false)
        session.observe([Mouth(rect:left,gap:0.2)],at:4.6,audible:true)
        precondition(live.balloon == nil && panel.isVisible && !live.box.isEmpty)
        overlay.setBubbles(true)
        checkCenter()
        overlay.show("직전 문장입니다. 말풍선 미리보기",preview:true)
        precondition(overlay.showingBalloon && live.balloon?.tail == nil && !live.priorBox.isEmpty)
        overlay.setFontSize(18)
        checkCenter()
        let small = live.balloon!.body
        overlay.setFontSize(42)
        checkCenter()
        print("PASS: centered on the display before tracking, including two lines at 18 and 42 pt")
        precondition(live.balloon!.body.height > small.height && live.balloon!.body.width > small.width)
        precondition(live.history.previous == "직전 문장입니다." && live.history.current == "말풍선 미리보기")
        overlay.hide()
        precondition(!overlay.showingBalloon)
        // Two persistent faces taking turns. Lip motion may precede the
        // translation and a single cumulative result can cross the handoff.
        let turns = SpeakerSession(overlay:overlay)
        turns.displayID = session.displayID
        func speaking(leftActive:Bool, from:Double) {
            for i in 0...9 {
                let gap: CGFloat = i.isMultiple(of:2) ? 0.02 : 0.17
                turns.observe([Mouth(rect:left,gap:leftActive ? gap : 0.02),
                               Mouth(rect:right,gap:leftActive ? 0.02 : gap)],
                              at:from+Double(i)/10,audible:true)
            }
        }
        speaking(leftActive:true,from:0)
        turns.show("왼쪽 첫 문장입니다.",revision:false,end:0.90,voice:1)
        turns.show("이제 질문할게요.",revision:false,end:0.92,voice:1)
        precondition(live.history.previous == "왼쪽 첫 문장입니다." && !live.priorBox.isEmpty)
        let firstSide = live.balloon!.body.midX
        overlay.setShowPrevious(false)
        precondition(live.priorBox.isEmpty && live.progress == 1 && live.balloon?.tail != nil)
        overlay.setShowPrevious(true)
        precondition(!live.priorBox.isEmpty && live.balloon!.body.midX == firstSide)
        speaking(leftActive:false,from:1)
        precondition(live.balloon!.body.midX == firstSide && live.balloon?.tail == nil)
        turns.show("이제 질문할게요. 오른쪽입니다.",revision:true,end:1.90,voice:2)
        precondition(live.history.previous == nil && live.priorBox.isEmpty)
        precondition(live.fadingBalloon != nil && !live.fadingBalloon!.dirty.intersects(live.balloon!.dirty))
        precondition(live.fadingBalloon!.body.midX < live.bounds.midX)
        let both = live.fadingBalloon!.dirty.union(live.balloon!.dirty)
        let pair = live.bitmapImageRepForCachingDisplay(in:both)!
        live.cacheDisplay(in:both,to:pair)
        try pair.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/two-speakers.png"))
        precondition(live.history.current == "오른쪽입니다." && live.highlights.isEmpty && live.progress == 1)
        precondition(live.balloon!.body.midX > live.bounds.midX && live.balloon?.tail != nil)
        turns.show("이제 질문할게요. 오른쪽 답변입니다.",revision:true,end:1.91,voice:2)
        precondition(live.history.previous == nil && !live.highlights.isEmpty)
        turns.show("이제 질문할게요. 오른쪽 답변입니다. 계속 말합니다.",revision:true,end:1.92,voice:2)
        precondition(live.history.previous == "오른쪽 답변입니다." && !live.priorBox.isEmpty)
        try await Task.sleep(for:.milliseconds(1650))
        precondition(live.fadingBalloon == nil && live.history.current == "계속 말합니다.")
        turns.observe([],at:2.32,audible:true)
        precondition(live.balloon?.tail == nil)
        speaking(leftActive:false,from:2.4)
        turns.show("이어서 답할게요.",revision:false,end:3.30,voice:2)
        precondition(live.history.previous == "계속 말합니다." && live.balloon?.tail != nil)
        overlay.setShowPrevious(false)
        speaking(leftActive:true,from:3.4)
        turns.show("왼쪽으로 돌아왔습니다.",revision:false,end:4.30,voice:1)
        precondition(live.fadingBalloon == nil)
        overlay.setShowPrevious(true)
        precondition(live.history.previous == nil && live.priorBox.isEmpty && live.progress == 1)
        precondition(live.balloon!.body.midX < live.bounds.midX && live.highlights.isEmpty)
        turns.show("두 번째 질문입니다.",revision:false,end:4.32,voice:1)
        precondition(live.history.previous == "왼쪽으로 돌아왔습니다." && !live.priorBox.isEmpty)
        overlay.hide()
        let unseen = SpeakerSession(overlay:overlay)
        unseen.displayID = session.displayID
        unseen.show("첫 번째 화자입니다.",revision:false,end:1,voice:1)
        unseen.show("같은 사람입니다.",revision:false,end:2,voice:1)
        precondition(live.history.previous != nil)
        unseen.show("다음 화자입니다.",revision:false,end:3,voice:2)
        precondition(live.history.previous == nil && live.priorBox.isEmpty)
        unseen.show("세 번째 화자입니다.",revision:true,end:4,voice:3)
        precondition(live.history.previous == nil && live.highlights.isEmpty)
        overlay.hide()
        print("PASS: distinct fading bubble, expiry, disabled history, and voice-only handoffs")
        print("PASS: A → B → A, no cross-speaker history, cumulative revisions, reattachment and live toggle")
        step(0,true,false,audible:false)
        precondition(tracker.speaker(ending:0.9,at:0.9) == nil)
        step(1,true,false)
        precondition(tracker.speaker(ending:1.9,at:2)?.rect.midX ?? 1 < 0.5)
        step(2,false,true)
        precondition(tracker.speaker(ending:2.9,at:3)?.rect.midX ?? 0 > 0.5)
        step(3,true,true)
        precondition(tracker.speaker(ending:3.9,at:4) == nil)
        step(4,false,false)
        precondition(tracker.speaker(ending:4.9,at:5) == nil)
        tracker.observe([],at:5.6,audible:true)
        precondition(tracker.visible(at:5.6).isEmpty)
        // Both people move. The listener has the larger motion while the
        // smaller one is synchronized with speech, one video sample ahead.
        var sync = SpeakerTracker()
        let levels = [0.15,0.96,0.21,0.56,0.81,0.32,0.08,0.87,0.98,0.02,0.78,0.25,0.65,0.99]
        for (i,v) in levels.enumerated() {
            let a = Mouth(rect:left,gap:0.02+v*0.14)
            let b = Mouth(rect:right,gap:i.isMultiple(of:2) ? 0.01 : 0.33)
            sync.observe([a,b],at:Double(i)/15,audible:true,level:levels[max(0,i-1)]*0.2)
        }
        precondition(sync.speaker(ending:13/15.0,at:13/15.0)?.rect == sync.visible(at:13/15.0)[0].rect)
        var tie = SpeakerTracker()
        for (i,v) in levels.enumerated() {
            tie.observe([Mouth(rect:left,gap:v*0.2),Mouth(rect:right,gap:v*0.2)],
                        at:Double(i)/15,audible:true,level:v*0.2)
        }
        precondition(tie.speaker(ending:13/15.0,at:13/15.0) == nil)
        print("PASS: sound envelope beats a larger unrelated mouth, synchronized tie unassigned")

        let group = CaptionView(frame:CGRect(x:0,y:0,width:1500,height:800))
        group.setBubbles(true)
        let groupFaces = [CGRect(x:260,y:240,width:90,height:110),
                          CGRect(x:740,y:240,width:90,height:110),
                          CGRect(x:1130,y:240,width:90,height:110)]
        for i in 0...2 {
            group.update("발표자 \(i+1)",size:22,revision:false,newSpeaker:i>0)
            group.follow(groupFaces[i])
            if i>0 { group.keepSpeaker("발표자 \(i)",face:groupFaces[i-1],id:i) }
        }
        precondition(group.recentBalloons.count==2 && group.history.previous==nil)
        precondition(!group.recentBalloons[0].dirty.intersects(group.recentBalloons[1].dirty))
        precondition(!group.recentBalloons.contains(where: { $0.dirty.intersects(group.balloon!.dirty) }))
        group.retainSpeakers([1,3])
        precondition(group.recentBalloons.count==1)
        group.selectSpeaker(1)
        precondition(group.recentBalloons.isEmpty)
        group.reset()
        print("PASS: three independent balloons, no collisions, per-face removal and return")
        let gap = Mouth.opening([.init(x:0,y:0),.init(x:20,y:0),.init(x:10,y:2),.init(x:10,y:-2)])
        precondition(gap == 0.2)
        let view = CaptionView(frame:CGRect(x:0,y:0,width:1000,height:600))
        view.setBubbles(true)
        let face = CGRect(x:390,y:240,width:150,height:170)
        for size in [CGSize(width:80,height:54), CGSize(width:340,height:192), CGSize(width:680,height:150)] {
            for x in [100,390,750] {
                let rect = CGRect(x:x,y:230,width:150,height:185)
                let testBubble = Balloon.place(size:size,face:rect,bounds:view.bounds)!
                let tail = testBubble.tail!
                precondition(hypot(tail.tip.x-tail.base.x,tail.tip.y-tail.base.y) <= 20)
                precondition(!rect.contains(tail.tip))
            }
        }
        view.update("네.",size:22,revision:false)
        view.follow(face)
        let sample = view.balloon!.dirty
        let short = view.bitmapImageRepForCachingDisplay(in:sample)!
        view.cacheDisplay(in:sample,to:short)
        try short.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/bubble-short.png"))
        view.reset()
        view.update("오늘은 날씨가 정말 좋네요.",size:26,revision:false)
        view.follow(face)
        let singleHeight = view.balloon!.body.height
        let current = "같이 산책하러 갈까요?"
        view.update(current,size:26,revision:false)
        view.follow(face)
        precondition(!view.priorBox.isEmpty && view.balloon!.body.height > singleHeight)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(view.progress == 0)
            try await Task.sleep(for:.milliseconds(65))
            precondition(view.progress > 0 && view.progress < 1)
        }
        try await Task.sleep(for:.milliseconds(350))
        precondition(view.progress == 1 && view.history.previous == "오늘은 날씨가 정말 좋네요.")
        guard let balloon = view.balloon else { fatalError("missing bubble") }
        precondition(balloon.body.minX > face.maxX && balloon.tail!.tip.x > face.maxX)
        let area = balloon.dirty
        let image = view.bitmapImageRepForCachingDisplay(in:area)!
        view.cacheDisplay(in:area,to:image)
        try image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/balloon.png"))
        view.opacity = 0
        view.cacheDisplay(in:area,to:image)
        func brightest(_ start: Int, _ end: Int) -> CGFloat {
            var result: CGFloat = 0
            for y in stride(from:start,to:end,by:3) {
                for x in stride(from:0,to:image.pixelsWide,by:3) {
                    result = max(result,image.colorAt(x:x,y:y)!.alphaComponent)
                }
            }
            return result
        }
        let middle = Int((balloon.body.midY - area.minY) * CGFloat(image.pixelsHigh)/area.height)
        let previousAlpha = brightest(0,middle), currentAlpha = brightest(middle,image.pixelsHigh)
        print("Bubble pair opacity", previousAlpha,currentAlpha)
        precondition(abs(previousAlpha-0.62) < 0.02 && currentAlpha > 0.95)
        view.setFontSize(42)
        precondition(view.balloon!.body.height > balloon.body.height && view.balloon!.tail != nil)
        precondition(view.history.current == current && view.history.previous == "오늘은 날씨가 정말 좋네요.")
        view.setFontSize(26)
        precondition(view.balloon!.body.size == balloon.body.size)
        for percent in [0.0,50.0,100.0] {
            view.opacity = percent
            view.cacheDisplay(in:area,to:image)
            let alpha = image.colorAt(x:image.pixelsWide/2,y:32)!.alphaComponent
            precondition(abs(alpha-percent/100)<0.01)
        }
        for x in [40,420,800] {
            for y in [10,250,450] {
                let rect = CGRect(x:x,y:y,width:140,height:130)
                view.follow(rect)
                guard let b = view.balloon else { fatalError("edge placement") }
                precondition(view.bounds.contains(b.body) && !b.body.intersects(rect))
                precondition(b.body.minX > rect.maxX || b.body.maxX < rect.minX)
            }
        }
        view.follow(nil)
        precondition(view.balloon != nil && view.balloon?.tail == nil && view.history.current == current)
        let pinned = view.balloon!.body
        view.follow(view.bounds)
        precondition(view.balloon?.body == pinned && view.balloon?.tail == nil)
        view.setBubbles(false)
        view.follow(face)
        precondition(view.balloon == nil && view.history.previous != nil)
        view.setBubbles(true)
        view.follow(face)
        let initial = "지금부터 다음 회의에서 이야기할 주제를 먼저 확인할게요."
        let revised = "지금부터 다음 회의에서 이야기할 주제를 함께 확인할게요."
        view.update(initial,size:26,revision:false)
        view.follow(face)
        precondition(view.highlights.isEmpty && view.history.previous == current)
        try await Task.sleep(for:.milliseconds(320))
        view.update(revised,size:26,revision:true)
        view.follow(face)
        precondition(view.history.previous == current && view.progress == 1)
        precondition(view.highlights.count == 1 && view.balloon!.body.height > 70)
        precondition(view.balloon!.body.minX > face.maxX)
        let longFace = CGRect(x:325,y:185,width:350,height:245)
        view.follow(longFace)
        precondition(view.balloon!.body.minX > longFace.maxX && view.highlights.count == 1)
        precondition(view.bounds.contains(view.balloon!.body))
        print("PASS: left and right placement, tighter wrapping beside a large face")
        func hasMint(_ name: String) throws -> Bool {
            let region = view.balloon!.dirty
            let rep = view.bitmapImageRepForCachingDisplay(in:region)!
            view.cacheDisplay(in:region,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/\(name).png"))
            for y in stride(from:0,to:rep.pixelsHigh,by:3) {
                for x in stride(from:0,to:rep.pixelsWide,by:3) {
                    let pixel = rep.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!
                    if pixel.greenComponent - pixel.redComponent > 0.3 { return true }
                }
            }
            return false
        }
        let tinted = try hasMint("bubble-revision")
        precondition(tinted)
        view.follow(nil)
        let stillTinted = try hasMint("bubble-pinned")
        precondition(stillTinted)
        view.follow(face.offsetBy(dx:40,dy:0))
        try await Task.sleep(for:.milliseconds(900))
        let faded = try hasMint("bubble-faded")
        precondition(!faded && view.highlights.isEmpty)
        view.update(revised,size:26,revision:true)
        view.follow(face)
        precondition(view.highlights.isEmpty)
        view.update("지금부터 다음 회의에서 이야기할 주제를 함께 다시 확인할게요.",size:26,revision:true)
        precondition(view.highlights.count == 1)
        view.update("새 문장을 시작합니다.",size:26,revision:false)
        precondition(view.highlights.isEmpty)
        print("PASS: changed words highlighted across wrapping, loss and movement, then faded")
        view.reset()
        precondition(view.balloon == nil && view.history.current.isEmpty)
        let compact = CaptionView(frame:CGRect(x:0,y:0,width:960,height:218))
        compact.setBubbles(true)
        compact.update("이 문장은 말풍선 위에 흐리게 남아요. 새 문장은 아래에서 선명하게 보여요.",size:42,revision:false)
        compact.follow(nil)
        let expanded = compact.balloon!.body
        precondition(expanded.width > 520 && compact.bounds.contains(expanded))
        precondition(expanded.height >= compact.priorBox.height + compact.box.height - 26)
        print("PASS: two-sentence layout at 42pt on a short display")
        print("PASS: exclusive display modes, pinned captions, reacquisition, silence, visibility and placement")
    }
}
