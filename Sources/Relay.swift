import SwiftUI
import Speech
import ScreenCaptureKit
import Translation
import AVFoundation

// Never apply a revision, language decision or translation cache hit to
// another source, even when both sources use exactly the same clock.
private final class TranscriptLane {
    var router = LanguageRouter()
    var sentences = SentenceGate()
    var tail = JapaneseTail()
    var sequence = CaptionSequence()
    var lastLanguage = ""
    var lastInput = ""
    var lastOutput = ""
}

@MainActor final class Channel: ObservableObject {
    let mic: Bool
    let overlay = Subtitle()
    let otherOverlay = Subtitle()
    @Published var useCoreML = UserDefaults.standard.bool(forKey:"tryCoreML") {
        didSet { if !mic { UserDefaults.standard.set(useCoreML,forKey:"tryCoreML") } }
    }
    @Published var separate = UserDefaults.standard.bool(forKey:"separateIncomingVoices") {
        didSet {
            guard !mic, oldValue != separate else { return }
            UserDefaults.standard.set(separate,forKey:"separateIncomingVoices")
            overlay.hide()
            otherOverlay.hide()
            overlay.setColumn(separate ? 0 : nil)
        }
    }
    // Only the language-pack consent UI belongs to the window. The running
    // translators and capture streams are owned by this channel.
    struct Download: Identifiable {
        let id = UUID()
        let config: TranslationSession.Configuration
    }
    @Published private(set) var download: Download?
    @Published private(set) var active = false
    @Published var status = "대기 중"
    @Published var original = ""
    @Published var translated = ""
    @Published var sentenceFirst = UserDefaults.standard.object(forKey:"sentenceFirst") as? Bool ?? true {
        didSet {
            guard !mic, oldValue != sentenceFirst else { return }
            UserDefaults.standard.set(sentenceFirst,forKey:"sentenceFirst")
            setCaptionPauses?(sentenceFirst)
        }
    }
    private var setCaptionPauses: ((Bool) -> Void)?
    @Published var showPrevious = UserDefaults.standard.object(forKey:"showPreviousSentence") as? Bool ?? true {
        didSet {
            guard !mic, oldValue != showPrevious else { return }
            UserDefaults.standard.set(showPrevious,forKey:"showPreviousSentence")
            overlay.setShowPrevious(showPrevious)
            otherOverlay.setShowPrevious(showPrevious)
        }
    }
    @Published var bubbles = UserDefaults.standard.object(forKey:"speakerBubbles") as? Bool ?? true {
        didSet {
            guard !mic, oldValue != bubbles else { return }
            UserDefaults.standard.set(bubbles,forKey:"speakerBubbles")
            overlay.setBubbles(bubbles)
            otherOverlay.setBubbles(bubbles)
            if !separate { changeDisplayMode() }
        }
    }
    @Published private(set) var canChangeMode = true
    private var speakers: SpeakerSession?
    @Published var language = UserDefaults.standard.string(forKey:"sourceLanguage") ?? "auto" {
        didSet { UserDefaults.standard.set(language,forKey:"sourceLanguage") }
    }
    @Published var target = UserDefaults.standard.string(forKey:"voiceLanguage") ?? "en" {
        didSet { UserDefaults.standard.set(target,forKey:"voiceLanguage") }
    }
    @Published var detected = ""
    @Published private(set) var speakerNumber: Int?
    var automatic: Bool { !mic && language == "auto" }
    @Published var error = false
    private var worker: Task<Void,Never>?
    private(set) var generation = UUID()
    private var capture: Capture?
    private var voice: Voice?
    init(mic: Bool) {
        self.mic = mic
        let settings = UserDefaults.standard
        if mic {
            if let saved = settings.object(forKey:"englishVoice") as? Int, EnglishVoice(rawValue:saved) == nil {
                settings.set(EnglishVoice.heart.rawValue,forKey:"englishVoice")
            }
        } else {
            overlay.setColumn(separate ? 0 : nil)
            otherOverlay.setColumn(1)
            if settings.object(forKey:"bubbleFontSize") == nil, let existing = settings.object(forKey:"size") {
                settings.set(existing,forKey:"bubbleFontSize")
            }
            overlay.setBubbles(bubbles)
            otherOverlay.setBubbles(bubbles)
            overlay.setShowPrevious(showPrevious)
            otherOverlay.setShowPrevious(showPrevious)
        }
    }
    private var micState: MicConnection.State = .connecting
    private var sending = false
    private var listeningStatus: String {
        if mic && sending && micState == .listening {
            return target == "ja" ? "일본어 합성 및 송신 중" : "영어 합성 및 송신 중"
        }
        if !mic && separate { return "시스템 소리 듣는 중 · 두 음성 분리" }
        return mic ? micState.rawValue : (bubbles ? "시스템 소리 듣는 중 · 말풍선" : "시스템 소리 듣는 중 · 하단 자막")
    }
    private func makeFaces() -> FaceFeed? {
        speakers = nil
        guard !mic && bubbles && !separate else { return nil }
        let session = SpeakerSession(overlay:overlay)
        session.displayID = capture?.displayID
        speakers = session
        let faces = FaceFeed()
        faces.callback = { [weak session] mouths, time, audible, level in
            session?.observe(mouths,at:time,audible:audible,level:level)
        }
        return faces
    }
    private func changeDisplayMode() {
        guard let capture else { return }
        canChangeMode = false
        let faces = makeFaces()
        status = listeningStatus
        Task {
            defer { if capture === self.capture { canChangeMode = true } }
            do { try await capture.changeFaces(faces) }
            catch {
                guard capture === self.capture else { return }
                status = bubbles ? "말풍선 고정 · 화자 추적을 시작할 수 없어요" : "하단 자막 · 화면 분석 중지 오류"
            }
        }
    }
    var locale: Locale { Locale(identifier: mic ? "ko_KR" : (automatic ? "en_US" : language)) }
    func toggle() {
        if active { stop(); return }
        error = false
        detected = ""
        speakerNumber = nil
        original = ""
        translated = ""
        if mic && Devices.loop == nil { fail(Problem("BlackHole 2ch를 설치한 뒤 다시 시작하세요.")); return }
        status = "번역 언어 준비 중…"
        canChangeMode = false
        active = true
        startWorker()
    }
    func stop() {
        generation = UUID()
        setCaptionPauses = nil
        active = false
        download = nil
        worker?.cancel()
        worker = nil
        capture?.stop()
        capture = nil
        micState = .connecting
        sending = false
        speakers = nil
        canChangeMode = true
        voice?.stop()
        voice = nil
        overlay.hide()
        otherOverlay.hide()
        speakerNumber = nil
        status = "대기 중"
    }
    func fail(_ e: Error) {
        stop()
        error = true
        if (e as NSError).domain == SCStreamErrorDomain && (e as NSError).code == -3801 {
            status = "화면 및 시스템 오디오 녹음에서 Relay를 허용하고 앱을 다시 열어 주세요."
        } else {
            status = e.localizedDescription
        }
    }
    func prepare(_ request: Download, session: TranslationSession) async {
        guard download?.id == request.id else { return }
        do {
            try await session.prepareTranslation()
            guard active, download?.id == request.id else { return }
            download = nil
            startWorker()
        } catch {
            if download?.id == request.id { fail(error) }
        }
    }

