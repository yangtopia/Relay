import Foundation
import AVFoundation
import Speech
import NaturalLanguage

// The capture queue appends mono PCM; the language worker reads the end of
// the corresponding speech range. Keep a few seconds only, never an audio file.
final class LanguageWindow: @unchecked Sendable {
    private var samples = Data()
    private var total = 0
    private let lock = NSLock()
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.int16ChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        lock.lock()
        samples.append(Data(bytes:channel,count:n*2))
        total += n
        if samples.count > 320000 { samples = Data(samples.suffix(256000)) }
        lock.unlock()
    }
    func window(at end: Double, duration: Double = 1.6) -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard end.isFinite else { return Data() }
        let last = samples.count - 2 * max(0,total - Int(end * 16000))
        guard last > 0 else { return Data() }
        return samples.subdata(in:max(0,last-Int(duration*16000)*2)..<last)
    }
}

// Each model runs in a separate process. The owning actor serializes all
// request/response pairs. A short read or helper exit never reuses a result.
final class AudioModel {
    private let task = Process()
    private let input = Pipe(), output = Pipe()
    func start(_ name:String,arguments:[String] = []) throws {
        let bundle = Bundle.main.bundleURL
        let kit = bundle.pathExtension == "app" ? bundle.appendingPathComponent("Contents")
            : URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("VoiceKit")
        task.arguments = arguments
        task.executableURL = kit.appendingPathComponent("MacOS/" + name)
        task.currentDirectoryURL = kit.appendingPathComponent("Resources")
        task.standardInput = input
        task.standardOutput = output
        try task.run()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
    }
    func stop() {
        try? input.fileHandleForWriting.close()
        if task.isRunning { task.terminate() }
    }
    func send(_ data:Data,limit:Int = 96_000) throws {
        guard !data.isEmpty, data.count <= limit, data.count.isMultiple(of:2) else {
            throw Problem("분석할 음성 구간이 올바르지 않아요.")
        }
        var n = UInt32(data.count/2).littleEndian
        var packet = withUnsafeBytes(of:&n) { Data($0) }
        packet.append(data)
        try input.fileHandleForWriting.write(contentsOf:packet)
    }
    func read(_ count:Int,timeout:Int32? = nil) throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            if let timeout {
                var fd = pollfd(fd:output.fileHandleForReading.fileDescriptor,events:Int16(POLLIN),revents:0)
                guard poll(&fd,1,timeout) > 0 else { throw Problem("음성 분석 대기 시간이 초과됐어요.") }
            }
            guard let data = try output.fileHandleForReading.read(upToCount:count-bytes.count), !data.isEmpty else {
                throw Problem("음성 분석 엔진이 중단됐어요.")
            }
            bytes.append(data)
        }
        return bytes
    }
}

actor LanguageID {
    private let model = AudioModel()
    func start() throws { try model.start("Language") }
    func stop() { model.stop() }
    func detect(_ data:Data, microphone:Bool = false) throws -> String? {
        guard data.count >= 12800 else { return nil }
        try model.send(data)
        let byte = try model.read(1)[0]
        if byte == 75 && microphone { return "ko" }
        return byte == 74 ? "ja" : (byte == 69 ? "en" : nil)
    }
}

