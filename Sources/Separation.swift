import AVFoundation
import Accelerate
import Speech

// Each call consumes up to 2.5 seconds and looks back 0.5 seconds.
// Projecting each estimate onto the input removes the model's arbitrary
// gain and polarity. Match the overlapping 0.5 s before emitting any PCM.
actor SpeechSeparator {
    static let hop = 40_000
    static let context = 8_000
    static let window = hop + context
    private let model = AudioModel()
    private var prefix = [Int16](repeating:0,count:context)
    private var last: [[Float]]?
    private var running = false
    private var verifier: AudioModel?

    struct Output: Sendable {
        let first:[Int16]
        let second:[Int16]
        let overlap:Bool
    }
    func start(coreML:Bool = false) throws {
        try model.start("Separate",arguments:coreML ? ["--coreml"] : [])
        let bytes = try model.read(4,timeout:4500)
        guard bytes.withUnsafeBytes({ $0.loadUnaligned(as:Float.self) }) == 1 else {
            throw Problem("음성 분리 모델을 시작할 수 없어요.")
        }
        running = true
    }
    func stop() {
        model.stop()
        verifier?.stop()
        verifier = nil
        running = false
        last = nil
        prefix = [Int16](repeating:0,count:Self.context)
    }
    private static func energy(_ x:[Float]) -> Float { vDSP.dot(x,x) }
    private static func similarity(_ x:[Float],_ y:[Float]) -> Float {
        let product = energy(x)*energy(y)
        return product > 1e-10 ? vDSP.dot(x,y)/sqrt(product) : 0
    }
    private static func decoded(_ source:[Float],mix:[Float]) -> [Float] {
        let power = energy(source)
        guard power.isFinite, power > 1e-12 else { return [Float](repeating:0,count:mix.count) }
        return vDSP.multiply(vDSP.dot(source,mix)/power,source)
    }
    private static func audibleTogether(_ x:[Float],_ y:[Float],start:Int,end:Int) -> Bool {
        let a = Array(x[start..<end]), b = Array(y[start..<end])
        let ea = energy(a), eb = energy(b)
        guard min(ea,eb) > 0.086*max(ea,eb), min(ea,eb) > Float(end-start)*0.000006,
              abs(similarity(a,b)) < 0.20 else { return false }
        // Require more than one transient and reject two successive solo
        // speakers that the network assigned to different output streams.
        var count = 0, coactivity:Float = 0
        for i in stride(from:0,to:a.count,by:320) where i+320 <= a.count {
            let range = i..<(i+320)
            let left = vDSP.dot(a[range],a[range]), right = vDSP.dot(b[range],b[range])
            coactivity += sqrt(left*right)
            if min(left,right) > max(0.0016,0.025*max(left,right)) { count += 1 }
        }
        // A nearly alternating pair with identical waveform detail is often
        // a single source split into syllables or a delayed room reflection.
        if coactivity < 0.27*sqrt(ea*eb) && abs(similarity(a,b)) > 0.08 { return false }
        return count >= 12
    }
    // The same person can leak into both neural estimates. Compare two
    // ephemeral CAM++ embeddings, without updating the meeting's speaker IDs.
    private func distinct(_ a:[Int16], _ b:[Int16]) -> Bool {
        do {
            if verifier == nil {
                let worker = AudioModel()
                try worker.start("SpeakerID")
                verifier = worker
            }
            guard let verifier else { return false }
            func signature(_ pcm:[Int16]) throws -> [Float] {
                try verifier.send(pcm.withUnsafeBytes { Data($0) })
                let count = try verifier.read(4,timeout:1500).withUnsafeBytes {
                    Int($0.loadUnaligned(as:UInt32.self))
                }
                guard (1...4096).contains(count) else { throw Problem("화자 특징을 확인할 수 없어요.") }
                return try verifier.read(count*4,timeout:500).withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
            }
            let left = try signature(a), right = try signature(b)
            return left.count == right.count && Self.similarity(left,right) < 0.51
        } catch {
            verifier?.stop()
            verifier = nil
            return false
        }
    }
    private static func pcm(_ x:[Float]) -> [Int16] {
        let scaled = vDSP.multiply(Float(32767),vDSP.clip(x,to:-1...1))
        return vDSP.floatingPointToInteger(scaled,integerType:Int16.self,rounding:.towardNearestInteger)
    }
    func separate(_ audio:[Int16]) throws -> Output {
        guard running, !audio.isEmpty, audio.count <= Self.hop else { throw Problem("음성 분리 입력을 확인하세요.") }
        let pad = Self.hop-audio.count
        let full = prefix + audio + [Int16](repeating:0,count:pad)
        prefix = Array((prefix+audio).suffix(Self.context))
        let mix = vDSP.divide(vDSP.integerToFloatingPoint(full,floatingPointType:Float.self),32768)
        let n = Self.context, end = n+audio.count
        let silent = [Int16](repeating:0,count:audio.count)
        if vDSP.maximumMagnitude(mix) < 0.001 {
            last = nil
            return Output(first:audio,second:silent,overlap:false)
        }
        try Task.checkCancellation()
        try model.send(full.withUnsafeBytes { Data($0) })
        let bytes = try model.read(Self.window*8,timeout:2200)
        try Task.checkCancellation()
        let y = bytes.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        var a = Self.decoded(Array(y.prefix(Self.window)),mix:mix)
        var b = Self.decoded(Array(y.suffix(Self.window)),mix:mix)
        // Default to the dominant voice on the first lane after a gap.
        var swap = Self.energy(Array(a[n..<end])) < Self.energy(Array(b[n..<end]))
        if let last {
            let u = Array(a.prefix(n)), v = Array(b.prefix(n))
            let same = Self.similarity(last[0],u)+Self.similarity(last[1],v)
            let flipped = Self.similarity(last[0],v)+Self.similarity(last[1],u)
            if max(same,flipped)>0.48 && abs(same-flipped)>0.22 { swap = flipped>same }
        }
        if swap { Swift.swap(&a,&b) }
        if Self.audibleTogether(a,b,start:n,end:end) {
            let left = Self.pcm(Array(a[n..<end])), right = Self.pcm(Array(b[n..<end]))
            if distinct(left,right) {
                last = [Array(a[end-n..<end]),Array(b[end-n..<end])]
                return Output(first:left,second:right,overlap:true)
            }
        }
        let primary = Self.energy(Array(a[n..<end])) >= Self.energy(Array(b[n..<end]))
        // Keep single talk bit-exact, including uncertain splits.
        let tail = Array(mix[end-n..<end])
        let zeros = [Float](repeating:0,count:n)
        last = primary ? [tail,zeros] : [zeros,tail]
        return Output(first:primary ? audio : silent,second:primary ? silent : audio,overlap:false)
    }
}