    private func startWorker() {
        guard active, worker == nil else { return }
        let token = generation
        let source = locale.language
        let destination = Locale.Language(identifier: mic ? target : "ko")
        worker = Task { @MainActor [self] in
            do {
                let japanese = Locale.Language(identifier:"ja")
                for language in automatic ? [source, japanese] : [source] {
                    let state = await LanguageAvailability().status(from:language,to:destination)
                    try Task.checkCancellation()
                    if state == .unsupported { throw Problem("지원되지 않는 번역 언어입니다.") }
                    if state != .installed {
                        status = "번역 언어팩 설치 필요"
                        worker = nil
                        download = Download(config:.init(source:language,target:destination))
                        return
                    }
                }
                let primary = TranslationSession(installedSource:source,target:destination)
                let secondary = automatic ? TranslationSession(installedSource:japanese,target:destination) : nil
                if mic && target == "en" && UserDefaults.standard.integer(forKey:"englishVoice") != EnglishVoice.samantha.rawValue {
                    try await Kokoro.shared.prepare()
                    try Task.checkCancellation()
                }
                try await primary.prepareTranslation()
                try await secondary?.prepareTranslation()
                try Task.checkCancellation()
                if mic {
                    // Pay the first translation's model setup cost before capture.
                    status = "통역 준비 중…"
                    _ = try? await primary.translate("안녕하세요.")
                    try Task.checkCancellation()
                }
                status = "음성 인식 준비 중…"
                guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Problem("지원되지 않는 인식 언어입니다.") }
                var preset = mic ? SpeechTranscriber.Preset.transcription : .timeIndexedProgressiveTranscription
                preset.reportingOptions.insert(.fastResults)
                if mic { preset.attributeOptions.insert(.audioTimeRange) }
                let module = SpeechTranscriber(locale:supported,preset:preset)
                let other = automatic ? SpeechTranscriber(locale:Locale(identifier:"ja_JP"),preset:preset) : nil
                let modules = [module,other].compactMap { $0 }
                for item in modules {
                    if let request = try await AssetInventory.assetInstallationRequest(supporting: [item]) {
                        status = "인식 모델 다운로드 중…"
                        try await request.downloadAndInstall()
                    }
                }
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:modules) else { throw Problem("음성 인식 형식을 찾을 수 없어요.") }
                if automatic && (format.sampleRate != 16000 || format.commonFormat != .pcmFormatInt16 || format.channelCount != 1) {
                    throw Problem("자동 감지용 음성 형식이 지원되지 않아요. 원어를 직접 선택하세요.")
                }
                try Task.checkCancellation()
                let feed = Feed(format) { [weak self] e in
                    Task { @MainActor in if self?.generation == token { self?.fail(e) } }
                }
                let analyzer = mic ? SpeechAnalyzer(modules:[module]) : nil
                let detector = automatic ? LanguageID() : nil
                let canAnalyze = !mic && format.sampleRate == 16000 && format.commonFormat == .pcmFormatInt16 && format.channelCount == 1
                let pair = (!mic && separate) ? try SeparatedCapture(format:format,failed:feed.failed) : nil
                let window = canAnalyze && pair == nil ? LanguageWindow() : nil
                var splitting:Task<Void,Never>?
                let voices = canAnalyze && pair == nil ? VoiceGroups() : nil
                feed.languageWindow = window
                let batches = SpeechBatches()
                defer {
                    splitting?.cancel()
                    feed.microphone?.cancel()
                    batches.stop()
                    Task {
                        await voices?.stop()
                        await detector?.stop()
                        await analyzer?.cancelAndFinishNow()
                    }
                }
                try await detector?.start()
                try? await voices?.start()
                if let analyzer {
                    batches.listen(module,language:language,microphone:true)
                    try await analyzer.start(inputSequence:feed.pipe.stream)
                    try await feed.startMicrophone(analyzer,replies:batches.replies)
                } else if let pair {
                    batches.receivePair(pair.inputs,locale:supported,language:automatic ? "en" : language,bilingual:automatic)
                    setCaptionPauses = { enabled in
                        for stream in pair.inputs { stream.captionPauses(enabled:enabled) }
                    }
                    setCaptionPauses?(sentenceFirst)
                    splitting = try await pair.start(feed,coreML:useCoreML)
                } else {
                    batches.receive(feed,locale:supported,language:automatic ? "en" : language,bilingual:automatic)
                    setCaptionPauses = { enabled in feed.captionPauses(enabled:enabled) }
                    setCaptionPauses?(sentenceFirst)
                }
                try Task.checkCancellation()
                let input = Capture()
                let speaker = Voice()
                speaker.reference = feed.microphone?.reference
                capture = input
                voice = speaker
                defer { input.stop(); speaker.stop() }
                if mic {
                    speaker.pipeline.onBusy = { [weak self] busy in
                        guard let self, generation == token else { return }
                        sending = busy
                        status = listeningStatus
                    }
                    speaker.pipeline.onFailure = { [weak self] error in
                        guard let self, generation == token else { return }
                        fail(error)
                    }
                    input.micStatus = { [weak self] state in
                        guard let self, generation == token else { return }
                        micState = state
                        status = listeningStatus
                    }
                }
                status = mic ? listeningStatus : "시스템 오디오 연결 중…"
                try await input.start(feed, mic:mic, faces:makeFaces())
                try Task.checkCancellation()
                speakers?.displayID = input.displayID
                canChangeMode = true
                status = listeningStatus
                let lanes = [TranscriptLane(), TranscriptLane()]
                for try await batch in batches.stream.stream {
                    try Task.checkCancellation()
                    guard let index = batch.first?.lane, lanes.indices.contains(index) else { continue }
                    let state = lanes[index]
                    let panel = index == 0 ? overlay : otherOverlay
                    let samples = pair?.inputs[index].languageWindow ?? window
                    let values: [Heard]
                    if let detector, let window = samples, let end = batch.map(\.end).max() {
                        let hint = try await detector.detect(window.window(at:end))
                        values = state.router.route(batch,hint:hint)
                    } else { values = batch }
                    let waitForSentence = !mic && sentenceFirst
                    if !waitForSentence { state.sentences = SentenceGate() }
                    let ready = waitForSentence ? values.flatMap { state.sentences.accept($0) } : values
                    for result in ready {
                        try Task.checkCancellation()
                        let sameLanguage = result.language == state.lastLanguage
                        if !sameLanguage { state.sequence = CaptionSequence(); state.tail = JapaneseTail() }
                        let japaneseInput = !mic && !waitForSentence && (result.language == "ja" || result.language == "ja_JP")
                        let excerpt = japaneseInput ? state.tail.crop(result.text) : (text:result.text,rolled:false)
                        let line = excerpt.text
                        if excerpt.rolled { state.sequence = CaptionSequence() }
                        if automatic { detected = result.language == "ja" ? "일본어" : "영어" }
                        if !waitForSentence { original = line }
                        // Use the mouth track at speech time, before translation.
                        let observed = speakers?.track(ending:result.end)
                        var number: Int?
                        if result.replacing == 0, let voices, let window {
                            number = await voices.identify(window:window,range:result.range,final:result.final,face:observed?.id)
                            try Task.checkCancellation()
                            speakerNumber = number
                        }
                        let translator = (result.language == "ja" ? secondary : nil) ?? primary
                        let output: String
                        if !mic && sameLanguage && state.lastInput == line {
                            output = state.lastOutput
                        } else {
                            let targetText = try await translator.translate(line).targetText
                            output = waitForSentence ? CaptionGaps.clean(targetText) : targetText
                        }
                        try Task.checkCancellation()
                        if !mic && waitForSentence != sentenceFirst { break }
                        if waitForSentence {
                            guard output.contains(where:{ $0.isLetter || $0.isNumber }) else { continue }
                            original = line
                        }
                        state.lastLanguage = result.language
                        state.lastInput = line
                        state.lastOutput = output
                        translated = output
                        if mic {
                            // MicTranscript has already accepted a distinct audio
                            // interval. Two turns can have identical translations.
                            let language = target
                            try await speaker.pipeline.submit {
                                try await speaker.render(output,language:language)
                            } play: { sound in
                                try await speaker.play(sound)
                            }
                        } else if result.replacing > 0 {
                            if let speakers { speakers.correct(output,replacing:result.replacing) }
                            else { panel.correct(output,replacing:result.replacing) }
                        } else {
                            let revision = state.sequence.revision(for:result.range, final:result.final)
                            if let speakers { speakers.show(output,revision:revision,end:result.end,voice:number,observed:observed) }
                            else { panel.show(output,revision:revision) }
                        }
                    }
                }
                try await speaker.pipeline.finish()
                if generation == token { stop() }
            } catch {
                if generation == token { fail(error) }
            }
        }
    }
}