// Online, session-local speaker clustering. Work only on recognized speech,
// using the audio timestamp rather than the later time a translation arrives.
actor VoiceGroups {
    private struct Group {
        var center: [Float]
        var face: Int?
        var provisional: Bool
    }
    private let model = AudioModel()
    private let activity = SpeechActivity()
    private var active = false
    private var groups: [Group] = []
    private var lastEnd = -Double.infinity
    private var lastSpeaker: Int?
    private var lastFace: Int?
    private var lastUpdate = -Double.infinity

    func start() throws {
        try model.start("SpeakerID")
        active = true
    }
    func stop() {
        active = false
        groups.removeAll()
        lastEnd = -Double.infinity
        lastSpeaker = nil
        lastFace = nil
        lastUpdate = -Double.infinity
        activity.stop()
        model.stop()
    }
    private func unit(_ vector: [Float]) -> [Float]? {
        let length = sqrt(vector.reduce(Float(0)) { $0 + $1*$1 })
        guard length.isFinite, length > 1e-6 else { return nil }
        return vector.map { $0 / length }
    }
    private func features(_ audio:Data) throws -> [Float]? {
        try model.send(audio)
        let count = try model.read(4).withUnsafeBytes { Int($0.loadUnaligned(as:UInt32.self)) }
        guard count > 0 && count <= 4096 else { return nil }
        let data = try model.read(count*4)
        return unit(data.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) })
    }

    func identify(window:LanguageWindow, range:CMTimeRange, final:Bool, face:Int?) -> Int? {
        let end = range.end.seconds
        guard active, end.isFinite, range.duration.seconds.isFinite, end >= lastEnd-0.05 else { return nil }
        let duration = min(1.55,range.duration.seconds)
        guard duration >= 0.65 else { return nil }
        // Limit inference on character-by-character updates. Never carry the
        // answer into a disjoint result or across a visible speaker change.
        if !final, end-lastEnd < 0.36, range.start.seconds < lastEnd, face == lastFace {
            return lastSpeaker
        }
        let audio = window.window(at:end,duration:duration)
        guard audio.count >= 20800 else { return nil }
        let voiced = audio.withUnsafeBytes { bytes -> Bool in
            let data = bytes.bindMemory(to:Int16.self)
            var sound = 0
            for i in stride(from:0,to:data.count,by:160) {
                if data[i..<min(data.count,i+160)].contains(where:{ abs(Int($0)) > 160 }) { sound += 1 }
            }
            return sound >= 32
        }
        guard voiced else { return nil }
        let elapsed = end-lastEnd
        let recent = window.window(at:end,duration:5.0)
        let mask = activity.analyze(recent)
        let slot = mask.flatMap { $0.dominant(ending:$0.samples) }
        let priorSlot = mask.flatMap { m in
            range.start.seconds < lastEnd && elapsed>=0 && elapsed<=3.0 ? m.dominant(ending:m.samples-Int(elapsed*16000)) : nil
        }
        let same = slot != nil && priorSlot == slot
        let changed = slot != nil && priorSlot != nil && !same
        // A final range is a new attribution decision. A local slot may
        // have been reused for somebody else before this utterance began.
        let floor = final ? max(0,recent.count/2-Int(min(5,range.duration.seconds)*16000)) : 0
        let clean = slot.flatMap { mask?.isolated(recent,speaker:$0,fromSample:floor) }
        let sample = clean ?? audio
        if mask != nil && slot == nil && !final && face == nil {
            return elapsed<=0.75 ? lastSpeaker : nil
        }
        let vector:[Float]
        do {
            guard let match = try features(sample) else { return nil }
            vector = match
        } catch {
            // Face-based captions must still work if the optional helper fails.
            stop()
            return nil
        }
        let prior = lastSpeaker
        lastEnd = end
        lastFace = face
        lastSpeaker = nil
        let reliable = clean != nil && sample.count>=32_000
        // Local slots can confirm a change even when a short interjection
        // is quieter than the previous speaker. Never persist the slot itself.
        let ranked = groups.indices.map { i -> (Int,Float) in
            let similarity = zip(groups[i].center,vector).reduce(Float.zero) { $0 + $1.0 * $1.1 }
            let isLast = prior == i+1
            let bias:Float = face != nil || !isLast ? 0 : (changed ? -0.38 : (same ? 0.20 : 0))
            return (i,similarity+bias)
        }.sorted { $0.1 > $1.1 }
        if let (best,score) = ranked.first {
            let sameFace = face != nil && groups[best].face == face
            let otherFace = face != nil && groups[best].face != nil && !sameFace
            let margin = score - (ranked.dropFirst().first?.1 ?? -1)
            let threshold: Float = otherFace ? 0.62 : (sameFace ? 0.37 :
                (mask == nil ? 0.51 : (reliable ? 0.42 : (final ? 0.40 : 0.31))))
            if score >= threshold && (sameFace || margin>=0.035 || (same && prior==best+1)) {
                if reliable && groups[best].provisional && same && prior == best+1 {
                    groups[best].center=vector
                    groups[best].provisional=false
                    lastUpdate=end
                } else if score >= 0.58 && end-lastUpdate > 0.9 &&
                        (reliable || (mask == nil && duration >= 1.1)) {
                    let average = zip(groups[best].center,vector).map { 0.8*$0.0 + 0.2*$0.1 }
                    if let center = unit(average) { groups[best].center = center }
                    lastUpdate = end
                }
                if let face { groups[best].face = face }
                lastSpeaker = best+1
                return lastSpeaker
            }
            if !otherFace, prior != nil, elapsed<=0.65, face == nil, same {
                lastSpeaker = prior
                return prior
            }
            if score > threshold-0.04 || (sameFace && score > 0.23) { return nil }
            if mask != nil && clean == nil && face == nil { return nil }
        }
        guard duration >= (final ? 0.85 : 1.0), groups.count < 32 else { return nil }
        groups.append(Group(center:vector,face:face,provisional: !reliable))
        lastSpeaker = groups.count
        lastUpdate = end
        return lastSpeaker
    }
}

