import AppKit
import Vision
import ScreenCaptureKit
import AVFoundation
import Accelerate

struct Mouth {
    let rect: CGRect
    let gap: CGFloat

    // Vision's lip coordinates are relative to the face. Measure the opening
    // perpendicular to the corners, normalized by mouth width, not screen Y.
    static func opening(_ points: [CGPoint]) -> CGFloat? {
        guard let l = points.min(by: { $0.x < $1.x }),
              let r = points.max(by: { $0.x < $1.x }) else { return nil }
        let dx = r.x-l.x, dy = r.y-l.y
        let square = dx*dx + dy*dy
        guard square > 36 else { return nil }
        let distances = points.map { (($0.y-l.y)*dx - ($0.x-l.x)*dy)/square }
        return min(1, (distances.max() ?? 0) - (distances.min() ?? 0))
    }

    // In profile the far corner disappears. The area enclosed by each lip
    // contour is stable under head tilt and does not require both corners.
    static func opening(inner: [CGPoint], outer: [CGPoint], faceWidth: CGFloat, yaw: Double) -> CGFloat? {
        let frontal = opening(inner)
        let weight = CGFloat(min(1,max(0,(abs(yaw)-0.50)/0.45)))
        if weight == 0, let frontal { return frontal }
        guard outer.count >= 4, faceWidth >= 36 else { return frontal }
        func area(_ points:[CGPoint]) -> CGFloat {
            guard points.count > 2, let first = points.first else { return 0 }
            var sum: CGFloat = 0
            for i in 2..<points.count {
                let p = points[i-1], q = points[i]
                sum += (p.x-first.x)*(q.y-first.y) - (q.x-first.x)*(p.y-first.y)
            }
            return abs(sum)/2
        }
        let extent = (outer.map(\.x).max() ?? 0) - (outer.map(\.x).min() ?? 0)
        guard extent >= 5 else { return frontal }
        let width = max(extent,faceWidth * 0.18)
        // Use a face-relative denominator so a two-pixel jitter in a narrow
        // profile cannot turn into a full opening. Outer motion is secondary.
        let inside = area(inner) / (0.42 * width)
        let outside = max(0,area(outer) / width - 0.05 * faceWidth)
        let profile = min(1,(inside * 0.8 + outside * 0.2) / (0.12 * faceWidth))
        guard let frontal else { return profile }
        return frontal * (1-weight) + profile * weight
    }
}

struct SpeakerTrack {
    let id: Int
    var rect: CGRect
    var last: Double
    var gap: CGFloat
    var peaks: [(time:Double, delta:CGFloat)] = []
    // Compare mouth opening to a compressed audio envelope over a short
    // time window. A small lag accounts for sound arriving after the lips.
    var samples: [(time:Double, gap:Double, level:Double)] = []
    func synchrony(ending end:Double) -> Double? {
        let rows = samples.filter { $0.time >= end-1.15 && $0.time <= end+0.12 }
        guard rows.count >= 8 else { return nil }
        var best:Double?
        for lag in [0,1,2] {
            var x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0, n = 0.0
            for i in lag..<rows.count {
                let a = rows[i-lag], b = rows[i]
                guard b.time-a.time <= 0.155 else { continue }
                n += 1; x += a.gap; y += b.level
                xx += a.gap*a.gap; yy += b.level*b.level; xy += a.gap*b.level
            }
            let vx = n*xx-x*x, vy = n*yy-y*y
            guard n >= 7, vx > n*n*0.00015, vy > n*n*0.00005 else { continue }
            let correlation = (n*xy-x*y)/sqrt(vx*vy)
            best = max(best ?? -1,correlation-Double(lag)*0.04)
        }
        return best
    }
}

struct SpeakerTracker {
    private var tracks: [SpeakerTrack] = []
    private var serial = 0

