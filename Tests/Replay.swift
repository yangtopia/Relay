import Foundation
import AVFoundation
import Speech

@main struct Replay {
    static func span(_ start: Double, _ end: Double) -> CMTimeRange {
        CMTimeRange(start:CMTime(seconds:start,preferredTimescale:1000),
                    end:CMTime(seconds:end,preferredTimescale:1000))
    }
    static func checkRanges() {
        var filter = MicTranscript()
        func accept(_ text:String, _ start: Double, _ end:Double) -> String? {
            filter.accept(AttributedString(text),range:span(start,end))
        }
        let first = "제 목소리가 잘 들리시나요?"
        precondition(accept(first,0,2) == first)
        precondition(accept(first,0,2) == nil)
        precondition(accept("제 목소리가 잘 들리시나요.",0,1.95) == nil)
        var old = AttributedString(first)
        old.audioTimeRange = span(0,2)
        var more = AttributedString(" 회의를 시작하겠습니다.")
        more.audioTimeRange = span(2,4)
        precondition(filter.accept(old+more,range:span(0,4)) == "회의를 시작하겠습니다.")
        precondition(accept("제목소리가 잘 들리시나요!",4,5.8) == nil)
        precondition(accept("네.",5.8,6.4) == "네.")
        precondition(accept("네.",6.4,7) == "네.")
        precondition(accept("...",7,7.5) == nil)
        precondition(accept("Can you hear me?",7.5,9) == nil)
        precondition(accept("聞こえますか？",9,10) == nil)
        precondition(accept("Meet 링크 보내 주세요.",10,11) != nil)
        precondition(accept("123",11,12) != nil)
        precondition(accept(first,12,14) == first)
        var spoken = RecentPhrases()
        precondition(spoken.accept("Can you hear me clearly?",ending:2,minimum:16))
        precondition(spoken.accept("Yes.",ending:3,minimum:16))
        precondition(spoken.accept("Yes!",ending:4,minimum:16))
        precondition(!spoken.accept("CAN YOU HEAR ME CLEARLY.",ending:6,minimum:16))
        precondition(spoken.accept("Can you hear me clearly?",ending:9,minimum:16))
        precondition(spoken.accept("声が聞こえていますか？",ending:11,minimum:9))
        precondition(!spoken.accept("声が聞こえていますか",ending:13,minimum:9))
        print("PASS: duplicate, overlapping, delayed and distinct turns")
    }

    @MainActor static func main() async throws {
        checkRanges()
        try await GateCheck.fenrir()
        for name in ["repeat2","repeat-jp","repeat-thanks","repeat-en-long"] {
            try await GateCheck.file(name,korean:false)
        }
        for name in ["repeat1","repeat3","repeat-mixed"] {
            try await GateCheck.file(name,korean:true)
        }
        // Identical playback should be rejected even when the detector
        // confidently reports Korean.
        try await GateCheck.file("repeat1",korean:false,returned:true)
        let lines = try await replay("build/check-repeat.wav")
        guard lines.count == 4, lines[0].contains("목소리"), lines[1] == "네", lines[2] == "네", lines[3].contains("목소리") else {
            throw Problem("Unexpected replay results: \(lines)")
        }
        print("PASS: no returned English or phantom speech in silence, two separate replies retained")
        let short = try await replay("build/check-brief.wav")
        guard short.count == 3, short[0] == "맞아요", ["응","어"].contains(short[1]), short[2] == "네" else {
            throw Problem("Unexpected brief replies: \(short)")
        }
        print("PASS: three Korean replies retained, foreign yes/no skipped")
    }
    @MainActor static func replay(_ path:String) async throws -> [String] {
        var preset = SpeechTranscriber.Preset.transcription
        preset.reportingOptions.insert(.fastResults)
        preset.attributeOptions.insert(.audioTimeRange)
        let module = SpeechTranscriber(locale:.init(identifier:"ko_KR"),preset:preset)
        let analyzer = SpeechAnalyzer(modules:[module])
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module])!
        let feed = Feed(format) { fatalError($0.localizedDescription) }
        let batches = SpeechBatches()
        batches.listen(module,language:"ko",microphone:true)
        defer { batches.stop() }
        try await analyzer.start(inputSequence:feed.pipe.stream)
        try await feed.startMicrophone(analyzer,replies:batches.replies)
        let source = try AVAudioFile(forReading:URL(fileURLWithPath:path),commonFormat:.pcmFormatInt16,interleaved:false)
        let reader = Task { @MainActor in
            var lines = [String]()
            for try await batch in batches.stream.stream {
                for item in batch {
                    print(String(format:"%.2f–%.2f",item.range.start.seconds,item.end),item.text)
                    lines.append(item.text.filter { $0.isLetter || $0.isNumber })
                }
            }
            return lines
        }
        let start = Date()
        while source.framePosition < source.length {
            let pcm = AVAudioPCMBuffer(pcmFormat:source.processingFormat,frameCapacity:640)!
            try source.read(into:pcm)
            let time = Double(source.framePosition)/source.processingFormat.sampleRate
            try await Task.sleep(for:.seconds(max(0,time-Date().timeIntervalSince(start))))
            feed.push(pcm)
        }
        if let microphone = feed.microphone { await microphone.finish() }
        else { feed.pipe.continuation.finish() }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let lines = try await reader.value
        return lines
    }
}
