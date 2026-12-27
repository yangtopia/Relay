import AVFoundation
import Accelerate
import Speech

// Measured in audio time, independent of tap size. A pause asks Speech to
// finalize the audio already received. Only its final text goes to the mic.
struct MicPause {
    static let pauseLength = 0.46
    private let threshold: Double
    init(threshold: Double = MicPause.pauseLength) { self.threshold = threshold }
    private(set) var quiet = 0.0
    private var speech = 0.0
    private var floor: Float = 0.001
    private var peak: Float = 0

    mutating func boundary(rms: Float, duration: Double, completed: Bool = false) -> Bool {
        // A fan or open office may never reach absolute silence. Track the
        // noise floor slowly, and allow a larger drop after a loud syllable.
        let dt = Float(duration)
        peak = max(rms,peak * exp(-dt/2))
        floor += min(1,dt * (rms < floor ? 6 : 0.35)) * (min(rms,0.012)-floor)
        if rms > max(0.0035,floor * 1.9,min(0.025,peak * 0.15)) {
            speech += duration
            quiet = 0
            return false
        }
        quiet += duration
        let early = completed && speech >= 0.82 && quiet >= 0.26
        guard early || quiet >= threshold else { return false }
        let finalize = speech >= 0.10
        speech = 0
        return finalize
    }
    mutating func boundary(_ pcm: AVAudioPCMBuffer, completed:Bool = false) -> Bool {
        var rms: Float = 0
        let count = vDSP_Length(pcm.frameLength)
        if let channel = pcm.int16ChannelData?[0] {
            var sum = 0.0
            for sample in UnsafeBufferPointer(start:channel,count:Int(count)) {
                let amplitude = Double(sample)
                sum += amplitude * amplitude
            }
            rms = Float(sqrt(sum/Double(count))) / 32768
        } else if let channel = pcm.floatChannelData?[0] {
            vDSP_rmsqv(channel,1,&rms,count)
        } else { return false }
        return boundary(rms:rms,duration:Double(count)/pcm.format.sampleRate,completed:completed)
    }
}

// Owned by the serial mic worker, never called on a capture or UI queue.
// Both neural decisions are advisory. No model may bypass the language,
// echo or minimum-speech checks, or extend the previous maximum pause.
final class TurnDetector {
    private var model: AudioModel?
    private var pending = Data()
    private var first = true
    private var tracker = MicPause()
    private(set) var predictions = 0
    private(set) var advanced = 0
    private(set) var frames = 0
    private(set) var completion:Float = -1
    var quiet: Double { tracker.quiet }
    var available:Bool { model != nil }

    init(enabled:Bool = true) {
        guard enabled else { return }
        let detector = AudioModel()
        do {
            try detector.start("Turns")
            model = detector
        } catch { detector.stop() }
    }
    deinit { model?.stop() }

    private func score(_ pcm: AVAudioPCMBuffer) -> Bool {
        guard let model, let samples = pcm.int16ChannelData?[0],
              pcm.format.sampleRate == 16000, pcm.format.channelCount == 1 else { return false }
        pending.append(Data(bytes:samples,count:Int(pcm.frameLength)*2))
        // Bound IPC frequency even with a 5 ms audio device.
        guard pending.count >= 1024 else { return false }
        defer { pending.removeAll(keepingCapacity:true) }
        do {
            try model.send(pending)
            let data = try model.read(8,timeout:first ? 2000 : 250)
            first = false
            frames += 1
            let scores = data.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
            if completion < 0 && scores[1] >= 0 { predictions += 1 }
            completion = scores[1]
            return scores[0] < 0.25 && completion >= 0.85 && completion <= 1
        } catch {
            model.stop()
            self.model = nil
            return false
        }
    }

    func boundary(_ pcm: AVAudioPCMBuffer) -> Bool {
        let end = tracker.boundary(pcm,completed:score(pcm))
        if end && quiet < MicPause.pauseLength { advanced += 1 }
        return end
    }
}