struct Heard {
    var text: String
    let range: CMTimeRange
    let final: Bool
    let language: String
    var end: Double { range.end.seconds }
    // Number of previously displayed pieces of this same ASR range to revise.
    // A later sentence is always a separate event, even after a correction.
    var lane = 0
    var replacing = 0
    struct WordEnd {
        let letters: Int
        let time: CMTime
    }
    var wordEnds: [WordEnd] = []
    mutating func indexWords(_ input: AttributedString, offset: CMTime) {
        guard input.runs.count > 1 else { return }
        var count = 0
        for run in input.runs {
            count += input.characters[run.range].filter { $0.isLetter || $0.isNumber }.count
            if let span = run.audioTimeRange, count > 0 {
                wordEnds.append(WordEnd(letters:count,time:span.end + offset))
            }
        }
    }
}

// Speech can replace a word with a run of periods on finalization. Translation
// may also generate ellipses of its own. Keep single periods and decimal points.
enum CaptionGaps {
    private static let dots = try! NSRegularExpression(
        pattern:#"(?:[.．。·・…⋯](?:[\s\p{Cf}]*[.．。·・…⋯])+|[…⋯])"#)

    static func clean(_ text:String, previous:String? = nil, agreed:String = "") -> String {
        let gaps = dots.matches(in:text,range:NSRange(text.startIndex...,in:text))
        guard !gaps.isEmpty else { return text }
        var result = ""
        var start = text.startIndex
        for gap in gaps {
            guard let span = Range(gap.range,in:text) else { continue }
            result += text[start..<span.lowerBound]
            result = result.trimmingCharacters(in:.whitespacesAndNewlines)
            start = span.upperBound
            while start < text.endIndex && (text[start].isWhitespace || (result.isEmpty && ",、，:;".contains(text[start]))) {
                start = text.index(after:start)
            }
            guard start < text.endIndex else { break }
            let tail = text[start...]
            // The previous two hypotheses must agree on everything restored,
            // and the next words must match uniquely after that prefix.
            if let previous, !agreed.isEmpty, let first = tail.first, first.isLetter,
               let repaired = restore(before:result,tail:tail,previous:previous,agreed:agreed) {
                result = repaired
            } else if !result.isEmpty && !",.?!;:，。、？！)]”’".contains(text[start]) {
                result += " "
            }
        }
        result += text[start...]
        return result.trimmingCharacters(in:.whitespacesAndNewlines)
    }

    private static func restore(before:String, tail:Substring, previous:String, agreed:String) -> String? {
        guard agreed.hasPrefix(before) else { return nil }
        let rest = previous.dropFirst(before.count)
        let anchor = String(tail.prefix(10))
        guard anchor.filter({ $0.isLetter || $0.isNumber }).count >= 4,
              let match = rest.range(of:anchor,options:.caseInsensitive),
              rest[match.upperBound...].range(of:anchor,options:.caseInsensitive) == nil else { return nil }
        let prefix = String(previous[..<match.lowerBound])
        let words = prefix.trimmingCharacters(in:.whitespacesAndNewlines)
        guard words.count > before.count, words.count - before.count <= 48,
              agreed.hasPrefix(words) else { return nil }
        return prefix
    }
}

// Estimate an English clause's end only when Speech provides a single
// timestamp for the whole range. No transcript or audio is stored by the model.
struct CaptionTiming {
    // Frozen after the first 70 video segments. See docs/video-study.md.
    // Word share, vowel-group share, internal pauses, lead and tail (seconds).
    static let calibrated = [
        0.0704590105686037, 0.025500123202068722, 0.05876079278079897,
        0.1875927083451751, -0.13570649908578863
    ]
    var weights = calibrated

    struct Features: Codable {
        let base: Double
        let delta: [Double]
        let limit: Double

        func estimate(_ weights:[Double]) -> Double {
            let shift = zip(delta,weights).reduce(0) { $0 + $1.0 * $1.1 }
            return base + min(limit,max(-limit,shift))
        }
    }