// A single producer maintains the shared sample clock. The two downstream
// analyzers always receive the same number of samples, including quiet slots.
struct SeparatedCapture: Sendable {
    let inputs:[Feed]
    let model = SpeechSeparator()
    init(format:AVAudioFormat,failed:@escaping (Error)->Void) throws {
        guard format.commonFormat == .pcmFormatInt16, format.channelCount == 1,
              format.sampleRate == 16000 else { throw Problem("이 언어는 동시 발화 분리를 지원하지 않아요.") }
        inputs = (0..<2).map { _ in
            let input = Feed(format,failed:failed)
            input.languageWindow = LanguageWindow()
            return input
        }
    }
    func start(_ source:Feed,coreML:Bool = false) async throws -> Task<Void,Never> {
        do { try await model.start(coreML:coreML) }
        catch {
            await model.stop()
            throw Problem("음성 분리 모델을 불러올 수 없어요. 동시 발화 분리를 끄고 다시 시도하세요.")
        }
        return Task.detached(priority:.userInitiated) {
            var waiting = [Int16]()
            func emit(_ data:[Int16]) async throws {
                let pair = try await model.separate(data)
                try Task.checkCancellation()
                try inputs[0].acceptSeparated(pair.first)
                try inputs[1].acceptSeparated(pair.second)
            }
            do {
                for await input in source.pipe.stream {
                    try Task.checkCancellation()
                    let pcm = input.buffer
                    guard let ptr = pcm.int16ChannelData?[0] else { throw Problem("잘못된 오디오 형식입니다.") }
                    waiting.append(contentsOf:UnsafeBufferPointer(start:ptr,count:Int(pcm.frameLength)))
                    while waiting.count >= SpeechSeparator.hop {
                        try await emit(Array(waiting.prefix(SpeechSeparator.hop)))
                        waiting.removeFirst(SpeechSeparator.hop)
                    }
                }
                try Task.checkCancellation()
                if !waiting.isEmpty { try await emit(waiting) }
            } catch {
                if !Task.isCancelled { source.failed(error) }
            }
            for input in inputs { input.finishCaptions() }
            await model.stop()
        }
    }
}
