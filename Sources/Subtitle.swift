import AppKit

struct Balloon: Equatable {
    enum Side { case above, right, left, below }
    struct Tail: Equatable {
        let tip: CGPoint
        let base: CGPoint
        let side: Side
    }
    let body: CGRect
    let tail: Tail?
    private static let gap: CGFloat = 34
    // The tail indicates direction. Its length is independent of face size.
    private static let tailDepth: CGFloat = 17
    private static let tailLean: CGFloat = 10
    static func sideRoom(face: CGRect, bounds: CGRect) -> (left: CGFloat, right: CGFloat) {
        (face.minX - bounds.minX - 10 - gap, bounds.maxX - 10 - face.maxX - gap)
    }

    // Flipped panel coordinates. Pin the body, not the former face or tail.
    static func pinned(size: CGSize, center: CGPoint?, bounds: CGRect) -> Balloon {
        let area = bounds.insetBy(dx:10,dy:10)
        let width = min(size.width,area.width), height = min(size.height,area.height)
        let point = center ?? CGPoint(x:area.midX,y:area.midY)
        let x = max(area.minX,min(point.x - width/2,area.maxX - width))
        let y = max(area.minY,min(point.y - height/2,area.maxY - height))
        return Balloon(body:CGRect(x:x,y:y,width:width,height:height),tail:nil)
    }
    static func place(size: CGSize, face: CGRect, bounds: CGRect, preferred: Side? = nil) -> Balloon? {
        let area = bounds.insetBy(dx:10,dy:10)
        guard area.contains(CGPoint(x:face.midX,y:face.midY)),
              size.width <= area.width, size.height <= area.height else { return nil }
        func clamp(_ v: CGFloat,_ lo: CGFloat,_ hi: CGFloat) -> CGFloat { min(hi,max(lo,v)) }
        let room = sideRoom(face:face,bounds:bounds)
        let rightFirst = preferred == .right ? room.right >= size.width :
            (preferred == .left ? room.left < size.width : room.right >= room.left)
        let sides: [Side] = rightFirst ? [.right,.left,.above,.below] : [.left,.right,.above,.below]
        let y = clamp(face.midY-min(42,face.height*0.18)-size.height/2,area.minY,area.maxY-size.height)
        // Only use a diagonal placement if neither side can hold the text.
        let diagonalRight = room.right >= room.left
        let x = clamp(diagonalRight ? face.maxX : face.minX-size.width,area.minX,area.maxX-size.width)
        for side in sides {
            let origin: CGPoint
            switch side {
            case .above: origin = CGPoint(x:x,y:face.minY-gap-size.height)
            case .right: origin = CGPoint(x:face.maxX+gap,y:y)
            case .left: origin = CGPoint(x:face.minX-gap-size.width,y:y)
            case .below: origin = CGPoint(x:x,y:face.maxY+gap)
            }
            let body = CGRect(origin:origin,size:size)
            guard area.contains(body) else { continue }
            let tip: CGPoint, base: CGPoint
            if side == .above || side == .below {
                let above = side == .above
                let edge = diagonalRight ? face.maxX : face.minX
                base = CGPoint(x:clamp(edge+(diagonalRight ? tailLean : -tailLean),body.minX+30,body.maxX-30),y:above ? body.maxY : body.minY)
                tip = CGPoint(x:clamp(edge,base.x-tailLean,base.x+tailLean),y:base.y+(above ? tailDepth : -tailDepth))
            } else {
                let right = side == .right
                let cheek = face.midY + min(35,face.height*0.14)
                let inset = min(30,body.height/2)
                base = CGPoint(x:right ? body.minX : body.maxX,y:clamp(cheek-tailLean,body.minY+inset,body.maxY-inset))
                tip = CGPoint(x:base.x+(right ? -tailDepth : tailDepth),y:clamp(cheek,base.y-tailLean,base.y+tailLean))
            }
            return Balloon(body:body,tail:Tail(tip:tip,base:base,side:side))
        }
        return nil
    }
    var dirty: CGRect {
        let area = tail.map { body.union(CGRect(origin:$0.tip,size:CGSize(width:1,height:1))) } ?? body
        return area.insetBy(dx:-12,dy:-12)
    }
    func drawBackground(opacity: CGFloat) {
        NSColor.black.withAlphaComponent(opacity / 100).setFill()
        NSBezierPath(roundedRect:body,xRadius:20,yRadius:20).fill()
        if let tail {
            let base = tail.base
            let side = base.x == body.minX || base.x == body.maxX
            let dx: CGFloat = side ? 0 : 11, dy: CGFloat = side ? 9 : 0
            let path = NSBezierPath()
            path.move(to:CGPoint(x:base.x-dx,y:base.y-dy))
            path.line(to:tail.tip)
            path.line(to:CGPoint(x:base.x+dx,y:base.y+dy))
            path.close()
            path.fill()
        }
    }
}