    static func features(_ part:String, in text:String, seconds:Double) -> Features {
        func measure(_ input:String) -> (words:Double,syllables:Double,pauses:Double) {
            let words = input.split(whereSeparator:{ $0.isWhitespace })
            var syllables = 0.0
            for word in words {
                var count = 0, inVowel = false
                for letter in word {
                    let vowel = "aeiouyAEIOUY".contains(letter)
                    if vowel && !inVowel { count += 1 }
                    inVowel = vowel
                }
                syllables += Double(max(1,count))
            }
            var pauses = 0.0
            for c in input.dropLast() {
                if ".?!".contains(c) { pauses += 1 }
                if ",:;".contains(c) { pauses += 0.5 }
            }
            return (Double(words.count),syllables,pauses)
        }
        let a = measure(part), b = measure(text)
        let x = Double(part.count)/Double(max(1,text.count))
        let base = x * seconds
        let delta = [(a.words/max(1,b.words)-x)*seconds,
                     (a.syllables/max(1,b.syllables)-x)*seconds,
                     a.pauses - x*b.pauses,1-x,x]
        let limit = min(0.65,seconds*0.15,base*0.7,(seconds-base)*0.7)
        return Features(base:base,delta:delta,limit:max(0,limit))
    }
}

// Keep provisional text local. A final can be displayed immediately. In
// particular, some Japanese results extend a single range for many sentences.
// In that case require agreement across two hypotheses and following context.
struct SentenceGate {
    var timing = CaptionTiming()
    private(set) var estimates = 0
    private var previous: Heard?
    private var agreedStart = ""
    private var shown: [Heard] = []
    private var lastFinal: CMTime?

    mutating func accept(_ input: Heard) -> [Heard] {
        if let lastFinal, input.range.end <= lastFinal { return [] }
        var output: [Heard] = []
        if let old = previous, !continues(old,with:input) {
            // A non-overlapping turn, or a switch to a different recognizer,
            // can arrive without a final for the preceding speech.
            if input.range.start >= old.range.end || input.language != old.language && input.end > old.end,
               let rest = remainder(old), !Self.isAbandonedFiller(rest) {
                output.append(rest)
            }
            reset()
        }
        var candidate = input
        if input.final && shown.isEmpty { candidate.text = reconcileOpening(input.text) }
        candidate.text = CaptionGaps.clean(candidate.text,previous:previous?.text,agreed:agreedStart)
        if candidate.text != input.text { candidate.wordEnds = [] }
        if input.final {
            if let rest = remainder(candidate) { output += corrections(rest,source:candidate) }
            lastFinal = input.range.end
            reset()
            return output
        }
        guard !candidate.text.isEmpty else { return output }
        agreedStart = previous?.text.commonPrefix(with:candidate.text,options:.caseInsensitive) ?? ""
        defer { previous = candidate }
        guard let old = previous, let before = remainder(old), let current = remainder(candidate),
              let end = Self.boundary(in:current, agreeingWith:before) else { return output }
        let part = String(current.text[..<end]).trimmingCharacters(in:.whitespacesAndNewlines)
        let time = cut(part,in:current,source:candidate,limit:old.range.end)
        guard time > current.range.start, time < current.range.end else { return output }
        let piece = Heard(text:part,range:CMTimeRange(start:current.range.start,end:time),final:true,language:input.language)
        shown.append(piece)
        output.append(piece)
        return output
    }

    // Only applies when the recognizer abandons a partial at a turn
    // change. Keep real short replies and every explicitly finalized word.
    private static func isAbandonedFiller(_ row:Heard) -> Bool {
        guard row.language.hasPrefix("en") else { return false }
        let word = row.text.trimmingCharacters(in:.punctuationCharacters.union(.whitespacesAndNewlines))
        return ["uh","uhh","um","umm","erm"].contains(word.lowercased())
    }

    // Speech can trim several seconds of leading silence on the final
    // result. Keep already displayed pieces while their audio overlaps.
    // A new non-overlapping utterance may legitimately have the same words.
    private func continues(_ old:Heard, with input:Heard) -> Bool {
        guard old.language == input.language else { return false }
        if old.range.start == input.range.start { return true }
        guard let first = shown.first, let last = shown.last,
              input.range.start < old.range.end, input.range.end > old.range.start else { return false }
        if Self.after(first.text,in:input.text[...]) != nil { return true }
        guard input.range.start < last.range.end else { return false }
        if input.range.end >= old.range.end { return true }
        // Both edges can contract when a provisional word is corrected.
        // Require substantial coverage so a trailing fragment stays separate.
        let overlap = CMTimeRangeGetIntersection(old.range,otherRange:input.range)
        return input.final && overlap.duration.seconds >= 0.5 * old.range.duration.seconds
    }

    private mutating func reset() {
        shown.removeAll(keepingCapacity:true)
        agreedStart = ""
        previous = nil
    }