    mutating func observe(_ mouths: [Mouth], at now: Double, audible: Bool, level: Double? = nil) {
        var unused = tracks.filter { now - $0.last < 0.38 }
        var updated: [SpeakerTrack] = []
        for mouth in mouths {
            let rect = mouth.rect
            func distance(_ t: SpeakerTrack) -> CGFloat {
                let ratio = rect.width / max(0.001,t.rect.width)
                guard (0.62...1.6).contains(ratio) else { return .infinity }
                return hypot((t.rect.midX-rect.midX)/rect.width,(t.rect.midY-rect.midY)/rect.height)
            }
            if let index = unused.indices.min(by: { distance(unused[$0]) < distance(unused[$1]) }),
               distance(unused[index]) < 0.6 {
                var t = unused.remove(at:index)
                let change = abs(t.gap-mouth.gap)
                t.peaks.removeAll { now - $0.time > 3 }
                if audible && now-t.last < 0.28 && change >= 0.033 && max(t.gap,mouth.gap) >= 0.07 {
                    t.peaks.append((now,min(change,0.28)))
                }
                let old = t.rect
                t.rect = CGRect(x:old.minX*0.4+rect.minX*0.6,y:old.minY*0.4+rect.minY*0.6,
                                width:old.width*0.4+rect.width*0.6,height:old.height*0.4+rect.height*0.6)
                if let level, level.isFinite {
                    t.samples.removeAll { now-$0.time > 1.5 }
                    t.samples.append((now,Double(mouth.gap),level))
                }
                t.last = now
                t.gap = mouth.gap
                updated.append(t)
            } else {
                serial += 1
                updated.append(SpeakerTrack(id:serial,rect:rect,last:now,gap:mouth.gap))
            }
        }
        tracks = updated + unused
    }
    func visible(at now: Double) -> [SpeakerTrack] {
        tracks.filter { now - $0.last <= 0.18 }
    }
    func speaker(ending end: Double, at now: Double) -> SpeakerTrack? {
        guard now-end < 1.1 else { return nil }
        var matches: [(track:SpeakerTrack,score:Double)] = []
        var best: SpeakerTrack?
        var high: CGFloat = 0, second: CGFloat = 0
        for t in visible(at:now) {
            let changes = t.peaks.filter { $0.time >= end-0.68 && $0.time <= end+0.16 }
            guard changes.count >= 2, let recent = changes.last, now - recent.time < 0.56 else { continue }
            let score = changes.reduce(CGFloat.zero) { $0 + $1.delta }
            if score >= 0.09, let sync = t.synchrony(ending:end) {
                matches.append((t,sync))
            }
            if score > high { second = high; high = score; best = t }
            else { second = max(second,score) }
        }
        // Require evidence from both candidates before overriding the motion
        // winner. Decline a tie instead of guessing from face size.
        if matches.count >= 2 {
            matches.sort { $0.score > $1.score }
            if matches[0].score >= 0.56 && matches[0].score-matches[1].score >= 0.22 {
                return matches[0].track
            }
            if matches[1].score >= 0.54 { return nil }
        }
        return high >= 0.13 && high > second*1.55 ? best : nil
    }
}

