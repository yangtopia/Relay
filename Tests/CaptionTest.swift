import AppKit
import CoreMedia

final class Probe: NSPanel {
    var fronts = 0, exits = 0
    override func orderFrontRegardless() { fronts += 1; super.orderFrontRegardless() }
    override func orderOut(_ sender: Any?) { exits += 1; super.orderOut(sender) }
}

@main struct SubtitleTest {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let font = NSFont.systemFont(ofSize:26,weight:.semibold)
        let first = "지금 출발합니다."
        let second = "오늘은 날씨가 아주 좋습니다."
        let combined = first + " " + second
        let rows = CaptionLayout.rows(combined,limit:410,font:font)
        print("Sentences:",rows)
        precondition(rows == [first,second])
        precondition(CaptionLayout.rows(combined,limit:900,font:font) == [combined])
        let long = "아침에 비가 내렸지만, 지금은 하늘이 맑습니다."
        let balanced = CaptionLayout.rows(long,limit:355,font:font)
        print("Clause break:", balanced)
        precondition(balanced == ["아침에 비가 내렸지만,", "지금은 하늘이 맑습니다."])
        let changed = CaptionLayout.changes(from:"오늘은 날씨가 좋아요.",to:"오늘은 날씨가\n맑아요.")
        precondition(changed.count == 1)
        precondition(("오늘은 날씨가\n맑아요." as NSString).substring(with:changed[0]) == "맑아요.")
        precondition(CaptionLayout.changes(from:first,to:combined).isEmpty)
        precondition(CaptionLayout.changes(from:combined,to:rows.joined(separator:"\n")).isEmpty)
        var sequence = CaptionSequence()
        func span(_ start:Int64,_ length:Int64) -> CMTimeRange {
            CMTimeRange(start:CMTime(value:start,timescale:10),duration:CMTime(value:length,timescale:10))
        }
        precondition(!sequence.revision(for:span(0,10),final:false))
        precondition(sequence.revision(for:span(0,20),final:false))
        precondition(sequence.revision(for:span(1,22),final:true))
        precondition(!sequence.revision(for:span(24,12),final:false))
        precondition(!sequence.revision(for:span(36,8),final:false))
        var history = CaptionHistory()
        precondition(!history.accept(first,revision:false))
        precondition(history.accept(combined,revision:true))
        precondition(history.previous == first && history.current == second)
        let third = "내일도 맑겠습니다."
        precondition(!history.accept(first + " " + third,revision:true))
        precondition(history.current == third && history.previous == first)
        precondition(history.accept(first + " " + second + " " + third,revision:false))
        precondition(history.previous == second && history.current == third)
        history.accept("오후 세 시입니다.",revision:false)
        history.accept("오후 다섯 시입니다.",revision:true,replacing:1)
        precondition(history.previous == third && history.current == "오후 다섯 시입니다.")
        history.accept("계약서를 가져오세요.",revision:false)
        precondition(history.previous == "오후 다섯 시입니다.")
        history.accept("내일 결정합니다.",revision:true,replacing:2)
        precondition(history.previous == nil && history.current == "내일 결정합니다.")
        let panel = Probe(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let subtitle = Subtitle(panel:panel)
        let view = panel.contentView as! CaptionView
        subtitle.show("자막 테스트")
        let frame = panel.frame, box = view.box
        precondition(panel.isVisible && box.width > 0 && box.height > 28)
        precondition(box.width < frame.width / 2)
        let small = view.bitmapImageRepForCachingDisplay(in:box)!
        view.cacheDisplay(in:box,to:small)
        try small.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/short.png"))
        var text = "자막 테스트"
        for word in Array(repeating:"문장이 길어져도 자막은 같은 자리에 남아 있고", count:max(4,Int(frame.width/330)+1)).joined(separator:" ").split(separator:" ") {
            text += " " + word
            subtitle.show(text,revision:true)
            precondition(panel.contentView === view && panel.isVisible && panel.frame == frame)
            precondition(view.box.maxY == box.maxY && view.box.midX == view.bounds.midX)
            precondition(view.box.width <= frame.width)
            try await Task.sleep(for:.milliseconds(25))
        }
        precondition(view.box.height > box.height)
        print("Width",box.width,"→",view.box.width)
        precondition(view.box.width > box.width && view.box.width <= frame.width)
        print("Height",box.height,"→",view.box.height)
        let area = view.box.intersection(view.bounds)
        let rep = view.bitmapImageRepForCachingDisplay(in:area)!
        view.cacheDisplay(in:area,to:rep)
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/caption.png"))
        for percent in [50.0, 0, 100, 35] {
            subtitle.setOpacity(percent)
            view.displayIfNeeded()
            view.cacheDisplay(in:area,to:rep)
            let alpha = rep.colorAt(x:rep.pixelsWide/2,y:5)!.alphaComponent
            precondition(abs(alpha - percent/100) < 0.01, "Unexpected alpha: \(alpha)")
            precondition(view.box == area && panel.fronts == 1 && panel.exits == 0)
            print("Opacity", percent, alpha)
        }
        subtitle.show("오늘은 날씨가 좋아요.")
        subtitle.correct("오늘은 날씨가 맑아요.",replacing:1)
        precondition(view.highlights.count == 1)
        try await Task.sleep(for:.milliseconds(320))
        let changedBox = view.box
        let highlighted = view.bitmapImageRepForCachingDisplay(in:changedBox)!
        view.cacheDisplay(in:changedBox,to:highlighted)
        try highlighted.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/revision.png"))
        try await Task.sleep(for:.milliseconds(900))
        precondition(view.highlights.isEmpty && view.box == changedBox)
        subtitle.show("완전히 다른 새 문장입니다.")
        precondition(view.history.previous == "오늘은 날씨가 맑아요.")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(view.progress == 0)
            try await Task.sleep(for:.milliseconds(75))
            precondition(view.progress > 0 && view.progress < 1)
        }
        try await Task.sleep(for:.milliseconds(315))
        precondition(view.progress == 1 && view.priorBox.maxY < view.box.minY)
        subtitle.show("이제 산책하러 갈까요?")
        precondition(view.history.previous == "완전히 다른 새 문장입니다.")
        subtitle.show("같이 산책하러 갈까요?",revision:true)
        precondition(view.history.previous == "완전히 다른 새 문장입니다.")
        try await Task.sleep(for:.milliseconds(900))
        let pair = view.box.union(view.priorBox)
        let snapshot = view.bitmapImageRepForCachingDisplay(in:pair)!
        view.cacheDisplay(in:pair,to:snapshot)
        try snapshot.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/pair.png"))
        let top = snapshot.colorAt(x:snapshot.pixelsWide/2,y:6)!.alphaComponent
        let bottom = snapshot.colorAt(x:snapshot.pixelsWide/2,y:snapshot.pixelsHigh-6)!.alphaComponent
        print("Pair opacity",top,bottom)
        precondition(top < bottom && top > 0)
        precondition(panel.frame == frame && panel.fronts == 1 && panel.exits == 0)
        subtitle.setShowPrevious(false)
        precondition(view.priorBox.isEmpty && view.progress == 1 && view.history.current == "같이 산책하러 갈까요?")
        subtitle.show(combined)
        precondition(view.priorBox.isEmpty && view.progress == 1 && view.history.current == second)
        subtitle.show(first + " " + third,revision:true)
        precondition(view.priorBox.isEmpty && !view.highlights.isEmpty && view.history.current == third)
        subtitle.setShowPrevious(true)
        precondition(!view.priorBox.isEmpty && view.history.previous == first && !view.highlights.isEmpty)
        precondition(panel.frame == frame && panel.fronts == 1 && panel.exits == 0)
        print("PASS: previous line toggles live without losing corrections or flashing")
        subtitle.show("위쪽 예시입니다. 아래쪽 예시입니다.",preview:true)
        precondition(view.history.previous == "위쪽 예시입니다.")
        subtitle.show("완전히 다른 새 문장입니다.")
        precondition(view.history.previous == nil)
        precondition(view.highlights.isEmpty)
        subtitle.show("")
        subtitle.show("자막 테스트")
        precondition(view.box == box && panel.fronts == 1 && panel.exits == 0)
        try await Task.sleep(for:.milliseconds(5550))
        precondition(panel.isVisible)
        try await Task.sleep(for:.milliseconds(750))
        precondition(!panel.isVisible && panel.exits == 1)
        subtitle.show("다시 표시")
        precondition(view.history.previous == nil)
        subtitle.hide()
        precondition(panel.fronts == 2 && panel.exits == 2 && !panel.isVisible)
        print("PASS: no intermediate hides, wrapping, timer reset, timeout, stop")
    }
}