// Keep one backing surface. A partial transcript never orders the panel out
// or resizes the window, even when a new line wraps.
@MainActor final class CaptionView: NSView {
    private(set) var balloon: Balloon?
    var screenCenter: CGPoint?
    private(set) var bubbles = false
    private var showPrevious = true
    // The current speaker owns the live text. Two other visible tracks can
    // finish fading independently without inheriting another track’s words.
    private struct Retired {
        let id:Int
        let balloon:Balloon
        let line:NSAttributedString
        var alpha:CGFloat = 0.62
        var timer:Task<Void,Never>?
    }
    private var retired: [Retired] = []
    var fadingBalloon: Balloon? { retired.last?.balloon }
    var recentBalloons:[Balloon] { retired.map(\.balloon) }

    private func removeSpeaker(_ id:Int) {
        guard let i = retired.firstIndex(where: { $0.id == id }) else { return }
        let old = retired.remove(at:i)
        old.timer?.cancel()
        setNeedsDisplay(old.balloon.dirty)
    }
    func clearFadingSpeaker() {
        for item in retired { removeSpeaker(item.id) }
    }
    func retainSpeakers(_ visible:Set<Int>) {
        for item in retired where !visible.contains(item.id) { removeSpeaker(item.id) }
    }
    func selectSpeaker(_ id:Int?) {
        if let id { removeSpeaker(id) }
    }
    func keepSpeaker(_ text:String, face:CGRect, id:Int = 0) {
        guard bubbles, showPrevious, !text.isEmpty, let balloon, let lastFace else { return }
        removeSpeaker(id)
        let (previous,rect) = layout(text,available:min(340,bounds.width*0.42),bottom:bounds.height)
        let options: [Balloon.Side] = face.midX < lastFace.midX ? [.left,.right] : [.right,.left]
        for side in options {
            guard let old = Balloon.place(size:rect.size,face:face,bounds:bounds,preferred:side),
                  !old.dirty.intersects(balloon.dirty), !old.dirty.intersects(lastFace),
                  !retired.contains(where:{ $0.balloon.dirty.intersects(old.dirty) }) else { continue }
            if retired.count >= 2 { removeSpeaker(retired[0].id) }
            var item = Retired(id:id,balloon:old,line:previous)
            setNeedsDisplay(old.dirty)
            item.timer = Task { [weak self] in
                do {
                    try await Task.sleep(for:.milliseconds(1200))
                    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        for i in 1...10 {
                            try await Task.sleep(for:.milliseconds(30))
                            guard let self, let index = self.retired.firstIndex(where:{ $0.id == id }) else { return }
                            self.retired[index].alpha = 0.62*(1-CGFloat(i)/10)
                            self.setNeedsDisplay(old.dirty)
                        }
                    }
                    self?.removeSpeaker(id)
                } catch { return }
            }
            retired.append(item)
            break
        }
    }
    private var lastCenter: CGPoint?
    private var lastSide: Balloon.Side?
    private var lastFace: CGRect?
    private var sideLimit: CGFloat?
    private let sentenceGap: CGFloat = 8
    private var balloonSize: CGSize {
        guard !priorBox.isEmpty else { return box.size }
        // Both sentences share the same outer padding and a single tail.
        return CGSize(width:max(box.width,priorBox.width),
                      height:box.height + priorBox.height - 26 + sentenceGap)
    }
    func setFontSize(_ size: CGFloat) {
        guard size != fontSize else { return }
        fontSize = size
        clearFadingSpeaker()
        guard !history.current.isEmpty else { return }
        let oldArea = dirtyArea
        clearEffect()
        layoutLines()
        follow(lastFace)
        setNeedsDisplay(oldArea)
        setNeedsDisplay(dirtyArea)
    }
    func setShowPrevious(_ enabled: Bool) {
        guard enabled != showPrevious else { return }
        showPrevious = enabled
        clearFadingSpeaker()
        guard !history.current.isEmpty else { return }
        let oldArea = dirtyArea
        slide?.cancel()
        progress = 1
        layoutLines()
        follow(lastFace)
        if let comparison {
            highlights = CaptionLayout.changes(from:comparison,to:line.string)
            tint(tintStrength)
        }
        setNeedsDisplay(oldArea)
        setNeedsDisplay(dirtyArea)
    }
    func setBubbles(_ enabled: Bool) {
        guard enabled != bubbles else { return }
        let oldArea = dirtyArea
        bubbles = enabled
        clearFadingSpeaker()
        lastCenter = nil
        lastSide = nil
        sideLimit = nil
        slide?.cancel()
        progress = 1
        clearEffect()
        if !history.current.isEmpty { layoutLines() }
        follow(nil)
        setNeedsDisplay(oldArea)
        setNeedsDisplay(dirtyArea)
    }
    func follow(_ face: CGRect?) {
        lastFace = bubbles && !previewing ? face : nil
        let before = balloon
        if bubbles, !history.current.isEmpty {
            if let lastFace { fitBeside(lastFace) }
            if let lastFace, let placed = Balloon.place(size:balloonSize,face:lastFace,bounds:bounds,preferred:lastSide) {
                balloon = placed
                lastCenter = CGPoint(x:placed.body.midX,y:placed.body.midY)
                lastSide = placed.tail?.side
            } else {
                balloon = Balloon.pinned(size:balloonSize,center:lastCenter ?? screenCenter,bounds:bounds)
            }
        } else { balloon = nil }
        if let balloon {
            for item in retired where item.balloon.dirty.intersects(balloon.dirty) ||
                lastFace.map({ item.balloon.dirty.intersects($0) }) == true {
                removeSpeaker(item.id)
            }
        }
        if before == balloon { return }
        if let before { setNeedsDisplay(before.dirty) }
        if let balloon { setNeedsDisplay(balloon.dirty) }
    }
    private func fitBeside(_ face: CGRect) {
        let room = Balloon.sideRoom(face:face,bounds:bounds)
        let preferred = lastSide == .left ? room.left : (lastSide == .right ? room.right : 0)
        let minimum = max(180,fontSize * 6) + 40
        let available = preferred >= minimum ? preferred : max(room.left,room.right)
        guard available >= minimum else { return }
        // Leave some slack, so a small move doesn't rewrap every word.
        let width = floor((available - 40)/20)*20
        guard balloonSize.width > available || (sideLimit.map { width > $0+100 } ?? false) else { return }
        guard sideLimit != width else { return }
        sideLimit = width
        layoutLines()
        if let comparison {
            highlights = CaptionLayout.changes(from:comparison,to:line.string)
            tint(tintStrength)
        }
        setNeedsDisplay(dirtyArea)
    }

    private var line = NSMutableAttributedString()
    private(set) var history = CaptionHistory()
    private var priorLine = NSMutableAttributedString()
    private(set) var priorBox = NSRect.zero
    private var slide: Task<Void,Never>?
    private(set) var progress: CGFloat = 1
    private var dirtyArea: NSRect {
        if let balloon { return balloon.dirty }
        return priorBox.isEmpty ? box : priorBox.union(box)
    }
    private var previewing = false
    private var lastWidth: CGFloat = 0
    private var fade: Task<Void,Never>?
    private var comparison: String?
    private var tintStrength: CGFloat = 0
    private(set) var highlights: [NSRange] = []
    static let defaultOpacity = 50.0
    var opacity = CaptionView.defaultOpacity {
        didSet { if opacity != oldValue { setNeedsDisplay(balloon?.dirty ?? dirtyArea) } }
    }
    private var fontSize: CGFloat = 0
    private(set) var box = NSRect.zero
    override var isOpaque: Bool { false }
    override var isFlipped: Bool { true }

    func clearEffect() {
        fade?.cancel()
        fade = nil
        comparison = nil
        guard !highlights.isEmpty else { return }
        line.addAttribute(.foregroundColor,value:NSColor.white,range:NSRange(location:0,length:line.length))
        highlights = []
        setNeedsDisplay(balloon?.dirty ?? box)
    }

    private func tint(_ strength: CGFloat) {
        tintStrength = strength
        let color = NSColor(srgbRed:1 - 0.60*strength,green:1,blue:1 - 0.09*strength,alpha:1)
        for range in highlights { line.addAttribute(.foregroundColor,value:color,range:range) }
        setNeedsDisplay(balloon?.dirty ?? box)
    }

    private func emphasize() {
        guard !highlights.isEmpty else { return }
        tint(1)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        fade = Task { [weak self] in
            do {
                try await Task.sleep(for:.milliseconds(reduced ? 650 : 230))
                if !reduced {
                    for step in 1...16 {
                        try await Task.sleep(for:.milliseconds(30))
                        self?.tint(1 - CGFloat(step)/16)
                    }
                }
                self?.clearEffect()
            } catch { return }
        }
    }

    func reset(keepPosition: Bool = false, preserveOtherSpeakers:Bool = false) {
        if !preserveOtherSpeakers { clearFadingSpeaker() }
        if let balloon { setNeedsDisplay(balloon.dirty) }
        balloon = nil
        lastFace = nil
        if !keepPosition { lastCenter = nil; lastSide = nil; sideLimit = nil }
        clearEffect()
        slide?.cancel()
        slide = nil
        progress = 1
        history = CaptionHistory()
        setNeedsDisplay(dirtyArea)
        priorBox = .zero
        box = .zero
        priorLine = NSMutableAttributedString()
        line = NSMutableAttributedString()
    }

    private func animateAdvance() {
        slide?.cancel()
        progress = 1
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        progress = 0
        let start = ProcessInfo.processInfo.systemUptime
        slide = Task { [weak self] in
            while !Task.isCancelled {
                let t = min(1, (ProcessInfo.processInfo.systemUptime - start) / 0.26)
                self?.progress = 1 - pow(1-t, 3)
                if let self { self.setNeedsDisplay(self.dirtyArea) }
                if t >= 1 { break }
                try? await Task.sleep(for:.milliseconds(16))
            }
        }
    }

    func update(_ text: String, size: CGFloat, revision: Bool, preview: Bool = false, newSpeaker: Bool = false, replacing: Int = 0) {
        // Reset the two lines and their animations in place. The panel remains
        // visible, so switching speakers does not flash or resize the window.
        if newSpeaker { reset(preserveOtherSpeakers:true) }
        else if previewing || preview { reset(keepPosition:true) }
        previewing = preview
        let old = history
        let advanced = history.accept(text,revision:revision,newSpeaker:newSpeaker,replacing:replacing)
        let correcting = revision && !advanced && !old.current.isEmpty
        if correcting && old.current == history.current && old.previous == history.previous &&
            size == fontSize && lastWidth == bounds.width && box.maxY == bounds.height { return }
        let oldArea = dirtyArea
        clearEffect()
        fontSize = size
        lastWidth = bounds.width
        layoutLines()
        if advanced && !priorBox.isEmpty { animateAdvance() }
        if correcting {
            highlights = CaptionLayout.changes(from:old.current,to:line.string)
            if !highlights.isEmpty { comparison = old.current }
            emphasize()
        }
        setNeedsDisplay(oldArea.isEmpty ? dirtyArea : oldArea.union(dirtyArea))
    }

    // Both modes highlight the displayed line, including its own wrap points.
    private func layoutLines() {
        func measure(width: CGFloat) {
            (line,box) = layout(history.current,available:width,bottom:bounds.height)
            if showPrevious, let previous = history.previous {
                (priorLine,priorBox) = layout(previous,available:width,bottom:box.minY - 6)
            } else {
                priorBox = .zero
                slide?.cancel()
                progress = 1
            }
        }
        if bubbles {
            let maximum = max(3,bounds.width - 60)
            let normal = min(480,bounds.width * 0.52,maximum,sideLimit ?? maximum)
            measure(width:normal)
            // A large font or two long sentences can exceed the available
            // height. Widen the bubble before clipping any of the history.
            if balloonSize.height > bounds.height - 20 && normal < maximum {
                measure(width:maximum)
            }
        } else {
            measure(width:max(1,bounds.width - 48))
        }
    }

    private func layout(_ text: String, available: CGFloat, bottom: CGFloat) -> (NSMutableAttributedString, NSRect) {
        let font = NSFont.systemFont(ofSize:fontSize, weight:.semibold)
        let rows = CaptionLayout.rows(text,limit:max(1,available-2),font:font)
        let displayed = rows.joined(separator:"\n")
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = bubbles ? 4 : 5
        style.lineBreakMode = .byWordWrapping
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width:0, height:-1)
        let line = NSMutableAttributedString(string:displayed,attributes:[
            .font:font, .foregroundColor:NSColor.white, .shadow:shadow, .paragraphStyle:style
        ])
        let widest = rows.map { ($0 as NSString).size(withAttributes:[.font:font]).width }.max() ?? 0
        let width = min(available, ceil(widest) + 2)
        let extent = line.boundingRect(with: NSSize(width:width, height:.greatestFiniteMagnitude),
                                       options:[.usesLineFragmentOrigin, .usesFontLeading])
        let height = bubbles ? max(54,ceil(extent.height) + 26) : ceil(extent.height) + 28
        let padded = bubbles ? max(76,width + 40) : width + 48
        return (line, NSRect(x:(bounds.width - padded)/2, y:bottom - height, width:padded, height:height))
    }

    private func paint(_ text: NSAttributedString, in rect: NSRect, alpha: CGFloat) {
        guard alpha > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setAlpha(alpha)
        context.beginTransparencyLayer(in:rect,auxiliaryInfo:nil)
        NSColor.black.withAlphaComponent(opacity / 100).setFill()
        NSBezierPath(roundedRect:rect, xRadius:16, yRadius:16).fill()
        text.draw(with:rect.insetBy(dx:24,dy:14),options:[.usesLineFragmentOrigin, .usesFontLeading])
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private func paintBalloon(_ balloon: Balloon) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        balloon.drawBackground(opacity:opacity)
        let inner = balloon.body.insetBy(dx:20,dy:13)
        let currentHeight = box.height - 26
        let distance = currentHeight + sentenceGap
        let offset = (distance * (1-progress)).rounded()
        context.saveGState()
        context.clip(to:inner.insetBy(dx:-4,dy:-3))
        func sentence(_ text: NSAttributedString, height: CGFloat, bottom: CGFloat, alpha: CGFloat) {
            guard alpha > 0 else { return }
            let rect = CGRect(x:inner.minX,y:bottom - height,width:inner.width,height:height)
            context.saveGState()
            context.setAlpha(alpha)
            context.beginTransparencyLayer(auxiliaryInfo:nil)
            text.draw(with:rect,options:[.usesLineFragmentOrigin,.usesFontLeading])
            context.endTransparencyLayer()
            context.restoreGState()
        }
        if !priorBox.isEmpty {
            sentence(priorLine,height:priorBox.height-26,bottom:inner.maxY-distance+offset,alpha:1-0.38*progress)
        }
        sentence(line,height:currentHeight,bottom:inner.maxY+offset,alpha:progress)
        context.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using:.copy)
        guard !box.isEmpty else { return }
        if bubbles {
            for fading in retired {
                guard let context = NSGraphicsContext.current?.cgContext else { break }
                context.saveGState()
                context.setAlpha(fading.alpha)
                context.beginTransparencyLayer(auxiliaryInfo:nil)
                fading.balloon.drawBackground(opacity:opacity)
                fading.line.draw(with:fading.balloon.body.insetBy(dx:20,dy:13),options:[.usesLineFragmentOrigin,.usesFontLeading])
                context.endTransparencyLayer()
                context.restoreGState()
            }
            if let balloon { paintBalloon(balloon) }
            return
        }
        // Move the pair together so their backgrounds never overlap, including
        // when either sentence wraps. The newest stays anchored after settling.
        let offset = ((box.height + 6) * (1 - progress)).rounded()
        if !priorBox.isEmpty {
            paint(priorLine,in:priorBox.offsetBy(dx:0,dy:offset),alpha:1 - 0.38 * progress)
        }
        paint(line,in:box.offsetBy(dx:0,dy:offset),alpha:progress)
    }
}

