import Foundation
import Accelerate
import AVFoundation
import CoreMedia
import Speech
import Translation

// Offline replay of a single public lecture segment through the same audio
// and caption path as Relay. The reference is used only after recognition.
@main struct Measure {
    struct Reference: Decodable { let text:String; let end:Double }
    struct Input: Decodable {
        let weights:[Double]
        let cues:[Reference]
        let pace:Double
        let peer:String
    }
    struct Point: Encodable {
        let x:CaptionTiming.Features
        let y:Double
        let prediction:Double
    }
    struct Result: Encodable {
        var original = [String]()
        var raw = [String]()
        var count = 0
        var korean = 0
        var gaps = 0
        var revisions = 0
        var estimates = 0
        var turnChecks = 0
        var earlyEnds = 0
        var boundaries = 0
        var frames = 0
        var faceFrames = 0
        var multiFrames = 0
        var speakerFrames = 0
        var voiceChecks = 0
        var voiceMatches = 0
        var mixBlocks = 0
        var soloBlocks = 0
        var splitMS = 0.0
        var gainDB = 0.0
        var clock = [Point]()
        var cues = [Point]()
    }

    static func point(_ part:String,_ full:String,_ duration:Double,_ end:Double,_ weights:[Double]) -> Point {
        let f = CaptionTiming.features(part,in:full,seconds:duration)
        return Point(x:f,y:end,prediction:f.estimate(weights))
    }

    // Later word timestamps let us score a fallback that is needed only
    // while the recognizer is still emitting provisional hypotheses.
    static func wordPoints(_ row:Heard,weights:[Double]) -> [Point] {
        let duration = row.range.duration.seconds
        guard duration > 1.2, row.wordEnds.count > 1 else { return [] }
        var points = [Point]()
        var positions = [String.Index]()
        for i in row.text.indices where row.text[i].isLetter || row.text[i].isNumber {
            positions.append(row.text.index(after:i))
        }
        var used = Set<Int>()
        for stamp in row.wordEnds {
            let end = stamp.time.seconds - row.range.start.seconds
            guard end > 0.2, end < duration-0.2, stamp.letters >= 4,
                  stamp.letters + 4 <= positions.count, used.insert(stamp.letters).inserted else { continue }
            let i = positions[stamp.letters-1]
            if row.text[i].isLetter || row.text[i].isNumber { continue }
            let prefix = String(row.text[..<i])
            points.append(point(prefix,row.text,duration,end,weights))
        }
        return points
    }

