import Foundation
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

    @MainActor static func main() async throws {
        let request = try JSONDecoder().decode(Input.self,from:FileHandle.standardInput.readDataToEndOfFile())
        guard request.weights.count == CaptionTiming.calibrated.count, request.pace > 0 else { throw Problem("invalid settings") }
        let bytes = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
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