@MainActor final class Subtitle {
    private let panel: NSPanel
    private let view = CaptionView()
    private var timer: Task<Void,Never>?
    private var column:Int?
    func setColumn(_ value:Int?) { column = value }
    static func region(_ rect:CGRect, column:Int?) -> CGRect {
        guard let column else { return rect }
        let w = floor(rect.width/2)
        return CGRect(x:rect.minX+(column==1 ? w:0),y:rect.minY,width:w,height:rect.height)
    }
    init(panel supplied: NSPanel? = nil) {
        let panel = supplied ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.panel = panel
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.contentView = view
    }
    func setOpacity(_ percent: Double) {
        view.opacity = min(100, max(0, percent))
    }
    private var savedFontSize: Double {
        let key = view.bubbles ? "bubbleFontSize" : "size"
        return UserDefaults.standard.object(forKey:key) as? Double ?? 26
    }
    func setFontSize(_ size: Double) { view.setFontSize(size) }
    func setShowPrevious(_ enabled: Bool) { view.setShowPrevious(enabled) }
    func setBubbles(_ enabled: Bool) {
        view.setBubbles(enabled)
        view.setFontSize(savedFontSize)
    }
    func clearFadingSpeaker() { view.clearFadingSpeaker() }
    func retainSpeakers(_ visible:Set<Int>) { view.retainSpeakers(visible) }
    var showingBalloon: Bool { panel.isVisible && view.balloon != nil }
    func follow(_ face: CGRect?) {
        guard panel.isVisible else { return }
        view.follow(face.map { view.convert(panel.convertFromScreen($0),from:nil) })
    }
    func show(_ text: String, revision: Bool = false, preview: Bool = false,
              screen target: NSScreen? = nil, face: CGRect? = nil, newSpeaker: Bool = false, outgoingFace: CGRect? = nil,
              outgoingID:Int? = nil, activeID:Int? = nil) {
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              let screen = target ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let rect = Self.region(screen.visibleFrame,column:column)
        let width = floor(rect.width * 0.90)
        let frame = NSRect(x:floor(rect.midX - width/2), y:rect.minY + 60,
                           width:width, height:max(1,rect.height - 80))
        if panel.frame != frame { panel.setFrame(frame,display:false,animate:false) }
        // The overlay leaves unequal margins for the Dock and menu bar.
        // Center the untracked balloon on the actual display.
        let center = CGPoint(x:column == nil ? screen.frame.midX : rect.midX,y:screen.frame.midY)
        view.screenCenter = view.convert(panel.convertPoint(fromScreen:center),from:nil)
        setOpacity(UserDefaults.standard.object(forKey:"captionOpacity") as? Double ?? CaptionView.defaultOpacity)
        view.selectSpeaker(activeID)
        let oldText = view.history.current
        view.update(text,size:savedFontSize, revision:revision && panel.isVisible, preview:preview, newSpeaker:newSpeaker && view.bubbles)
        view.follow(face.map { view.convert(panel.convertFromScreen($0),from:nil) })
        if let outgoingFace, newSpeaker {
            view.keepSpeaker(oldText,face:view.convert(panel.convertFromScreen(outgoingFace),from:nil),id:outgoingID ?? 0)
        }
        view.displayIfNeeded()
        if !panel.isVisible { panel.orderFrontRegardless() }
        scheduleHide()
    }
    // An ASR correction belongs to the displayed speaker. Keep the panel,
    // anchor and animation in place, even when tracking has moved on.
    func correct(_ text:String, replacing:Int) {
        guard panel.isVisible else { show(text); return }
        view.update(text,size:savedFontSize,revision:true,replacing:replacing)
        view.displayIfNeeded()
        scheduleHide()
    }
    private func scheduleHide() {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.hide(keepPosition:true)
        }
    }
    func hide(keepPosition: Bool = false) {
        timer?.cancel()
        timer = nil
        view.reset(keepPosition:keepPosition)
        if panel.isVisible { panel.orderOut(nil) }
    }
}