// Audio timestamps map SpeechAnalyzer's sample timeline to screen frames.
// No face images, audio recordings or biometric templates are retained.
final class FaceFeed: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label:"relay.frames",qos:.userInitiated)
    private let analysis = DispatchQueue(label:"relay.vision",qos:.userInitiated)
    private let gate = DispatchSemaphore(value:1)
    private let lock = NSLock()
    private var audioStart: Double?
    private var lastSound = -Double.infinity
    private var lastFrame = -Double.infinity
    private var energy: [(time:Double,value:Double)] = []
    var callback: (@MainActor ([Mouth],Double,Bool,Double?) -> Void)?

    func audio(_ pcm: AVAudioPCMBuffer, timestamp: Double, start: Double) {
        guard timestamp.isFinite else { return }
        var level: Float = 0
        if let channels = pcm.floatChannelData, pcm.frameLength > 0 {
            for i in 0..<(pcm.format.isInterleaved ? 1 : Int(pcm.format.channelCount)) {
                var rms: Float = 0
                vDSP_rmsqv(channels[i],1,&rms,vDSP_Length(pcm.frameLength))
                level = max(level,rms)
            }
        }
        lock.lock()
        if audioStart == nil { audioStart = start }
        if level > 0.001 { lastSound = timestamp }
        energy.removeAll { timestamp-$0.time > 0.5 }
        energy.append((timestamp,sqrt(Double(max(0,level)))))
        lock.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let stamp = sample.presentationTimeStamp.seconds
        guard type == .screen, stamp.isFinite, stamp-lastFrame >= 0.052,
              let pixel = sample.imageBuffer, gate.wait(timeout:.now()) == .success else { return }
        lastFrame = stamp
        lock.lock()
        let start = audioStart
        let audible = abs(stamp-lastSound) < 0.16
        let level = energy.lazy.filter { abs(stamp-$0.time) <= 0.065 }.map(\.value).max()
        lock.unlock()
        guard let start else { gate.signal(); return }
        analysis.async { [self] in
            defer { gate.signal() }
            autoreleasepool {
                let faces = Self.detect(pixel)
                Task { @MainActor [weak self] in self?.callback?(faces,stamp-start,audible,level) }
            }
        }
    }

    static func detect(_ pixel: CVPixelBuffer) -> [Mouth] {
        let size = CGSize(width:CVPixelBufferGetWidth(pixel),height:CVPixelBufferGetHeight(pixel))
        let handler = VNImageRequestHandler(cvPixelBuffer:pixel,orientation:.up,options:[:])
        // The landmarks request's implicit face detector can miss profiles.
        // Detect rectangles explicitly, then refine all faces in one pass.
        let boxes = VNDetectFaceRectanglesRequest()
        boxes.revision = VNDetectFaceRectanglesRequestRevision3
        let landmarks = VNDetectFaceLandmarksRequest()
        do {
            try handler.perform([boxes])
            let faces = (boxes.results ?? []).filter { $0.confidence >= 0.5 && $0.boundingBox.width * size.width >= 36 }
            if !faces.isEmpty { landmarks.inputFaceObservations = faces }
            try handler.perform([landmarks])
        } catch { return [] }
        return (landmarks.results ?? []).compactMap { face in
            let width = face.boundingBox.width * size.width
            guard face.confidence >= 0.5, width >= 36, let lips = face.landmarks,
                  let gap = Mouth.opening(inner:lips.innerLips?.pointsInImage(imageSize:size) ?? [],
                                          outer:lips.outerLips?.pointsInImage(imageSize:size) ?? [],
                                          faceWidth:width,yaw:face.yaw?.doubleValue ?? 0) else { return nil }
            return Mouth(rect:face.boundingBox,gap:gap)
        }
    }
}

// Stabilize only the displayed position. Lip detection still uses every sample.
struct BalloonAnchor {
    private var position: CGRect?
    private var lastTime = -Double.infinity
    private var pending: (face: CGRect, since: Double)?
    private var slide: (from: CGRect, to: CGRect, start: Double)?

