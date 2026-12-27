import AVFoundation
import Speech
import Translation

// Replay a known Korean utterance at real speed. Render to memory only.
@main struct Latency {
    @MainActor static func main() async throws {
        var detector = MicPause()
        for _ in 0..<30 { precondition(!detector.boundary(rms:0.001,duration:0.04)) }
        for _ in 0..<12 { precondition(!detector.boundary(rms:0.08,duration:0.04)) }
        for _ in 0..<7 { precondition(!detector.boundary(rms:0.006,duration:0.04)) }
        for _ in 0..<12 { precondition(!detector.boundary(rms:0.07,duration:0.04)) }
        let boundaries = (0..<40).filter { _ in detector.boundary(rms:0.006,duration:0.04) }
        precondition(boundaries == [11])
        UserDefaults.standard.register(defaults:["englishVoice":EnglishVoice.fenrir.rawValue])
        let language = CommandLine.arguments.contains("--ja") ? "ja" : "en"
        let baseline = CommandLine.arguments.contains("--baseline")
        let translation = TranslationSession(installedSource:.init(identifier:"ko"),target:.init(identifier:language))
        let voice = Voice()
        if language == "en" { try await Kokoro.shared.prepare() }
        try await translation.prepareTranslation()
        if !baseline { _ = try await translation.translate("안녕하세요.") }
        var preset = SpeechTranscriber.Preset.transcription
        if !baseline {
            preset.reportingOptions.insert(.fastResults)
            preset.attributeOptions.insert(.audioTimeRange)
        }
        let module = SpeechTranscriber(locale:.init(identifier:"ko_KR"),preset:preset)
        let analyzer = SpeechAnalyzer(modules:[module])
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module])!
        let feed = Feed(format) { fatalError($0.localizedDescription) }
        let batches = SpeechBatches()
        batches.listen(module,language:"ko",microphone:true)
        try await analyzer.start(inputSequence:feed.pipe.stream)
        if !baseline { try await feed.startMicrophone(analyzer,replies:batches.replies) }
        let source = try AVAudioFile(forReading:URL(fileURLWithPath:"build/speed.wav"),commonFormat:.pcmFormatInt16,interleaved:false)
        final class Clock { var end = 0.0 }
        let clock = Clock()
        let start = Date()
        func now() -> Double { Date().timeIntervalSince(start) }
        let reader = Task { @MainActor in
            var turns = 0
            var rendered = [(Data,PlaybackReference)]()
            for try await batch in batches.stream.stream {
                for heard in batch {
                    let end = clock.end
                    let recognized = now()
                    let translation = try await translation.translate(heard.text).targetText
                    let translated = now()
                    if !baseline {
                        guard recognized-end < 2 else { throw Problem("발화 종료 감지 지연") }
                    }
                    print("Final",heard.text,"→",translation)
                    let reference = PlaybackReference()
                    voice.reference = reference
                    let sound = try await voice.render(translation,language:language)
                    let ready = now()
                    print(String(format:"end %.3f ASR %.3f translate %.3f synthesis %.3f total-to-ready %.3f audio %.3f",end,recognized-end,translated-recognized,ready-translated,ready-end,sound.duration))
                    guard let data = sound.data, sound.duration > 0.5, heard.final else { throw Problem("음성 합성 실패") }
                    // Model successful playback only after rendering, as Voice.play does.
                    reference.appendPCM16Wave(data,rate:sound.format.sampleRate)
                    rendered.append((data,reference))
                    turns += 1
                }
            }
            // Verification must not hold up the next measured turn.
            for (data,reference) in rendered { try await verify(data,language:language,reference:reference) }
            return turns
        }
        let rate = source.processingFormat.sampleRate
        while source.framePosition < source.length {
            let pcm = AVAudioPCMBuffer(pcmFormat:source.processingFormat,frameCapacity:640)!
            try source.read(into:pcm)
            try await Task.sleep(for:.seconds(max(0,Double(source.framePosition)/rate-now())))
            if (0..<Int(pcm.frameLength)).contains(where:{ abs(Int(pcm.int16ChannelData![0][$0])) > 200 }) {
                clock.end = Double(source.framePosition)/rate
            }
            feed.push(pcm)
        }
        if let microphone = feed.microphone { await microphone.finish() }
        else { feed.pipe.continuation.finish() }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let turns = try await reader.value
        precondition(turns == (CommandLine.arguments.contains("--twice") ? 2 : 1))
        batches.stop()
        await Kokoro.shared.reset()
    }

    @MainActor static func verify(_ data:Data, language:String, reference:PlaybackReference) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at:temp) }
        try data.write(to:temp)
        let file = try AVAudioFile(forReading:temp)
        let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:UInt32(file.length))!
        try file.read(into:pcm)
        let module = SpeechTranscriber(locale:.init(identifier:language == "ja" ? "ja_JP" : "en_US"),preset:.transcription)
        let analyzer = SpeechAnalyzer(modules:[module])
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module])!
        let feed = Feed(format) { fatalError($0.localizedDescription) }
        let reader = Task {
            var result = ""
            for try await r in module.results where r.isFinal { result += String(r.text.characters) }
            return result
        }
        feed.push(pcm)
        feed.pipe.continuation.finish()
        if let end = try await analyzer.analyzeSequence(feed.pipe.stream) {
            try await analyzer.finalizeAndFinish(through:end)
        } else { await analyzer.cancelAndFinishNow() }
        let result = try await reader.value
        print("Recognized speech:",result)
        try await GateCheck.check("Returned \(language) synthesis",[pcm],korean:false,returned:true,playback:reference)
        guard !result.isEmpty else { throw Problem("합성 음성 재인식 실패") }
    }
}