    private mutating func cut(_ part:String, in rest:Heard, source:Heard, limit:CMTime) -> CMTime {
        if !source.wordEnds.isEmpty {
            let count = source.text.count - rest.text.count + part.count
            let letters = source.text.prefix(count).filter { $0.isLetter || $0.isNumber }.count
            if let time = source.wordEnds.first(where:{ $0.letters == letters })?.time,
               time > rest.range.start && time < rest.range.end { return time }
        }
        // Volatile results often have just one timestamp for the entire range.
        var fraction = Double(part.count) / Double(rest.text.count)
        let seconds = rest.range.duration.seconds
        if rest.language.hasPrefix("en"), seconds.isFinite, seconds > 0.5 {
            let features = CaptionTiming.features(part,in:rest.text,seconds:seconds)
            fraction = features.estimate(timing.weights) / seconds
            estimates += 1
        }
        return CMTimeMinimum(limit,rest.range.start + CMTimeMultiplyByFloat64(rest.range.duration,multiplier:fraction))
    }

    // At language switches Speech can replace a stable opening with stray
    // punctuation (e.g. "Hello, the weather" becomes "..., the weather").
    // Rejoin only at a matching phrase. A normal final always takes priority.
    private func reconcileOpening(_ final:String) -> String {
        guard let old = previous?.text, let first = final.first, ".,…".contains(first),
              agreedStart.count >= 4 else { return final }
        for i in final.indices.dropFirst().prefix(11) where final[i].isLetter &&
            final[final.index(before:i)].isWhitespace {
            let tail = final[i...]
            let anchor = String(tail.prefix(10))
            guard anchor.count == 10, let match = old.range(of:anchor,options:.caseInsensitive) else { continue }
            let opening = old[..<match.lowerBound].trimmingCharacters(in:.whitespacesAndNewlines)
            if opening.isEmpty && agreedStart.count >= 10 { return String(tail) }
            if let last = opening.last, ",.!?".contains(last), agreedStart.hasPrefix(opening) {
                return opening + " " + tail
            }
        }
        return final
    }

    // Compare actual text before removing anything. Ignore cosmetic punctuation
    // and casing, but keep internal word boundaries, decimals and signs.
    private static func after(_ piece:String, in text:Substring) -> Substring? {
        let stops = ".!?。！？"
        func separator(_ c:Character) -> Bool { c.isWhitespace || ".,!?;:。！？、，；：".contains(c) }
        func numericSeparator(_ suffix:Substring) -> Character? {
            guard let c = suffix.first, ".,:".contains(c), suffix.dropFirst().first?.isNumber == true else { return nil }
            return c
        }
        var tail = text
        for token in piece.split(whereSeparator:separator) {
            tail = tail.drop(while:separator)
            guard let match = tail.range(of:String(token),options:[.anchored,.caseInsensitive]) else { return nil }
            tail = tail[match.upperBound...]
            if let next = tail.first, !separator(next) { return nil } // can → cannot
            if token.last?.isNumber == true,
               numericSeparator(piece[token.endIndex...]) != numericSeparator(tail) { return nil }
        }
        let gap = tail.prefix(while:separator)
        let rest = tail[gap.endIndex...]
        // A period can be retracted when a sentence is extended ("We can."
        // → "We can not approve it."). Revise the whole sentence in that case.
        if !rest.isEmpty, let last = piece.last, stops.contains(last),
           !gap.contains(where:{ stops.contains($0) }) { return nil }
        return rest
    }

    private func remainder(_ value:Heard) -> Heard? {
        guard !value.text.isEmpty else { return nil }
        var start = value.range.start
        var text = value.text[...]
        var matched = 0
        for piece in shown {
            guard let tail = Self.after(piece.text,in:text) else { break }
            text = tail
            start = CMTimeMaximum(value.range.start,piece.range.end)
            matched += 1
        }
        let replacing = shown.count - matched
        guard replacing == 0 || value.final else { return nil }
        if replacing > 0 && (text.isEmpty || start >= value.range.end) {
            // A shorter final may have removed an entire trailing sentence.
            return Heard(text:value.text,range:value.range,final:true,language:value.language,replacing:shown.count)
        }
        guard value.range.end > start, text.contains(where:{ $0.isLetter || $0.isNumber }) else { return nil }
        return Heard(text:String(text),range:CMTimeRange(start:start,end:value.range.end),
                     final:true,language:value.language,replacing:replacing)
    }

