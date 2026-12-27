import AppKit
import AVFoundation
import ScreenCaptureKit
import Speech

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// One continuous capture clock, independent speech recognition per utterance.
// The next segment buffers audio while the previous one finishes decoding.
struct CaptionTurn: Sendable {
    static let pauseLength = 0.36
    typealias Lane = (stream:AsyncStream<AnalyzerInput>,continuation:AsyncStream<AnalyzerInput>.Continuation)
    let start: CMTime
    let primary: Lane
    let alternate: Lane?
    init(start:CMTime,bilingual:Bool) {
        self.start = start
        primary = AsyncStream.makeStream(bufferingPolicy:.bufferingNewest(256))
        alternate = bilingual ? AsyncStream.makeStream(bufferingPolicy:.bufferingNewest(256)) : nil
    }
    func finish() {
        primary.continuation.finish()
        alternate?.continuation.finish()
    }
}

// Both sources use a single serial queue per stream, preserving resampler state.
final class Feed: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "relay.audio")
    let pipe = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(256))
    var languageWindow: LanguageWindow?
    private var turns: AsyncStream<CaptionTurn>.Continuation?
    private var bilingual = false
    private var current: CaptionTurn?
    private var captionFrames: Int64 = 0
    private var captionPause: MicPause?

    // Configure before capture starts. Changes during capture run on the
    // audio queue, so no samples go to two turns or fall between turns.
    func captionTurns(bilingual:Bool) -> AsyncStream<CaptionTurn> {
        self.bilingual = bilingual
        let stream = AsyncStream<CaptionTurn>.makeStream(bufferingPolicy:.bufferingNewest(8))
        turns = stream.continuation
        return stream.stream
    }
    func captionPauses(enabled:Bool) {
        queue.async { self.captionPause = enabled ? MicPause(threshold:CaptionTurn.pauseLength) : nil }
    }
    func finishCaptions() {
        queue.async {
            self.current?.finish()
            self.current = nil
            self.turns?.finish()
            self.turns = nil
        }
    }
    func acceptSeparated(_ samples:[Int16]) throws {
        try queue.sync {
            for offset in stride(from:0,to:samples.count,by:1280) {
                let length = min(samples.count-offset,1280)
                guard let pcm = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:UInt32(length)),
                      let ptr = pcm.int16ChannelData?[0] else { throw Problem("분리된 음성을 처리할 수 없어요.") }
                pcm.frameLength = pcm.frameCapacity
                samples.withUnsafeBufferPointer { ptr.update(from:$0.baseAddress!+offset,count:length) }
                languageWindow?.append(pcm)
                pushCaption(pcm)
            }
        }
    }
    private func pushCaption(_ buffer: AVAudioPCMBuffer) {
        guard let turns else {
            pipe.continuation.yield(AnalyzerInput(buffer:buffer))
            return
        }
        if current == nil {
            let start = CMTime(value:captionFrames,timescale:CMTimeScale(format.sampleRate))
            let turn = CaptionTurn(start:start,bilingual:bilingual)
            current = turn
            turns.yield(turn)
        }
        let input = AnalyzerInput(buffer:buffer)
        current?.primary.continuation.yield(input)
        current?.alternate?.continuation.yield(input)
        captionFrames += Int64(buffer.frameLength)
        if captionPause?.boundary(buffer) == true {
            current?.finish()
            current = nil
        }
    }
    private(set) var microphone: MicrophoneFilter?
    func startMicrophone(_ analyzer: SpeechAnalyzer, replies: BriefReplies) async throws {
        let filter = MicrophoneFilter()
        try await filter.start(format:format,analyzer:analyzer,replies:replies,output:pipe.continuation,failed:failed)
        microphone = filter
    }
    let format: AVAudioFormat
    private var faces: FaceFeed?
    private var audioStart: Double?
    func setFaces(_ output: FaceFeed?) {
        queue.async { self.faces = output }
    }
    var converter: AVAudioConverter?
    let failed: (Error) -> Void
    init(_ format: AVAudioFormat, failed: @escaping (Error) -> Void) {
        self.format = format
        self.failed = failed
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { failed(error) }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sample.isValid, let desc = sample.formatDescription,
              let fmt = AVAudioFormat(cmAudioFormatDescription: desc) as AVAudioFormat?,
              let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: UInt32(sample.numSamples)) else { return }
        pcm.frameLength = pcm.frameCapacity
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples), into: pcm.mutableAudioBufferList)
        guard status == noErr else { failed(Problem("오디오 복사 실패 (\(status))")); return }
        let timestamp = sample.presentationTimeStamp.seconds
        // The recognizer's clock starts once, even when video is added later.
        if audioStart == nil && timestamp.isFinite { audioStart = timestamp }
        if let audioStart { faces?.audio(pcm,timestamp:timestamp,start:audioStart) }
        push(pcm)
    }
    func push(_ pcm: AVAudioPCMBuffer) {
        if converter?.inputFormat != pcm.format {
            converter = AVAudioConverter(from: pcm.format, to: format)
            converter?.primeMethod = .none
        }
        let n = Double(pcm.frameLength) * format.sampleRate / pcm.format.sampleRate
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(n.rounded(.up)) + 32)
        else { failed(Problem("오디오 형식을 변환할 수 없어요.")); return }
        var sent = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            if sent { flag.pointee = .noDataNow; return nil }
            sent = true
            flag.pointee = .haveData
            return pcm
        }
        if status == .error { failed(error ?? Problem("오디오 변환 실패") as NSError); return }
        if output.frameLength > 0 {
            if let microphone {
                microphone.raw.continuation.yield(output)
                return
            }
            languageWindow?.append(output)
            pushCaption(output)
        }
    }
}