// One syllable rarely carries enough information for language ID. Tag only
// uncertain, isolated turns before yielding their audio. Use the same clock
// as Speech to keep the extra check off unrelated, confidently Korean text.
final class BriefReplies: @unchecked Sendable {
    private let lock = NSLock()
    private var uncertain: [Double] = []
    private static let replies: Set<String> = [
        "네","예","넵","응","어","아","음","아니","아뇨","아니요","아니에요","맞아","맞아요","맞습니다",
        "그렇죠","그럼","그럼요","그래","그래요","좋아","좋아요","알아","알았어","알겠어","알겠어요",
        "괜찮아","괜찮아요","잠깐","잠시만","잠시만요","감사해요","고마워","고마워요","안녕","뭐","뭐요",
        "왜","왜요","언제","어디","누구","진짜","정말","확인","됐어","됐어요","다시","저요","저도"
    ]
    func mark(at time: Double) {
        lock.withLock {
            uncertain.removeAll { $0 < time - 30 }
            uncertain.append(time)
        }
    }
    func allows(_ text:String, range:CMTimeRange) -> Bool {
        let review = lock.withLock {
            uncertain.contains { $0 >= range.start.seconds && $0 < range.end.seconds }
        }
        guard review else { return true }
        let key = text.filter { $0.isLetter || $0.isNumber }
        return Self.replies.contains(key) || (!key.isEmpty && key.allSatisfy(\.isNumber))
    }
}

// The mic tap never waits for inference. Only this worker can forward mic
// audio to Speech, and only in capture order. Rejected audio is replaced
// with equal-duration silence so Apple's word timestamps stay on the mic clock.
final class MicrophoneFilter {
    let reference = PlaybackReference()
    let raw = AsyncStream<AVAudioPCMBuffer>.makeStream(bufferingPolicy:.bufferingNewest(256))
    private var worker: Task<Void,Never>?

    func start(format: AVAudioFormat, analyzer: SpeechAnalyzer, replies: BriefReplies,
               output: AsyncStream<AnalyzerInput>.Continuation, failed: @escaping (Error) -> Void) async throws {
        guard format.sampleRate == 16000, format.channelCount == 1, format.commonFormat == .pcmFormatInt16 else {
            throw Problem("마이크 언어 판별에 필요한 오디오 형식을 사용할 수 없어요.")
        }
        let detector = LanguageID()
        do {
            try await detector.start()
            _ = try await detector.detect(Data(count:25600),microphone:true)
            try Task.checkCancellation()
        } catch {
            await detector.stop()
            throw error
        }
        let stream = raw.stream
        worker = Task.detached { [reference] in
            do {
                var gate = MicGate(detector:detector,format:format,output:output,reference:reference,replies:replies)
                for await pcm in stream {
                    try Task.checkCancellation()
                    if let end = try await gate.append(pcm) {
                        // Speech may need the next buffer to finalize this range.
                        Task { try? await analyzer.finalize(through:end) }
                    }
                }
                try Task.checkCancellation()
                try await gate.finish()
            } catch {
                if !Task.isCancelled { failed(error) }
            }
            output.finish()
            await detector.stop()
        }
    }
    func cancel() {
        worker?.cancel()
        raw.continuation.finish()
    }
    func finish() async {
        raw.continuation.finish()
        await worker?.value
    }
}

struct MicGate {
    let detector: LanguageID
    let format: AVAudioFormat
    let output: AsyncStream<AnalyzerInput>.Continuation
    private let reference: PlaybackReference
    private let replies: BriefReplies
    private let pause = TurnDetector()
    private var samples = Data()
    private var leadingBytes: Int?
    private var preceding: Bool?
    private var accepted = false
    private var frames: Int64 = 0
    private let bytesPerSecond = 32000

    init(detector: LanguageID, format: AVAudioFormat, output: AsyncStream<AnalyzerInput>.Continuation, reference: PlaybackReference, replies: BriefReplies) {
        self.replies = replies
        self.reference = reference
        self.detector = detector
        self.format = format
        self.output = output
    }