    // Retranslate the changed part in place. When there is a separate next
    // sentence, send it through normal speaker selection with its own range.
    private mutating func corrections(_ rest:Heard, source:Heard) -> [Heard] {
        guard rest.replacing > 0 else { return [rest] }
        let tokenizer = NLTokenizer(unit:.sentence)
        tokenizer.setLanguage(NLLanguage(rawValue:String(rest.language.prefix(2))))
        func spans(_ text:String) -> [Range<String.Index>] {
            tokenizer.string = text
            return tokenizer.tokens(for:text.startIndex..<text.endIndex)
        }
        let old = shown.suffix(rest.replacing)
        let count = old.reduce(0) { $0 + spans($1.text).count }
        let ranges = spans(rest.text)
        guard count > 0, ranges.count > count else { return [rest] }
        let index = ranges[count].lowerBound
        let part = String(rest.text[..<index]).trimmingCharacters(in:.whitespacesAndNewlines)
        let time = cut(part,in:rest,source:source,limit:rest.range.end)
        guard time > rest.range.start && time < rest.range.end else { return [rest] }
        return [
            Heard(text:part,range:CMTimeRange(start:rest.range.start,end:time),
                  final:true,language:rest.language,replacing:rest.replacing),
            Heard(text:String(rest.text[index...]),range:CMTimeRange(start:time,end:rest.range.end),
                  final:true,language:rest.language)
        ]
    }

    private static func boundary(in current:Heard, agreeingWith previous:Heard) -> String.Index? {
        let text = current.text
        let common = text.commonPrefix(with:previous.text,options:.caseInsensitive)
        guard !common.isEmpty else { return nil }
        let tokenizer = NLTokenizer(unit:.sentence)
        tokenizer.setLanguage(NLLanguage(rawValue:String(current.language.prefix(2))))
        tokenizer.string = text
        // Never commit a lone trailing period. It may become a comma in
        // the next hypothesis. Use sentence boundaries, not decimal points.
        for span in tokenizer.tokens(for:text.startIndex..<text.endIndex).dropLast().reversed() {
            let part = text[..<span.upperBound].trimmingCharacters(in:.whitespacesAndNewlines)
            if common.count >= part.count, let last = part.last, ".!?。！？".contains(last),
               text[span.upperBound...].contains(where:{ $0.isLetter || $0.isNumber }) {
                return span.upperBound
            }
        }
        // A long, stable clause can stand on its own earlier than a short
        // introductory phrase. Keep two words of context for either case.
        let duration = current.range.duration.seconds
        guard previous.range.duration.seconds >= 2.5, duration >= 3.5,
              common.count >= 14, let last = text.last, !".!?。！？".contains(last) else { return nil }
        // Prefer a stable clause, keeping at least two words of lookahead
        // for long, unpunctuated speech. Never split a word or a number.
        let words = NLTokenizer(unit:.word)
        words.setLanguage(NLLanguage(rawValue:String(current.language.prefix(2))))
        words.string = text
        let tokens = words.tokens(for:text.startIndex..<text.endIndex)
        guard tokens.count >= 6 else { return nil }
        var clause: String.Index?, fallback: String.Index?
        let stable = common.count
        for i in 3..<(tokens.count-2) {
            let end = tokens[i].upperBound
            let length = text.distance(from:text.startIndex,to:end)
            guard length <= stable else { break }
            let gap = text[end..<tokens[i+1].lowerBound]
            if length < stable { fallback = end }
            guard gap.contains(where:{ ",;:、，；：".contains($0) }) else { continue }
            if i >= 9 || (duration >= 5.5 && previous.range.duration.seconds >= 4.5) {
                clause = end
            }
        }
        return clause ?? (duration >= 6.5 ? fallback : nil)
    }
}

// One instance per microphone session. Speech can finalize a range both at
// a detected pause and on its own. Only a previously unheard suffix may pass.
struct MicTranscript {
    private var through = -Double.infinity

    mutating func accept(_ input: AttributedString, range: CMTimeRange) -> String? {
        let start = range.start.seconds, end = range.end.seconds
        guard start.isFinite, end.isFinite, end > start, end > through else { return nil }
        let boundary = through
        through = end
        var text = String(input.characters)
        if start < boundary - 0.05 {
            // Word timestamps disambiguate a cumulative final from a new turn.
            guard let first = input.runs.first(where: { run in
                guard let span = run.audioTimeRange else { return false }
                return span.start.seconds + span.duration.seconds/2 >= boundary
            }) else { return nil }
            text = String(input.characters[first.range.lowerBound...])
        }
        text = text.trimmingCharacters(in:.whitespacesAndNewlines)
        // ko_KR can also transcribe English from the meeting speakers. Don't
        // translate that audio straight back to the call. Keep mixed Korean
        // ("Meet 링크 보내 주세요") and numeric replies.
        let korean = text.unicodeScalars.contains {
            (0xAC00...0xD7A3).contains($0.value) || (0x1100...0x11FF).contains($0.value) ||
            (0x3130...0x318F).contains($0.value)
        }
        guard korean || !text.contains(where: \.isLetter) else { return nil }
        // Disjoint audio may intentionally repeat a phrase. Echo suppression
        // happens in MicGate against actual playback, before transcription.
        return text.contains(where:{ $0.isLetter || $0.isNumber }) ? text : nil
    }
}

// Speech emits a burst of character-by-character revisions. Keep the newest
// text for each range and preserve final results, including on slow translation.
@MainActor final class SpeechBatches {
    let replies = BriefReplies()
    let stream = AsyncThrowingStream<[Heard], Error>.makeStream()
    private var readers: [Task<Void,Never>] = []
    private var pending: [Heard] = []
    private var timer: Task<Void,Never>?
    private var bilingual = false
    func listen(_ module:SpeechTranscriber, language:String, microphone:Bool) {
        readers.append(Task {
            do {
                try await read(module,language:language,microphone:microphone,offset:.zero)
                flush()
                stream.continuation.finish()
            } catch { stream.continuation.finish(throwing:error) }
        })
    }