    // Inspect four seconds of the publisher's actual silent video at 10 fps,
    // paired with the matching PCM. These counts measure coverage only.
    struct VisionStats:Sendable {
        var frames = 0, faces = 0, multiple = 0, assigned = 0, voices = 0, same = 0
    }
    static func inspect(_ url:URL, audio:Data) async throws -> VisionStats {
        let movie = AVURLAsset(url:url)
        guard let track = try await movie.loadTracks(withMediaType:.video).first else {
            throw Problem("Missing study video")
        }
        let reader = try AVAssetReader(asset:movie)
        let out = AVAssetReaderTrackOutput(track:track,outputSettings:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        reader.add(out)
        guard reader.startReading() else { throw Problem("Cannot read study frames") }
        var tracker = SpeakerTracker(), result = VisionStats()
        let groups = VoiceGroups()
        try await groups.start()
        let bank = LanguageWindow()
        let fmt = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
        var previous:Int?
        while let frame = out.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let pixel = frame.imageBuffer else { throw Problem("No frame") }
            let i = result.frames
            let lower = (60+i)*3200
            let pcm = AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:1600)!
            pcm.frameLength = 1600
            _ = audio.copyBytes(to:UnsafeMutableRawBufferPointer(start:pcm.int16ChannelData![0],count:3200),
                                from:lower..<(lower+3200))
            bank.append(pcm)
            var level:Float = 0
            let values = vDSP.integerToFloatingPoint(Array(UnsafeBufferPointer(start:pcm.int16ChannelData![0],count:1600)),floatingPointType:Float.self)
            vDSP_rmsqv(values,1,&level,1600)
            let faces = autoreleasepool { FaceFeed.detect(pixel) }
            let t = Double(i)/10
            tracker.observe(faces,at:t,audible:level>33,level:sqrt(Double(level)/32768))
            let turn = tracker.speaker(ending:t,at:t)
            result.frames += 1
            if !faces.isEmpty { result.faces += 1 }
            if faces.count >= 2 { result.multiple += 1 }
            if turn != nil { result.assigned += 1 }
            if (i+1).isMultiple(of:20) {
                let range = CMTimeRange(start:CMTime(value:Int64(i-19),timescale:10),duration:CMTime(value:2,timescale:1))
                if let voice = await groups.identify(window:bank,range:range,final:true,face:turn?.id) {
                    result.voices += 1
                    if previous == voice { result.same += 1 }
                    previous = voice
                }
            }
        }
        await groups.stop()
        guard reader.status == .completed, result.frames==40 else { throw Problem("Incomplete video") }
        return result
    }

    struct SplitStats: Sendable {
        var mixed = 0, solo = 0, elapsed = 0.0, gain = 0.0
    }
    // Two consecutive hops. Resolve one permutation over the full five
    // seconds so a swap in the middle hurts the score. Solo is a control,
    // not a ground-truth claim that a recording contains only one speaker.
    static func separation(_ audio:Data,_ peer:Data) async throws -> SplitStats {
        func source(_ data:Data) -> [Float] {
            let samples = data[192000..<352000].withUnsafeBytes { Array($0.bindMemory(to:Int16.self)) }
            let values = vDSP.integerToFloatingPoint(samples,floatingPointType:Float.self)
            return vDSP.divide(values,max(1,vDSP.rootMeanSquare(values)))
        }
        let a = source(audio), b = source(peer)
        let mix = vDSP.add(a,b)
        let scale = min(3000,30500/max(1,vDSP.maximumMagnitude(mix),vDSP.maximumMagnitude(a)))
        func score(_ x:[Float],_ y:[Float]) -> Double {
            let dot = Double(vDSP.dot(x,y))
            let total = Double(vDSP.dot(x,x))*Double(vDSP.dot(y,y))
            let r2 = min(0.999999,max(1e-6,dot*dot/max(1e-12,total)))
            return 10*log10(r2/(1-r2))
        }
        var result = SplitStats()
        for mixed in [true,false] {
            let net = SpeechSeparator()
            try await net.start()
            var left = [Int16](), right = [Int16]()
            let signal = vDSP.floatingPointToInteger(vDSP.multiply(scale,mixed ? mix : a),
                                                    integerType:Int16.self,rounding:.towardNearestInteger)
            let t = ProcessInfo.processInfo.systemUptime
            for start in [0,40000] {
                let output = try await net.separate(Array(signal[start..<(start+40000)]))
                if output.overlap {
                    if mixed { result.mixed += 1 } else { result.solo += 1 }
                }
                left += output.first
                right += output.second
            }
            result.elapsed += (ProcessInfo.processInfo.systemUptime-t)*250
            await net.stop()
            if mixed {
                let x = vDSP.integerToFloatingPoint(left,floatingPointType:Float.self)
                let y = vDSP.integerToFloatingPoint(right,floatingPointType:Float.self)
                result.gain = (max(score(a,x)+score(b,y),score(a,y)+score(b,x))
                            - score(a,mix)-score(b,mix))/2
            }
        }
        return result
    }

    @MainActor static func main() async throws {
        let request = try JSONDecoder().decode(Input.self,from:FileHandle.standardInput.readDataToEndOfFile())
        guard request.weights.count == CaptionTiming.calibrated.count, request.pace > 0 else { throw Problem("invalid settings") }
        let bytes = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
        let path = URL(fileURLWithPath:CommandLine.arguments[1])
        let video = path.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("video").appendingPathComponent(path.deletingPathExtension().lastPathComponent+".mp4")
        async let vision = inspect(video,audio:bytes)
        let peer = try Data(contentsOf:URL(fileURLWithPath:request.peer))
        async let mixing = separation(bytes,peer)
        let locale = Locale(identifier:"en_US")
        let module = SpeechTranscriber(locale:locale,preset:.timeIndexedProgressiveTranscription)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module]),
              format.sampleRate == 16000, format.channelCount == 1, format.commonFormat == .pcmFormatInt16 else {
            throw Problem("requires English on-device speech, 16 kHz mono PCM")
        }
        let translator = TranslationSession(installedSource:locale.language,target:.init(identifier:"ko"))
        try await translator.prepareTranslation()
        let feed = Feed(format) { fatalError($0.localizedDescription) }
        let batches = SpeechBatches()
        batches.receive(feed,locale:locale,language:"en",bilingual:false)
        feed.captionPauses(enabled:true)
        defer { batches.stop() }
        let reader = Task { @MainActor in
            var stats = Result()
            var gate = SentenceGate()
            gate.timing.weights = request.weights
            var history = CaptionHistory()
            for try await batch in batches.stream.stream {
                for h in batch {
                    if h.final {
                        stats.raw.append(h.text)
                        stats.clock += wordPoints(h,weights:request.weights)
                    }
                    for item in gate.accept(h) {
                        let text = CaptionGaps.clean(try await translator.translate(item.text).targetText)
                        stats.count += 1
                        if text.unicodeScalars.contains(where:{ (0xAC00...0xD7A3).contains($0.value) }) { stats.korean += 1 }
                        if text.contains("..") || text.contains("…") || text.isEmpty { stats.gaps += 1 }
                        if item.replacing > 0 {
                            stats.original.removeLast(min(stats.original.count,item.replacing))
                            stats.revisions += 1
                        }
                        stats.original.append(item.text)
                        history.accept(text,revision:item.replacing>0,replacing:item.replacing)
                    }
                }
            }
            stats.estimates = gate.estimates
            return stats
        }
        // Pace 80 ms audio packets instead of sending the file all at once.
        // This exercises the streaming queue, not wall-clock subtitle latency.
        // Replay a parallel microphone endpoint probe. No audio goes to
        // any device and no probe decision is applied to incoming captions.
        let probe = TurnDetector()
        var boundaries = 0
        let begin = ProcessInfo.processInfo.systemUptime
        for offset in stride(from:0,to:bytes.count,by:2560) {
            let count = min(2560,bytes.count-offset)
            let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:UInt32(count/2))!
            buffer.frameLength = buffer.frameCapacity
            bytes.copyBytes(to:UnsafeMutableRawBufferPointer(start:buffer.int16ChannelData![0],count:count),from:offset..<(offset+count))
            feed.queue.sync { feed.push(buffer) }
            if probe.boundary(buffer) { boundaries += 1 }
            let elapsed = ProcessInfo.processInfo.systemUptime-begin
            let wait = Double(offset+count)/32000/request.pace - elapsed
            if wait > 0 { try await Task.sleep(for:.seconds(wait)) }
        }
        feed.finishCaptions()
        var result = try await reader.value
        guard probe.available && probe.frames > 0 else { throw Problem("Turn model unavailable") }
        let split = try await mixing
        result.mixBlocks = split.mixed
        result.soloBlocks = split.solo
        result.gainDB = split.gain
        result.splitMS = split.elapsed
        let visual = try await vision
        result.frames = visual.frames
        result.faceFrames = visual.faces
        result.multiFrames = visual.multiple
        result.speakerFrames = visual.assigned
        result.voiceChecks = visual.voices
        result.voiceMatches = visual.same
        result.turnChecks = probe.predictions
        result.earlyEnds = probe.advanced
        result.boundaries = boundaries
        // Score the same fallback on independent publisher times, including
        // overlapping 3–10 s phrases as well as the full sampled span.
        let refs = request.cues
        for i in refs.indices {
            let start = i == 0 ? 0 : refs[i-1].end
            for j in (i+1)..<refs.count {
                let duration = refs[j].end-start
                if duration < 2 || (duration > 11 && !(i == 0 && j == refs.count-1)) { continue }
                let full = refs[i...j].map(\.text).joined(separator:" ")
                for k in i..<j {
                    let part = refs[i...k].map(\.text).joined(separator:" ")
                    let end = refs[k].end-start
                    if end > 0 && end < duration {
                        result.cues.append(point(part,full,duration,end,request.weights))
                    }
                }
            }
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(result))
    }
}
