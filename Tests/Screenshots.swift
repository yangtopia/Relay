import SwiftUI

// Offscreen screenshots of the actual controls and overlay with sample text.
// No desktop captures, microphone access or saved preferences are needed.
@main struct Screenshots {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        NSApp.applicationIconImage = NSImage(contentsOfFile:"build/Relay.iconset/icon_128x128@2x.png")
        var panels = [NSBitmapImageRep]()
        for dark in [false,true] {
            NSApp.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            UserDefaults.standard.setVolatileDomain([
                "speakerBubbles":dark, "sourceLanguage":"auto", "voiceLanguage":dark ? "ja" : "en",
                "showPreviousSentence":true, "englishVoice":EnglishVoice.fenrir.rawValue,
                "englishRate":1.04, "size":26.0, "bubbleFontSize":24.0, "captionOpacity":60.0
            ],forName:UserDefaults.argumentDomain)
            let receive = Channel(mic:false)
            let send = Channel(mic:true)
            let panel = NSHostingView(rootView:RelayPanel(receive:receive,send:send,tray:Tray())
                .environment(\.controlActiveState,.key)
                .environment(\.colorScheme,dark ? .dark : .light))
            let window = NSWindow(contentRect:NSRect(origin:.zero,size:panel.fittingSize),styleMask:.borderless,backing:.buffered,defer:false)
            window.contentView = panel
            window.appearance = NSApp.appearance
            window.setContentSize(panel.fittingSize)
            try await Task.sleep(for:.milliseconds(350))
            panel.layoutSubtreeIfNeeded()
            let name = dark ? "dark" : "light"
            panels.append(render(panel))
            try save(panels.last!,name)
            window.contentView = nil
        }
        let captions = CaptionView(frame:CGRect(x:0,y:0,width:720,height:180))
        captions.setBubbles(false)
        captions.update("오늘 회의에 참석해 주셔서 감사합니다.",size:24,revision:false)
        captions.update("먼저 이번 주 일정을 살펴보겠습니다.",size:24,revision:false)
        try await Task.sleep(for:.milliseconds(450))
        let subtitle = render(captions)
        try Showcase.preview(panels[0],overlay:subtitle,dark:false)
        let bubbles = CaptionView(frame:CGRect(x:0,y:0,width:920,height:220))
        bubbles.setBubbles(true)
        bubbles.update("네, 화면 잘 보여요.",size:24,revision:false)
        bubbles.follow(CGRect(x:795,y:74,width:90,height:115))
        bubbles.keepSpeaker("제 화면이 보이시나요?",face:CGRect(x:35,y:128,width:85,height:100))
        precondition(bubbles.balloon != nil && bubbles.fadingBalloon != nil)
        let pair = render(bubbles)
        try Showcase.preview(panels[1],overlay:pair,dark:true)
        for meeting in [false,true] {
            let view = CaptionView(frame:CGRect(x:0,y:0,width:1128,height:635))
            view.opacity = 75
            view.setBubbles(meeting)
            if meeting {
                view.update("제 화면이 잘 보이시나요?",size:27,revision:false)
                view.follow(CGRect(x:105,y:258,width:159,height:192))
                precondition(view.balloon != nil)
            } else {
                view.update("오늘은 바닷가 마을에 왔어요.",size:28,revision:false)
                view.update("저 기차를 타고 해안을 따라가 볼게요.",size:28,revision:false)
            }
            try await Task.sleep(for:.milliseconds(430))
            try Showcase.example(render(view),meeting:meeting)
        }
    }

    @MainActor static func render(_ view:NSView) -> NSBitmapImageRep {
        let area = view.bounds
        let bitmap = view.bitmapImageRepForCachingDisplay(in:area)!
        view.cacheDisplay(in:area,to:bitmap)
        return bitmap
    }

    @MainActor static func save(_ bitmap:NSBitmapImageRep,_ name:String) throws {
        print(name,bitmap.pixelsWide,bitmap.pixelsHigh)
        try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"docs/screenshots/\(name).png"))
    }
}