    // Keep each lane's timing, pending translation and finalization separate.
    // A batch always contains hypotheses from exactly one input lane.
    func receivePair(_ feeds:[Feed], locale:Locale, language:String, bilingual:Bool) {
        precondition(feeds.count == 2)
        var live = feeds.count
        for (index,input) in feeds.enumerated() {
            let child = SpeechBatches()
            child.receive(input,locale:locale,language:language,bilingual:bilingual)
            readers.append(Task {
                defer { child.stop() }
                do {
                    for try await batch in child.stream.stream {
                        try Task.checkCancellation()
                        let tagged = batch.map { row in
                            var item = row
                            item.lane = index
                            return item
                        }
                        stream.continuation.yield(tagged)
                    }
                    live -= 1
                    if live == 0 { stream.continuation.finish() }
                } catch { stream.continuation.finish(throwing:error) }
            })
        }
    }

    func receive(_ feed:Feed, locale:Locale, language:String, bilingual:Bool) {
        self.bilingual = bilingual
        let turns = feed.captionTurns(bilingual:bilingual)
        readers.append(Task {
            do {
                for await turn in turns {
                    try Task.checkCancellation()
                    async let first: Void = recognize(turn.primary.stream,locale:locale,language:language,offset:turn.start)
                    if let other = turn.alternate {
                        try await recognize(other.stream,locale:Locale(identifier:"ja_JP"),language:"ja",offset:turn.start)
                    }
                    try await first
                    // No further revisions can arrive from either lane.
                    flush()
                }
                stream.continuation.finish()
            } catch { stream.continuation.finish(throwing:error) }
        })
    }