// A configuration change can stop the input unit after start() has succeeded.
// Keep the recognizer and translator alive while the hardware settles.
@MainActor protocol MicDriver: AnyObject {
    var running: Bool { get }
    func start(buffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
               changed: @escaping @Sendable () -> Void) throws
    func stop()
}

@MainActor private final class EngineMicDriver: MicDriver {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var tapped = false
    var running: Bool { engine.isRunning }

    func start(buffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
               changed: @escaping @Sendable () -> Void) throws {
        observer = NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,
                                                          object:engine,queue:nil) { _ in changed() }
        let node = engine.inputNode
        let hardware = node.inputFormat(forBus:0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw Problem("마이크를 연결하세요.") }
        // Follow the negotiated hardware format. A Bluetooth headset can
        // change both its sample rate and channel count while opening.
        node.installTap(onBus:0,bufferSize:2048,format:nil) { @Sendable pcm, _ in
            guard pcm.frameLength > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat:pcm.format,frameCapacity:pcm.frameLength) else { return }
            copy.frameLength = pcm.frameLength
            let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for (i,src) in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList).enumerated() {
                memcpy(dst[i].mData!,src.mData!,Int(src.mDataByteSize))
            }
            buffer(copy)
        }
        tapped = true
        try engine.start()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.stop()
        if tapped { engine.inputNode.removeTap(onBus:0) }
        tapped = false
    }
}

// One tap per connection. Queue the owned PCM copies in capture order,
// independently of UI work. Invalidate old callbacks before replacing a tap.
private final class MicTap: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var last: ContinuousClock.Instant?
    var lastBuffer: ContinuousClock.Instant? { lock.withLock { last } }
    func invalidate() { lock.withLock { active = false } }

    func deliver(_ pcm:AVAudioPCMBuffer, feed:Feed, ready:@escaping @Sendable () -> Void) {
        guard pcm.frameLength > 0 else { return }
        // The driver transfers an independent copy to this serial queue.
        struct Sample: @unchecked Sendable { let pcm: AVAudioPCMBuffer }
        feed.queue.async { [self, sample = Sample(pcm:pcm)] in
            let initial: Bool? = lock.withLock {
                guard active else { return nil }
                let first = last == nil
                last = .now
                return first
            }
            guard let initial else { return }
            feed.push(sample.pcm)
            if initial { ready() }
        }
    }
}

@MainActor final class MicConnection {
    enum State: String {
        case connecting = "마이크 연결 중…"
        case reconnecting = "마이크 재연결 중…"
        case listening = "한국어 듣는 중"
    }
    private let feed: Feed
    private let report: (State) -> Void
    private let makeDriver: @MainActor () -> MicDriver
    private let input: () -> AudioObjectID
    private let validate: (AudioObjectID) throws -> Void
    private var driver: MicDriver?
    private var device: AudioObjectID = 0
    private var generation = 0
    private var monitor: Task<Void,Never>?
    private var opened = ContinuousClock.now
    private var first: ContinuousClock.Instant?
    private var tap: MicTap?
    private var retries = 0
    private static let delays = [250,500,1000,1800]