    private func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        max(abs(a.midX-b.midX),abs(a.midY-b.midY),
            abs(a.width-b.width)/2,abs(a.height-b.height)/2)
    }

    mutating func update(_ face: CGRect, at time: Double) -> CGRect {
        if time - lastTime > 0.28 { pending = nil; slide = nil }
        lastTime = time
        guard let old = position else {
            position = face
            return face
        }
        let delta = distance(face,old)
        let threshold = min(120,max(60,old.width * 0.30))
        // A scene cut or a distant new speaker gets a fresh position.
        if delta > max(220,old.width * 1.1) {
            pending = nil
            slide = nil
            position = face
            return face
        }
        // Finish one short move to a fixed destination instead of chasing
        // every new frame while the person talks.
        if let motion = slide {
            let t = min(1,max(0,(time-motion.start)/0.24))
            if t == 1 {
                slide = nil
                position = motion.to
                return motion.to
            }
            let mix = t*t*(3-2*t)
            let a = motion.from, b = motion.to
            let next = CGRect(x:a.minX + mix*(b.minX-a.minX), y:a.minY + mix*(b.minY-a.minY),
                              width:a.width + mix*(b.width-a.width), height:a.height + mix*(b.height-a.height))
            position = next
            return next
        }
        guard delta > threshold else {
            pending = nil
            return old
        }
        guard let candidate = pending, distance(candidate.face,face) <= threshold else {
            pending = (face,time)
            return old
        }
        if time - candidate.since >= 0.32 {
            pending = nil
            slide = (old,face,time)
        }
        return old
    }
}

@MainActor final class SpeakerSession {
    let overlay: Subtitle
    var displayID: CGDirectDisplayID?
    private var tracker = SpeakerTracker()
    private var anchor = BalloonAnchor()
    private var latest = -Double.infinity
    private var lastReceipt = -Double.infinity
    private var selected: Int?
    // Losing the tail is temporary. Keep the caption owner until we can
    // associate a new translation with a different speaking track.
    private var owner: SpeakerTrack?
    private var unassigned: String?
    private var voiceTracks: [Int:Int] = [:]
    private var currentVoice: Int?
    private var lastCaptionEnd = -Double.infinity
    private var speakingFrames: [(time:Double,track:SpeakerTrack)] = []
    private var lastSpeech = -Double.infinity
    private var canAttach = false
    private var timeout: Task<Void,Never>?
    init(overlay: Subtitle) {
        self.overlay = overlay
        canAttach = overlay.showingBalloon
    }
    deinit { timeout?.cancel() }