    mutating func append(_ pcm: AVAudioPCMBuffer) async throws -> CMTime? {
        guard let channel = pcm.int16ChannelData?[0] else { throw Problem("마이크 오디오를 읽을 수 없어요.") }
        let end = pause.boundary(pcm)
        if pause.quiet == 0 && leadingBytes == nil { leadingBytes = samples.count }
        samples.append(UnsafeRawBufferPointer(start:channel,count:Int(pcm.frameLength)*2).bindMemory(to:UInt8.self))
        if leadingBytes == nil {
            // Retain the onset of quiet consonants, without passing low-level
            // speaker audio through to the recognizer during idle periods.
            if samples.count >= bytesPerSecond/4 {
                try emit(count:samples.count - bytesPerSecond/10,allow:false)
            }
            return nil
        }
        if end || pause.quiet >= MicPause.pauseLength {
            // Give Speech trailing context beyond the requested endpoint
            // immediately, including when there is no further microphone input.
            // Preserve at least 60 ms of quiet consonants on an early end.
            let quietBytes = 2 * Int(max(0,pause.quiet-0.06) * 16000)
            let tail = min(samples.count,bytesPerSecond * 3/10,quietBytes)
            if end { try await decide(trailingSilence:tail) }
            else { try emit(count:samples.count,allow:false) }
            let finalize = end && accepted
            leadingBytes = nil
            preceding = nil
            accepted = false
            return finalize ? CMTime(value:frames - Int64(tail/2),timescale:16000) : nil
        }
        // Bound the wait on continuous speech and recheck the next segment
        // independently. Avoid splitting during the pause at a sentence end.
        if samples.count >= 2 * bytesPerSecond && pause.quiet == 0 {
            try await decide()
        }
        return nil
    }

    mutating func finish() async throws {
        if leadingBytes != nil { try await decide() }
        else { try emit(count:samples.count,allow:false) }
    }

    private mutating func decide(trailingSilence:Int = 0) async throws {
        guard !samples.isEmpty else { return }
        let span = Double(samples.count - (leadingBytes ?? 0))/Double(bytesPerSecond) - pause.quiet
        let allow: Bool
        if reference.matches(samples) {
            allow = false
        } else if let preceding, span < 0.75 {
            // A final syllable cut by the streaming boundary belongs to the
            // previous block. Never carry this decision over a real pause.
            allow = preceding
        } else {
            let block = Data(samples.prefix(96000))
            let language = try await detector.detect(block,microphone:true)
            if language == "ko" {
                allow = true
            } else if span < 0.8, let leadingBytes {
                // Short replies such as "네" and "예" are especially sensitive
                // to silence padding. Compare a trailing and a centered window.
                let voiced = max(0,Int(span * 16000)) * 2
                let trailing = block.dropFirst(leadingBytes).prefix(voiced + 5120)
                let first = try await detector.detect(Data(trailing),microphone:true)
                if first == "ko" { allow = true }
                else if span >= 0.30 && language == "en" && first == "en" { allow = false }
                else {
                    let centered = block.dropFirst(max(0,leadingBytes - 2560)).prefix(voiced + 5120)
                    let second = try await detector.detect(Data(centered),microphone:true)
                    if second == "ko" { allow = true }
                    else if span <= 0.70 && (span < 0.30 || first != "en") && preceding == nil {
                        let start = Double(frames)/16000 + Double(leadingBytes)/Double(bytesPerSecond)
                        replies.mark(at:start + span/2)
                        allow = true
                    } else { allow = false }
                }
            } else { allow = false }
        }
        try Task.checkCancellation()
        try emit(count:samples.count - trailingSilence,allow:allow)
        try emit(count:trailingSilence,allow:false)
        leadingBytes = 0
        preceding = allow
        accepted = accepted || allow
    }

    private mutating func emit(count:Int,allow:Bool) throws {
        guard count > 0 else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:UInt32(count/2)),
              let channel = buffer.int16ChannelData?[0] else { throw Problem("마이크 오디오를 처리할 수 없어요.") }
        buffer.frameLength = buffer.frameCapacity
        if allow { samples.copyBytes(to:UnsafeMutableRawBufferPointer(start:channel,count:count),from:samples.startIndex..<(samples.startIndex+count)) }
        else { memset(channel,0,count) }
        samples.removeFirst(count)
        frames += Int64(buffer.frameLength)
        output.yield(AnalyzerInput(buffer:buffer))
    }
}

// A short history of the outgoing voice, shared by the player and mic worker.
// Store only 10 ms energy measurements, never the playback samples. Matching
// both the voice envelope and its high frequencies distinguishes the same
// sound after speaker gain, room coloration and an unknown call delay.
final class PlaybackReference: @unchecked Sendable {
    private let lock = NSLock()
    private var history = Envelope()
    private var updated = ContinuousClock.now