    init(feed:Feed, report:@escaping (State) -> Void,
         makeDriver:@escaping @MainActor () -> MicDriver = { EngineMicDriver() },
         input:@escaping () -> AudioObjectID = { Devices.inputID },
         validate:@escaping (AudioObjectID) throws -> Void = { id in
             guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {
                 throw Problem("시스템 설정의 개인정보 보호 및 보안에서 마이크를 허용하세요.")
             }
             guard !Devices.string(id,kAudioObjectPropertyName).contains("BlackHole") else {
                 throw Problem("시스템 입력을 실제 마이크로 변경하세요.")
             }
         }) {
        self.feed = feed
        self.report = report
        self.makeDriver = makeDriver
        self.input = input
        self.validate = validate
    }

    func start() {
        report(.connecting)
        connect()
    }

    private func connect() {
        let id = input()
        if id != device { driver = nil }
        device = id
        guard device != 0 else { retry(); return }
        do { try validate(device) } catch { stop(); feed.failed(error); return }
        let driver = self.driver ?? makeDriver()
        self.driver = driver
        let ticket = generation
        let tap = MicTap()
        self.tap = tap
        let ready: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.receivedFirstBuffer(ticket:ticket) }
        }
        do {
            try driver.start(buffer:{ [feed] pcm in
                tap.deliver(pcm,feed:feed,ready:ready)
            },changed:{ [weak self] in
                // Never tear down the engine on its own notification queue.
                Task { @MainActor in self?.check(ticket:ticket) }
            })
        } catch { retry(); return }
        opened = .now
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
                guard let self, ticket == self.generation else { return }
                self.check(ticket:ticket)
            }
        }
    }

    private func receivedFirstBuffer(ticket:Int) {
        guard ticket == generation else { return }
        guard driver?.running == true, input() == device else { retry(); return }
        first = .now
        report(.listening)
    }

    private func check(ticket:Int) {
        guard ticket == generation else { return }
        let now = ContinuousClock.now
        let last = tap?.lastBuffer
        // Watch for missing buffers, never for silence. Benign notifications
        // during a working stream must not interrupt speech.
        guard driver?.running == true, input() == device,
              (last ?? opened).duration(to:now) < (last == nil ? .seconds(2) : .seconds(1)) else {
            retry()
            return
        }
        if let first, first.duration(to:now) >= .seconds(3) { retries = 0 }
    }

    private func disconnect() {
        generation += 1
        monitor?.cancel()
        monitor = nil
        tap?.invalidate()
        tap = nil
        driver?.stop()
        first = nil
    }

    private func retry() {
        disconnect()
        guard retries < Self.delays.count else {
            driver = nil
            feed.failed(Problem("마이크 입력이 끊겼어요. 입력 장치를 확인한 뒤 송신을 다시 켜 주세요."))
            return
        }
        // Reuse the engine once while the headset is still in call mode.
        // A device switch or a persistent failure needs a fresh audio graph.
        if retries > 0 { driver = nil }
        feed.queue.async { [feed] in feed.converter = nil }
        report(.reconnecting)
        let ticket = generation, delay = Self.delays[retries]
        retries += 1
        monitor = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
            guard let self, ticket == self.generation else { return }
            self.connect()
        }
    }

    func stop() {
        disconnect()
        driver = nil
    }
}