    private var screen: NSScreen? {
        NSScreen.screens.first { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 == displayID }
    }
    private func screenFace(_ rect: CGRect) -> CGRect? {
        guard let frame = screen?.frame else { return nil }
        let face = CGRect(x:frame.minX + rect.minX*frame.width,y:frame.minY + rect.minY*frame.height,
                          width:rect.width*frame.width,height:rect.height*frame.height)
        return face
    }
    private func stableFace(_ rect: CGRect) -> CGRect? {
        guard let face = screenFace(rect) else { return nil }
        return anchor.update(face,at:latest)
    }
    func track(ending end:Double) -> SpeakerTrack? {
        guard ProcessInfo.processInfo.systemUptime - lastReceipt < 0.28 else { return nil }
        if let frame = speakingFrames.last(where:{ $0.time <= end+0.12 && $0.time >= end-0.22 }) {
            return frame.track
        }
        return tracker.speaker(ending:min(end,latest),at:latest)
    }
    private func changesSpeaker(_ track: SpeakerTrack) -> Bool {
        guard let owner, owner.id != track.id else { return false }
        if tracker.visible(at:latest).contains(where:{ $0.id == owner.id }) { return true }
        // Vision can assign another track after a missed frame sequence.
        // A brief loss followed by a face at the same location is a reattach.
        let old = owner.rect, next = track.rect
        let overlap = old.intersection(next)
        return latest - owner.last > 2 || overlap.isNull ||
            overlap.width * overlap.height < 0.45 * max(old.width*old.height,next.width*next.height)
    }
    private func attach(_ track: SpeakerTrack, changed: Bool) -> CGRect? {
        if changed { anchor = BalloonAnchor() }
        owner = track
        selected = track.id
        return stableFace(track.rect)
    }
    private func pin() {
        selected = nil
        timeout?.cancel()
        overlay.follow(nil)
    }
    private func expireIfStalled() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(280)) } catch { return }
            self?.pin()
        }
    }
    func observe(_ mouths: [Mouth], at time: Double, audible: Bool, level:Double? = nil) {
        latest = time
        lastReceipt = ProcessInfo.processInfo.systemUptime
        tracker.observe(mouths,at:time,audible:audible,level:level)
        let active = tracker.speaker(ending:time,at:time)
        speakingFrames.removeAll { time - $0.time > 3 }
        if let active { speakingFrames.append((time,active)) }
        guard overlay.showingBalloon else { return }
        let visible = tracker.visible(at:time)
        overlay.retainSpeakers(Set(visible.map(\.id)))
        // A cut or occlusion may last much longer than a recognition update.
        // Keep looking throughout continuous speech, but don't move old text
        // onto the next speaker after a pause.
        if audible { lastSpeech = time }
        else if time - lastSpeech > 0.85 { canAttach = false }
        if canAttach, let candidate = active {
            let changed = changesSpeaker(candidate)
            // Lip motion can switch before the first new subtitle arrives.
            // Never move the old person's words onto the new person's face.
            if changed && unassigned == nil {
                pin()
                return
            }
            let face = attach(candidate,changed:changed)
            if changed, let unassigned {
                overlay.show(unassigned,screen:screen,face:face,newSpeaker:true)
            } else { overlay.follow(face) }
            unassigned = nil
        } else if let selected, let t = tracker.visible(at:time).first(where:{ $0.id == selected }),
                  let last = t.peaks.last, time - last.time < 0.62 {
            owner = t
            overlay.follow(stableFace(t.rect))
        } else {
            if selected != nil { pin() }
            return
        }
        expireIfStalled()
    }
    func correct(_ text:String, replacing:Int) {
        if unassigned != nil { unassigned = text }
        overlay.correct(text,replacing:replacing)
    }
    func show(_ text: String, revision: Bool, end: Double, voice: Int? = nil, observed: SpeakerTrack? = nil) {
        timeout?.cancel()
        let fresh = ProcessInfo.processInfo.systemUptime - lastReceipt < 0.28
        canAttach = true
        lastSpeech = max(lastSpeech,end)
        let visible = fresh ? tracker.visible(at:latest) : []
        let timed = observed ?? track(ending:end)
        var speaker = visible.first { $0.id == timed?.id }
        // A previously linked voice can keep its face through a pause in
        // lip movement. Never attach a new voice to a stale, unrelated track.
        let mapped = voice.flatMap { voiceTracks[$0] }
        let newVoice = voice != nil && currentVoice != nil && voice != currentVoice
        if let known = visible.first(where:{ $0.id == mapped }), speaker == nil || newVoice {
            speaker = known
        } else if newVoice, speaker?.id == owner?.id {
            // Motion from the last syllable can linger across a handoff.
            speaker = nil
        }
        if let voice, let speaker {
            voiceTracks = voiceTracks.filter { $0.value != speaker.id }
            voiceTracks[voice] = speaker.id
        }
        let newFace = speaker.map(changesSpeaker) ?? false
        let changed = overlay.showingBalloon && (newVoice || newFace)
        var outgoing: CGRect?
        let outgoingID = owner?.id
        if changed {
            if end-lastCaptionEnd <= 2, let speaker, let old = visible.first(where:{ $0.id == owner?.id }),
               old.id != speaker.id {
                outgoing = screenFace(old.rect)
            }
            owner = nil
            currentVoice = nil
        }
        if let voice { currentVoice = voice }
        lastCaptionEnd = end
        unassigned = speaker == nil ? text : nil
        if speaker == nil { selected = nil }
        let face = speaker.flatMap { attach($0,changed:changed) }
        overlay.show(text,revision:revision,screen:screen,face:face,newSpeaker:changed,outgoingFace:outgoing,
                     outgoingID:outgoingID,activeID:speaker?.id)
        if face != nil { expireIfStalled() }
    }
}