    private struct Envelope {
        var level: [Float] = []
        var treble: [Float] = []
        mutating func append(_ audio:UnsafeBufferPointer<Float>,rate:Double) {
            guard let base = audio.baseAddress, rate >= 8000 else { return }
            var diff = [Float](repeating:0,count:Int(ceil(rate/100)))
            for i in 0..<Int(Double(audio.count)*100/rate) {
                let offset = Int(Double(i)*rate/100)
                let n = vDSP_Length(Int(Double(i+1)*rate/100) - offset)
                let frame = base + offset
                var rms: Float = 0, high: Float = 0
                vDSP_rmsqv(frame,1,&rms,n)
                vDSP_vsub(frame,1,frame+1,1,&diff,1,n-1)
                vDSP_rmsqv(diff,1,&high,n-1)
                level.append(sqrt(rms))
                treble.append(sqrt(high))
            }
        }
    }

    func append(_ pcm:AVAudioPCMBuffer) {
        guard let channel = pcm.floatChannelData?[0] else { return }
        append(UnsafeBufferPointer(start:channel,count:Int(pcm.frameLength)),rate:pcm.format.sampleRate)
    }
    // Both synthesis paths emit a fixed PCM16 mono WAV header.
    func appendPCM16Wave(_ wav:Data,rate:Double) {
        guard wav.count > 44 else { return }
        wav.withUnsafeBytes { bytes in
            let samples = UnsafeRawBufferPointer(rebasing:bytes[44...]).bindMemory(to:Int16.self)
            let floats = vDSP.divide(vDSP.integerToFloatingPoint(Array(samples),floatingPointType:Float.self),32768)
            floats.withUnsafeBufferPointer { append($0,rate:rate) }
        }
    }
    private func append(_ samples:UnsafeBufferPointer<Float>,rate:Double) {
        var next = Envelope()
        next.append(samples,rate:rate)
        lock.withLock {
            if updated.duration(to:.now) > .seconds(20) { history = Envelope() }
            updated = .now
            history.level += next.level
            history.treble += next.treble
            let excess = max(0,history.level.count-2000)
            history.level.removeFirst(excess)
            history.treble.removeFirst(excess)
        }
    }

    func matches(_ pcm:Data) -> Bool {
        guard let reference = lock.withLock({ !history.level.isEmpty && updated.duration(to:.now) <= .seconds(20) ? history : nil }) else { return false }
        let audio = pcm.withUnsafeBytes { vDSP.integerToFloatingPoint(Array($0.bindMemory(to:Int16.self)),floatingPointType:Float.self) }
        var input = Envelope()
        audio.withUnsafeBufferPointer { input.append($0,rate:16000) }
        guard let peak = input.level.max(), peak > 0,
              let first = input.level.firstIndex(where:{ $0 > peak * 0.25 }),
              let last = input.level.lastIndex(where:{ $0 > peak * 0.25 }),
              last-first >= 18, last-first < reference.level.count else { return false }
        let range = first...last
        let levels = correlations(Array(input.level[range]),in:reference.level)
        let threshold: Float = range.count < 45 ? 0.90 : 0.79
        guard levels.contains(where:{ $0 > threshold }) else { return false }
        let highs = correlations(Array(input.treble[range]),in:reference.treble)
        return zip(levels,highs).contains { $0 > threshold && $1 > threshold-0.09 }
    }

    // Normalized cross-correlation over all possible playback offsets.
    private func correlations(_ query:[Float],in signal:[Float]) -> [Float] {
        let n = query.count
        var mean: Float = 0, deviation: Float = 0
        var normalized = [Float](repeating:0,count:n)
        vDSP_normalize(query,1,&normalized,1,&mean,&deviation,vDSP_Length(n))
        guard deviation > 0 else { return [] }
        var result = [Float](repeating:0,count:signal.count-n+1)
        var sum: Double = 0, squares: Double = 0
        signal.withUnsafeBufferPointer { buffer in
            for i in signal.indices {
                let x = Double(signal[i])
                sum += x
                squares += x*x
                if i >= n {
                    let y = Double(signal[i-n])
                    sum -= y
                    squares -= y*y
                }
                let start = i-n+1
                guard start >= 0 else { continue }
                let scale = Double(n)*squares - sum*sum
                guard scale > 1e-12 else { continue }
                var dot: Float = 0
                vDSP_dotpr(buffer.baseAddress!+start,1,normalized,1,&dot,vDSP_Length(n))
                result[start] = dot/Float(sqrt(scale))
            }
        }
        return result
    }
}