@MainActor final class Capture {
    private var micConnection: MicConnection?
    var micStatus: ((MicConnection.State) -> Void)?
    var stream: SCStream?
    var feed: Feed?
    private var display: SCDisplay?
    private var faces: FaceFeed?
    var displayID: CGDirectDisplayID? { display?.displayID }
    private func configuration(_ display: SCDisplay, video: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        config.width = 16
        config.height = 16
        config.minimumFrameInterval = CMTime(value:1,timescale:1)
        if video {
            let scale = min(1, 1280.0 / Double(max(display.width,display.height)))
            config.width = max(2,Int(Double(display.width) * scale) / 2 * 2)
            config.height = max(2,Int(Double(display.height) * scale) / 2 * 2)
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.minimumFrameInterval = CMTime(value:1,timescale:15)
            config.showsCursor = false
            config.queueDepth = 3
        }
        return config
    }
    private func addFaces(_ output: FaceFeed, to stream: SCStream) throws {
        try stream.addStreamOutput(output,type:.screen,sampleHandlerQueue:output.queue)
        faces = output
        feed?.setFaces(output)
    }
    // Only change the screen output. Keep the audio stream and both speech
    // analyzers alive so switching modes doesn't interrupt a sentence.
    func changeFaces(_ output: FaceFeed?) async throws {
        guard let stream, let display else { return }
        if let faces {
            faces.callback = nil
            feed?.setFaces(nil)
            try stream.removeStreamOutput(faces,type:.screen)
            self.faces = nil
        }
        try await stream.updateConfiguration(configuration(display,video:output != nil))
        guard stream === self.stream else { return }
        if let output { try addFaces(output,to:stream) }
    }
    func start(_ feed: Feed, mic: Bool, faces: FaceFeed? = nil) async throws {
        self.feed = feed
        if mic {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Problem("시스템 설정의 개인정보 보호 및 보안에서 마이크를 허용하세요.") }
            try Task.checkCancellation()
            let connection = MicConnection(feed:feed,report:micStatus ?? { _ in })
            micConnection = connection
            connection.start()
        } else {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            let selected = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            let number = selected?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
            guard let display = content.displays.first(where: { $0.displayID == number }) ?? content.displays.first else { throw Problem("화면을 찾을 수 없어요.") }
            self.display = display
            let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let config = configuration(display,video:faces != nil)
            let stream = SCStream(filter: filter, configuration: config, delegate: feed)
            self.stream = stream
            try stream.addStreamOutput(feed, type: .audio, sampleHandlerQueue: feed.queue)
            if let faces { try addFaces(faces,to:stream) }
            try await stream.startCapture()
        }
    }
    func stop() {
        faces?.callback = nil
        faces = nil
        feed?.setFaces(nil)
        micConnection?.stop()
        micConnection = nil
        micStatus = nil
        feed?.microphone?.cancel()
        feed?.finishCaptions()
        feed?.pipe.continuation.finish()
        if let stream { Task { try? await stream.stopCapture() } }
        stream = nil
        display = nil
        feed = nil
    }
}

enum Devices {
    static func property<T>(_ id: AudioObjectID, _ key: AudioObjectPropertySelector, _ initial: T) -> T {
        var addr = AudioObjectPropertyAddress(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size = UInt32(MemoryLayout<T>.size)
        var result = initial
        let status = withUnsafeMutableBytes(of: &result) {
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0.baseAddress!)
        }
        return status == 0 ? result : initial
    }
    static func string(_ id: UInt32, _ key: UInt32) -> String {
        property(id, key, nil as Unmanaged<CFString>?)?.takeRetainedValue() as String? ?? ""
    }
    static var outputIsLoop: Bool {
        let id = property(1, kAudioHardwarePropertyDefaultOutputDevice, UInt32(0))
        return string(id, kAudioObjectPropertyName).contains("BlackHole")
    }
    static var inputID: AudioObjectID {
        property(1, kAudioHardwarePropertyDefaultInputDevice, UInt32(0))
    }
    static var loopID: AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(1, &addr, 0, nil, &size) == 0 else { return nil }
        var ids = [UInt32](repeating: 0, count: Int(size)/4)
        guard !ids.isEmpty, AudioObjectGetPropertyData(1, &addr, 0, nil, &size, &ids) == 0 else { return nil }
        return ids.first(where: { string($0,kAudioObjectPropertyName) == "BlackHole 2ch" })
    }
    static var loop: String? {
        guard let id = loopID else { return nil }
        let uid = string(id,kAudioDevicePropertyDeviceUID)
        return uid.isEmpty ? nil : uid
    }
}

// The single recognition consumer prepares at most one sentence ahead. It
// cannot read the third until the second has taken the playback slot.
@MainActor final class SpeechPipeline {
    private var playback: Task<Void,Error>?
    private var preparing = false
    private var stopped = false
    var onBusy: ((Bool) -> Void)?
    var onFailure: ((Error) -> Void)?

    func submit<Sound>(prepare: () async throws -> Sound,
                       play: @escaping @MainActor (Sound) async throws -> Void) async throws {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        precondition(!preparing, "SpeechPipeline requires a single producer")
        preparing = true
        defer { preparing = false }
        onBusy?(true)
        let next = try await prepare()
        try await playback?.value
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        playback = Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                try await play(next)
                if self?.preparing == false && !Task.isCancelled { self?.onBusy?(false) }
            } catch {
                // Report a lost output device even if no next batch arrives.
                if !Task.isCancelled {
                    self?.stopped = true
                    self?.onFailure?(error)
                }
                throw error
            }
        }
    }

    func finish() async throws { try await playback?.value }

    func stop() {
        stopped = true
        playback?.cancel()
        playback = nil
        onFailure = nil
        onBusy = nil
    }
}

@MainActor final class Voice {
    var player: AVAudioPlayer?
    private var synthesizer: AVSpeechSynthesizer?
    var reference: PlaybackReference?
    let pipeline = SpeechPipeline()
    func stop() {
        pipeline.stop()
        synthesizer?.stopSpeaking(at:.immediate)
        synthesizer = nil
        player?.stop()
        player = nil
    }

