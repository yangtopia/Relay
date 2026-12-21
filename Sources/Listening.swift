import Foundation
import AVFoundation
import Speech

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
    private var remaining = 0
    func listen(_ module:SpeechTranscriber, language:String, microphone:Bool = false) {
        remaining += 1
        readers.append(Task {
            do {
                var micTranscript = MicTranscript()
                for try await r in module.results {
                    if Task.isCancelled { return }
                    let text: String
                    if microphone {
                        guard r.isFinal, let fresh = micTranscript.accept(r.text,range:r.range),
                              replies.allows(fresh,range:r.range) else { continue }
                        text = fresh
                    } else {
                        text = String(r.text.characters).trimmingCharacters(in:.whitespacesAndNewlines)
                    }
                    if text.isEmpty { continue }
                    let value = Heard(text:text,range:r.range,final:r.isFinal,language:language)
                    if microphone { stream.continuation.yield([value]); continue }
                    pending.removeAll { $0.language == language && !$0.final && $0.range.start == value.range.start }
                    pending.append(value)
                    if timer == nil {
                        timer = Task {
                            do { try await Task.sleep(for:.milliseconds(75)) } catch { return }
                            flush()
                        }
                    }
                }
                remaining -= 1
                if remaining == 0 { flush(); stream.continuation.finish() }
            } catch { stream.continuation.finish(throwing:error) }
        })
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
