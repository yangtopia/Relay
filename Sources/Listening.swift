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
private final class AudioModel {
    private let task = Process()
    private let input = Pipe(), output = Pipe()
    func start(_ name:String) throws {
        let bundle = Bundle.main.bundleURL
        let kit = bundle.pathExtension == "app" ? bundle.appendingPathComponent("Contents")
            : URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("VoiceKit")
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
    func send(_ data:Data) throws {
        guard !data.isEmpty, data.count <= 96000, data.count.isMultiple(of:2) else {
            throw Problem("분석할 음성 구간이 올바르지 않아요.")
        }
        var n = UInt32(data.count/2).littleEndian
        var packet = withUnsafeBytes(of:&n) { Data($0) }
        packet.append(data)
        try input.fileHandleForWriting.write(contentsOf:packet)
    }
    func read(_ count:Int) throws -> Data {
        var bytes = Data()
        while bytes.count < count {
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
    }
    private let model = AudioModel()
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
        let vector:[Float]
        do {
            guard let match = try features(audio) else { return nil }
            vector = match
        } catch {
            // Face-based captions must still work if the optional helper fails.
            stop()
            return nil
        }
        let ranked = groups.indices.map { i -> (Int,Float) in
            let score = zip(groups[i].center,vector).reduce(Float.zero) { $0 + $1.0 * $1.1 }
            return (i,score)
        }.sorted { $0.1 > $1.1 }
        let prior = lastSpeaker
        let elapsed = end-lastEnd
        lastEnd = end
        lastFace = face
        lastSpeaker = nil
        if let (best,score) = ranked.first {
            let sameFace = face != nil && groups[best].face == face
            let otherFace = face != nil && groups[best].face != nil && !sameFace
            let margin = score - (ranked.dropFirst().first?.1 ?? -1)
            let threshold: Float = sameFace ? 0.37 : (otherFace ? 0.62 : 0.51)
            if score >= threshold && (sameFace || margin >= 0.045) {
                if score >= 0.58 && end-lastUpdate > 0.9 && duration >= 1.1 {
                    let average = zip(groups[best].center,vector).map { 0.8*$0.0 + 0.2*$0.1 }
                    if let center = unit(average) { groups[best].center = center }
                    lastUpdate = end
                }
                if let face { groups[best].face = face }
                lastSpeaker = best+1
                return lastSpeaker
            }
            if !otherFace, score >= 0.37, prior == best+1, elapsed <= 0.55 { lastSpeaker = prior; return prior }
            // Avoid inventing a new speaker for every ambiguous short turn.
            if score > (otherFace ? 0.56 : 0.46) || (sameFace && score > 0.23) { return nil }
        }
        guard duration >= (final ? 0.85 : 1.0), groups.count < 32 else { return nil }
        groups.append(Group(center:vector,face:face))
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

// Keep provisional text local. A final can be displayed immediately. In
// particular, some Japanese results extend a single range for many sentences.
// In that case require agreement across two hypotheses and following context.
struct SentenceGate {
    private var previous: Heard?
    private var agreedStart = ""
    private var committed = ""
    private var through: CMTime?
    private var lastFinal: CMTime?

    mutating func accept(_ input: Heard) -> [Heard] {
        if let lastFinal, input.range.end <= lastFinal { return [] }
        var output: [Heard] = []
        if let old = previous, old.language != input.language || old.range.start != input.range.start {
            // A non-overlapping turn, or a switch to a different recognizer,
            // can arrive without a final for the preceding speech.
            if input.range.start >= old.range.end || input.language != old.language && input.end > old.end,
               let rest = remainder(old) {
                output.append(rest)
            }
            reset()
        }
        var candidate = input
        if input.final && committed.isEmpty { candidate.text = reconcileOpening(input.text) }
        candidate.text = CaptionGaps.clean(candidate.text,previous:previous?.text,agreed:agreedStart)
        if input.final {
            if let rest = remainder(candidate) { output.append(rest) }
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
        // Partial speech results have only a whole-range timestamp. Estimate
        // the cut inside that range rather than assigning a later face to it.
        let fraction = Double(part.count) / Double(current.text.count)
        let time = CMTimeMinimum(old.range.end,current.range.start + CMTimeMultiplyByFloat64(current.range.duration,multiplier:fraction))
        guard time > current.range.start else { return output }
        committed += Self.key(part)
        through = time
        output.append(Heard(text:part,range:CMTimeRange(start:current.range.start,end:time),final:true,language:input.language))
        return output
    }

    private mutating func reset() {
        through = nil
        committed = ""
        agreedStart = ""
        previous = nil
    }

    private static func key(_ text:String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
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

    private func remainder(_ value:Heard) -> Heard? {
        let start = through ?? value.range.start
        guard value.range.end > start else { return nil }
        var text = value.text[...]
        if !committed.isEmpty {
            // Punctuation, casing and spacing often change at finalization.
            // Re-anchor on the last words if an earlier word was revised.
            let normalized = Self.key(value.text)
            var skip = committed.count
            if !normalized.hasPrefix(committed) {
                let anchor = String(committed.suffix(8))
                if let match = normalized.prefix(skip + 12).range(of:anchor,options:.backwards) {
                    skip = normalized.distance(from:normalized.startIndex,to:match.upperBound)
                } else if !value.final { return nil }
            }
            while let c = text.first, skip > 0 {
                if c.isNumber || c.isLetter { skip -= 1 }
                text = text.dropFirst()
            }
            text = text.drop { $0.isWhitespace || ".,!?;:。！？、，".contains($0) }
        }
        guard text.contains(where:{ $0.isLetter || $0.isNumber }) else { return nil }
        return Heard(text:String(text),range:CMTimeRange(start:start,end:value.range.end),final:true,language:value.language)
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

// Anchor expiry to the original audio timestamps, even when synthesis is busy.
// Only complete, substantial phrases are compared, never partial/fuzzy matches.
struct RecentPhrases {
    private var recent: [(key:String,end:Double)] = []

    mutating func accept(_ text: String, ending end: Double, minimum: Int) -> Bool {
        let key = text.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !key.isEmpty else { return false }
        recent.removeAll { end - $0.end > 6 }
        if key.count >= minimum {
            guard !recent.contains(where:{ $0.key == key }) else { return false }
            recent.append((key,end))
        }
        return true
    }
}

// One instance per microphone session. Speech can finalize a range both at
// a detected pause and on its own. Only a previously unheard suffix may pass.
struct MicTranscript {
    private var through = -Double.infinity
    private var recent = RecentPhrases()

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
        // An echo can have entirely new timestamps. Don't suppress ordinary
        // repeated acknowledgements or extend the window on a rejected copy.
        return recent.accept(text,ending:end,minimum:7) ? text : nil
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
        let module = SpeechTranscriber(locale:locale,preset:.progressiveTranscription)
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
            let value = Heard(text:text,range:range,final:r.isFinal,language:language)
            if microphone { stream.continuation.yield([value]); continue }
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
        guard let end = batch.map(\.end).max(), end > lastEnd-0.45 else { return [] }
        let japanese = batch.last(where: { $0.language == "ja" })
        let sample = String((japanese?.text ?? "").suffix(12))
        let japaneseLetters = sample.unicodeScalars.filter { (0x3040...0x30ff).contains($0.value) || (0x4e00...0x9fff).contains($0.value) }.count
        let guessed = japaneseLetters >= 2 ? "ja" : (sample.isEmpty ? selected ?? "en" : "en")
        // Whisper can mistake a trailing English syllable for Japanese.
        // Require a Japanese token before moving the caption to that lane.
        let language = (hint == "ja" && japaneseLetters == 0) ? (selected ?? guessed) : (hint ?? guessed)
        defer { for value in batch { previous[value.language] = value } }
        var result = [Heard]()
        for var value in batch where value.language == language {
            if value.end < lastEnd - 0.45 { continue }
            let switching = selected != language
            if switching {
                if selected != nil && (value.end <= lastEnd + 0.12 || value.end < end - 0.5) { continue }
                skip = ""
                if let old = previous[language], old.range.start == value.range.start, !old.final {
                    skip = String(zip(old.text,value.text).prefix(while: { $0 == $1 }).map { $0.0 })
                }
                if language == "ja", selected != nil,
                   let start = value.text.unicodeScalars.firstIndex(where: { (0x3040...0x30ff).contains($0.value) || (0x4e00...0x9fff).contains($0.value) }) {
                    let prefix = String(value.text[..<start])
                    if prefix.count > skip.count { skip = prefix }
                }
            } else if value.range.start.seconds != lastStart { skip = "" }
            if !skip.isEmpty && value.text.hasPrefix(skip) {
                value.text = String(value.text.dropFirst(skip.count)).trimmingCharacters(in:.whitespacesAndNewlines)
            }
            if value.text.isEmpty { continue }
            if !switching && lastText == value.text && lastStart == value.range.start.seconds && (lastFinal || !value.final) { continue }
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