    func render(_ text: String, language: String = "en") async throws -> AVAudioPlayer {
        let settings = UserDefaults.standard
        let choice = EnglishVoice(rawValue:settings.integer(forKey:"englishVoice")) ?? .heart
        let rate = min(1.2, max(0.85, settings.object(forKey:"englishRate") as? Double ?? 1.04))
        let wav: Data
        if language == "ja" || choice == .samantha {
            wav = try await systemVoice(text,japanese:language == "ja",rate:rate)
        } else {
            wav = try await Kokoro.shared.render(text,voice:choice,speed:rate)
        }
        try Task.checkCancellation()
        return try AVAudioPlayer(data:wav)
    }

    // Render to memory. Never let the synthesizer select a playback device.
    private func systemVoice(_ text:String, japanese:Bool, rate:Double) async throws -> Data {
        let line = AVSpeechUtterance(string:text)
        let id = japanese ? "com.apple.voice.compact.ja-JP.Kyoko" : "com.apple.voice.compact.en-US.Samantha"
        guard let voice = AVSpeechSynthesisVoice(identifier:id) else {
            throw Problem(japanese ? "macOS에서 Kyoko 음성을 설치해 주세요." : "macOS에서 Samantha 음성을 설치해 주세요.")
        }
        line.voice = voice
        line.rate = AVSpeechUtteranceDefaultSpeechRate * Float(rate)
        let engine = AVSpeechSynthesizer()
        synthesizer = engine
        defer {
            engine.stopSpeaking(at:.immediate)
            if synthesizer === engine { synthesizer = nil }
        }
        let stream = AsyncThrowingStream<(Int,[Float]),Error>.makeStream()
        engine.write(line) { @Sendable buffer in
            guard let audio = buffer as? AVAudioPCMBuffer, audio.frameLength > 0 else {
                stream.continuation.finish()
                return
            }
            guard audio.format.channelCount == 1, let samples = audio.floatChannelData?[0] else {
                stream.continuation.finish(throwing:Problem("지원하지 않는 시스템 음성 형식입니다."))
                return
            }
            // AVSpeechSynthesizer reuses its buffer after the callback.
            stream.continuation.yield((Int(audio.format.sampleRate),Array(UnsafeBufferPointer(start:samples,count:Int(audio.frameLength)))))
        }
        var hz = 0
        var samples = [Int16]()
        for try await (frequency, values) in stream.stream {
            try Task.checkCancellation()
            guard hz == 0 || hz == frequency else { throw Problem("시스템 음성의 샘플링 속도가 바뀌었습니다.") }
            hz = frequency
            samples.append(contentsOf:values.map { Int16(clamping:Int(($0 * 32767).rounded())) })
        }
        try Task.checkCancellation()
        guard hz > 0, !samples.isEmpty else { throw Problem("시스템 음성을 생성하지 못했어요.") }
        let bytes = samples.count * 2
        var wav = Data("RIFF".utf8)
        func number(_ value:Int, _ width:Int = 4) {
            withUnsafeBytes(of:UInt32(value).littleEndian) { wav.append(contentsOf:$0.prefix(width)) }
        }
        number(bytes + 36)
        wav.append(contentsOf:"WAVEfmt ".utf8)
        number(16); number(1,2); number(1,2); number(hz); number(hz*2); number(2,2); number(16,2)
        wav.append(contentsOf:"data".utf8)
        number(bytes)
        samples.withUnsafeBytes { wav.append(contentsOf:$0) }
        return wav
    }

    func send(_ text:String, language:String = "en") async throws {
        try Task.checkCancellation()
        let sound = try await render(text,language:language)
        try await play(sound)
    }

    func play(_ sound: AVAudioPlayer) async throws {
        try Task.checkCancellation()
        guard let uid = Devices.loop else { throw Problem("BlackHole 2ch 연결이 끊겼어요.") }
        player = sound
        defer { sound.stop(); player = nil }
        sound.currentDevice = uid
        guard sound.prepareToPlay(), sound.currentDevice == uid, sound.play() else { throw Problem("가상 마이크를 열 수 없어요.") }
        // Do not treat a cached, cancelled or failed utterance as echo.
        if let reference, let wav = sound.data {
            reference.appendPCM16Wave(wav,rate:sound.format.sampleRate)
        }
        while sound.isPlaying {
            guard sound.currentDevice == uid, Devices.loop == uid else { throw Problem("출력 장치가 변경되어 송신을 중지했어요.") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
