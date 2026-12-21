import SwiftUI
import Speech
import ScreenCaptureKit
import Translation
import AVFoundation

@MainActor final class Channel: ObservableObject {
    let mic: Bool
    let overlay = Subtitle()
    @Published var config: TranslationSession.Configuration?
    @Published var status = "대기 중"
    @Published var original = ""
    @Published var translated = ""
    @Published var showPrevious = UserDefaults.standard.object(forKey:"showPreviousSentence") as? Bool ?? true {
        didSet {
            guard !mic, oldValue != showPrevious else { return }
            UserDefaults.standard.set(showPrevious,forKey:"showPreviousSentence")
            overlay.setShowPrevious(showPrevious)
        }
    }
    @Published var bubbles = UserDefaults.standard.object(forKey:"speakerBubbles") as? Bool ?? true {
        didSet {
            guard !mic, oldValue != bubbles else { return }
            UserDefaults.standard.set(bubbles,forKey:"speakerBubbles")
            overlay.setBubbles(bubbles)
            changeDisplayMode()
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
    private var preparingJapanese = false
    @Published var error = false
    private var worker: Task<Void,Never>?
    private(set) var generation = UUID()
    private var capture: Capture?
    private var voice: Voice?
    var active: Bool { config != nil }
    init(mic: Bool) {
        self.mic = mic
        let settings = UserDefaults.standard
        if mic {
            if let saved = settings.object(forKey:"englishVoice") as? Int, EnglishVoice(rawValue:saved) == nil {
                settings.set(EnglishVoice.heart.rawValue,forKey:"englishVoice")
            }
        } else {
            if settings.object(forKey:"bubbleFontSize") == nil, let existing = settings.object(forKey:"size") {
                settings.set(existing,forKey:"bubbleFontSize")
            }
            overlay.setBubbles(bubbles)
            overlay.setShowPrevious(showPrevious)
        }
    }
    private var listeningStatus: String {
        mic ? "한국어 듣는 중" : (bubbles ? "시스템 소리 듣는 중 · 말풍선" : "시스템 소리 듣는 중 · 하단 자막")
    }
    private func makeFaces() -> FaceFeed? {
        speakers = nil
        guard !mic && bubbles else { return nil }
        let session = SpeakerSession(overlay:overlay)
        session.displayID = capture?.displayID
        speakers = session
        let faces = FaceFeed()
        faces.callback = { [weak session] mouths, time, audible in
            session?.observe(mouths,at:time,audible:audible)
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
        preparingJapanese = false
        original = ""
        translated = ""
        if mic && Devices.loop == nil { fail(Problem("BlackHole 2ch를 설치한 뒤 다시 시작하세요.")); return }
        status = "번역 언어 준비 중…"
        canChangeMode = false
        config = .init(source: locale.language, target: .init(identifier: mic ? target : "ko"))
    }
    func stop() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        capture?.stop()
        capture = nil
        speakers = nil
        canChangeMode = true
        voice?.stop()
        voice = nil
        overlay.hide()
        speakerNumber = nil
        config = nil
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
    func run(_ session: TranslationSession) async {
        guard active, worker == nil else { return }
        let token = generation
        let job = Task { @MainActor [self] in
            do {
                if mic && target == "en" && UserDefaults.standard.integer(forKey:"englishVoice") != EnglishVoice.samantha.rawValue {
                    try await Kokoro.shared.prepare()
                    try Task.checkCancellation()
                }
                try await session.prepareTranslation()
                try Task.checkCancellation()
                if mic {
                    // Pay the first translation's model setup cost before capture.
                    status = "통역 준비 중…"
                    _ = try? await session.translate("안녕하세요.")
                    try Task.checkCancellation()
                }
                let korean = Locale.Language(identifier:"ko")
                let japanese = Locale.Language(identifier:"ja")
                if automatic && !preparingJapanese {
                    let availability = await LanguageAvailability().status(from:japanese,to:korean)
                    try Task.checkCancellation()
                    if availability != .installed {
                        preparingJapanese = true
                        worker = nil
                        config = .init(source:japanese,target:korean)
                        return
                    }
                }
                let primary = preparingJapanese ? TranslationSession(installedSource:.init(identifier:"en"),target:korean) : session
                let secondary = automatic ? (preparingJapanese ? session : TranslationSession(installedSource:japanese,target:korean)) : nil
                status = "음성 인식 준비 중…"
                guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Problem("지원되지 않는 인식 언어입니다.") }
                var preset = mic ? SpeechTranscriber.Preset.transcription : .progressiveTranscription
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
                let analyzer = SpeechAnalyzer(modules: [module])
                let alternate = other.map { SpeechAnalyzer(modules:[$0]) }
                let detector = automatic ? LanguageID() : nil
                let canAnalyze = !mic && format.sampleRate == 16000 && format.commonFormat == .pcmFormatInt16 && format.channelCount == 1
                let window = canAnalyze ? LanguageWindow() : nil
                let voices = canAnalyze ? VoiceGroups() : nil
                feed.bilingual = automatic
                feed.languageWindow = window
                let batches = SpeechBatches()
                defer {
                    feed.microphone?.cancel()
                    batches.stop()
                    Task {
                        await voices?.stop()
                        await detector?.stop()
                        await alternate?.cancelAndFinishNow()
                        await analyzer.cancelAndFinishNow()
                    }
                }
                try await detector?.start()
                try? await voices?.start()
                batches.listen(module,language:automatic ? "en" : language,microphone:mic)
                if let other { batches.listen(other,language:"ja") }
                try await alternate?.start(inputSequence:feed.alternate.stream)
                try await analyzer.start(inputSequence: feed.pipe.stream)
                if mic { try await feed.startMicrophone(analyzer,replies:batches.replies) }
                try Task.checkCancellation()
                let input = Capture()
                let speaker = Voice()
                speaker.reference = feed.microphone?.reference
                capture = input
                voice = speaker
                defer { input.stop(); speaker.stop() }
                status = mic ? "마이크 연결 중…" : "시스템 오디오 연결 중…"
                try await input.start(feed, mic:mic, faces:makeFaces())
                try Task.checkCancellation()
                speakers?.displayID = input.displayID
                canChangeMode = true
                status = listeningStatus
                var router = LanguageRouter()
                var tail = JapaneseTail()
                var sequence = CaptionSequence()
                var spoken = RecentPhrases()
                var lastLanguage = ""
                var lastInput = ""
                var lastOutput = ""
                for try await batch in batches.stream.stream {
                    try Task.checkCancellation()
                    let values: [Heard]
                    if let detector, let window, let end = batch.map(\.end).max() {
                        let hint = try await detector.detect(window.window(at:end))
                        values = router.route(batch,hint:hint)
                    } else { values = batch }
                    for result in values {
                        try Task.checkCancellation()
                        let sameLanguage = result.language == lastLanguage
                        if !sameLanguage { sequence = CaptionSequence(); tail = JapaneseTail() }
                        let japaneseInput = !mic && (result.language == "ja" || result.language == "ja_JP")
                        let excerpt = japaneseInput ? tail.crop(result.text) : (text:result.text,rolled:false)
                        let line = excerpt.text
                        if excerpt.rolled { sequence = CaptionSequence() }
                        if automatic { detected = result.language == "ja" ? "일본어" : "영어" }
                        original = line
                        // Use the mouth track at speech time, before translation.
                        let observed = speakers?.track(ending:result.end)
                        var number: Int?
                        if let voices, let window {
                            number = await voices.identify(window:window,range:result.range,final:result.final,face:observed?.id)
                            try Task.checkCancellation()
                            speakerNumber = number
                        }
                        let translator = (result.language == "ja" ? secondary : nil) ?? primary
                        let output: String
                        if !mic && sameLanguage && lastInput == line {
                            output = lastOutput
                        } else {
                            output = try await translator.translate(line).targetText
                        }
                        try Task.checkCancellation()
                        lastLanguage = result.language
                        lastInput = line
                        lastOutput = output
                        translated = output
                        if mic {
                            // Slightly different recognitions may translate to the
                            // same sentence. Never enqueue a second copy.
                            guard spoken.accept(output,ending:result.end,minimum:target == "ja" ? 9 : 16) else { continue }
                            status = target == "ja" ? "일본어 합성 및 송신 중" : "영어 합성 및 송신 중"
                            try await speaker.send(output,language:target)
                            try Task.checkCancellation()
                            status = listeningStatus
                        } else {
                            let revision = sequence.revision(for:result.range, final:result.final)
                            if let speakers { speakers.show(output,revision:revision,end:result.end,voice:number,observed:observed) }
                            else { overlay.show(output,revision:revision) }
                        }
                    }
                }
                if generation == token { stop() }
            } catch {
                if generation == token { fail(error) }
            }
        }
        worker = job
        await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
    }
}