    // Closing one input is different from repeatedly forcing the same
    // analyzer to finalize, which can turn later English words into dots.
    private func recognize(_ audio:AsyncStream<AnalyzerInput>, locale:Locale, language:String, offset:CMTime) async throws {
        let module = SpeechTranscriber(locale:locale,preset:.timeIndexedProgressiveTranscription)
        let analyzer = SpeechAnalyzer(modules:[module])
        let reader = Task { try await read(module,language:language,microphone:false,offset:offset) }
        do {
            _ = try await analyzer.analyzeSequence(audio)
            try Task.checkCancellation()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await reader.value
        } catch {
            reader.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private func read(_ module:SpeechTranscriber, language:String, microphone:Bool, offset:CMTime) async throws {
        var micTranscript = MicTranscript()
        for try await r in module.results {
            try Task.checkCancellation()
            let text: String
            if microphone {
                guard r.isFinal, let fresh = micTranscript.accept(r.text,range:r.range),
                      replies.allows(fresh,range:r.range) else { continue }
                text = fresh
            } else {
                text = String(r.text.characters).trimmingCharacters(in:.whitespacesAndNewlines)
            }
            if text.isEmpty { continue }
            let range = CMTimeRange(start:r.range.start + offset,duration:r.range.duration)
            var value = Heard(text:text,range:range,final:r.isFinal,language:language)
            if microphone { stream.continuation.yield([value]); continue }
            value.indexWords(r.text,offset:offset)
            pending.removeAll { $0.language == language && !$0.final && $0.range.start == value.range.start }
            pending.append(value)
            if r.isFinal && !bilingual { flush(); continue }
            if timer == nil {
                timer = Task {
                    do { try await Task.sleep(for:.milliseconds(75)) } catch { return }
                    flush()
                }
            }
        }
    }
    private func flush() {
        timer?.cancel()
        timer = nil
        if !pending.isEmpty { stream.continuation.yield(pending); pending.removeAll() }
    }
    func stop() {
        for reader in readers { reader.cancel() }
        timer?.cancel()
        stream.continuation.finish()
    }
}

struct LanguageRouter {
    private var previous: [String:Heard] = [:]
    private var selected: String?
    private var skip = ""
    private var lastEnd = -1.0
    private var lastText = ""
    private var lastFinal = false
    private var lastStart = -1.0

    mutating func route(_ batch:[Heard], hint:String?) -> [Heard] {
        guard let end = batch.map(\.end).max() else { return [] }
        let japanese = batch.last(where: { $0.language == "ja" })
        let sample = String((japanese?.text ?? "").suffix(12))
        let japaneseLetters = sample.unicodeScalars.filter { (0x3040...0x30ff).contains($0.value) || (0x4e00...0x9fff).contains($0.value) }.count
        // A brief katakana rendering of English can arrive first. It must
        // not lock out the English final if the language model abstains.
        let english = batch.last(where: { $0.language == "en" })
        let provisionalJapanese = !lastFinal && selected == "ja" &&
            english?.range.start.seconds == lastStart
        let clearEnglish = provisionalJapanese && english?.final == true &&
            (english?.text.split(whereSeparator:{ !$0.isLetter }).count ?? 0) >= 4 &&
            lastText.unicodeScalars.contains { (65...90).contains($0.value) || (97...122).contains($0.value) }
        let guessed = japaneseLetters >= 2 ? "ja" : (sample.isEmpty && !clearEnglish ? selected ?? "en" : "en")
        // Whisper can mistake a trailing English syllable for Japanese.
        // Require a Japanese token before moving the caption to that lane.
        let language = (hint == "ja" && japaneseLetters == 0) ? (selected ?? guessed) : (hint ?? guessed)
        defer { for value in batch { previous[value.language] = value } }
        var result = [Heard]()
        for var value in batch where value.language == language {
            let switching = selected != language
            let sameStart = value.range.start.seconds == lastStart
            let sameRange = !switching && sameStart
            // Both recognizers can report the same open interval in different
            // batches. A language correction must keep that interval's start.
            let correcting = switching && sameStart && !lastFinal &&
                (hint == language || (hint == nil && value.final && language == guessed))
            if selected == nil && hint == "ja" && japanese == nil && !value.final { continue }
            // Speech can move the end back more than 450 ms when it splits a
            // partial into two sentences. Keep the first sentence's final,
            // but never reopen an already closed interval.
            if sameRange && lastFinal { continue }
            if value.end < lastEnd - 0.45 && !((sameRange || correcting) && value.final) { continue }
            if switching {
                if !correcting && selected != nil && (value.end <= lastEnd + 0.12 || value.end < end - 0.5) { continue }
                skip = ""
                // Trim only speech covered by the previous lane. A tentative
                // result extending into the new turn can include its opening.
                if !correcting, selected != nil, let old = previous[language], !old.final,
                   old.range.start == value.range.start, old.end <= lastEnd + 0.12,
                   old.range.start.seconds < lastEnd {
                    var prefix = value.text.commonPrefix(with:old.text)
                    let next = value.text.dropFirst(prefix.count).first
                    if language == "en", next?.isLetter == true {
                        while prefix.last?.isLetter == true { prefix.removeLast() }
                    }
                    skip = prefix
                }
                if !correcting, language == "ja", selected != nil,
                   let start = value.text.unicodeScalars.firstIndex(where: { (0x3040...0x30ff).contains($0.value) || (0x4e00...0x9fff).contains($0.value) }) {
                    let prefix = String(value.text[..<start])
                    if prefix.count > skip.count { skip = prefix }
                }
            } else if value.range.start.seconds != lastStart { skip = "" }
            if !skip.isEmpty && value.text.hasPrefix(skip) {
                value.wordEnds = []
                value.text = String(value.text.dropFirst(skip.count)).trimmingCharacters(in:.whitespacesAndNewlines)
            }
            if value.text.isEmpty { continue }
            if sameRange && lastText == value.text && !value.final { continue }
            selected = language
            lastText = value.text
            lastEnd = value.end
            lastFinal = value.final
            lastStart = value.range.start.seconds
            result.append(value)
        }
        return result
    }
}

// Japanese recognition may keep an entire conversation in one provisional
// range. Translate only the last two sentences that can actually be displayed.
struct JapaneseTail {
    private var previous = ""
    mutating func crop(_ input: String) -> (text:String, rolled:Bool) {
        let punctuation = "。！？!?"
        let parts = input.split(omittingEmptySubsequences:true,whereSeparator:{ punctuation.contains($0) })
        guard parts.count > 2 else { previous = ""; return (input,false) }
        let start = parts[parts.count-2].startIndex
        let prefix = String(input[..<start])
        let rolled = prefix != previous
        previous = prefix
        return (String(input[start...]).trimmingCharacters(in:.whitespacesAndNewlines),rolled)
    }
}
