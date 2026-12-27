import Foundation
import AVFoundation
import Speech
import Translation
import Accelerate

@main struct Overlap {
    static func audio(_ suffix:String) throws -> [Int16] {
        let data = try Data(contentsOf:URL(fileURLWithPath:"build/overlap-\(suffix).pcm"))
        return data.withUnsafeBytes { Array($0.bindMemory(to:Int16.self)) }
    }
    static func distance(_ text:String,_ expected:String) -> Int {
        let words = text.lowercased().split(whereSeparator:{ !$0.isLetter })
        let ref = expected.split(separator:" ")
        var row = Array(0...ref.count)
        for (i,w) in words.enumerated() {
            let prev = row
            row = [i+1]
            for (j,y) in ref.enumerated() {
                row.append(min(prev[j+1]+1,row[j]+1,prev[j]+(w==y ? 0 : 1)))
            }
        }
        return row.last!
    }
    @MainActor static func main() async throws {
        let automatic = CommandLine.arguments.contains("--auto")
        let a = try audio("a"), b = try audio(automatic ? "jp" : "b")
        let n = max(a.count,b.count)
        let mix = (0..<n).map { i -> Int16 in
            let x = i<a.count ? a[i]/2 : 0
            let y = i<b.count ? b[i]/2 : 0
            return x+y
        }+[Int16](repeating:0,count:20000)
        let coreML = CommandLine.arguments.contains("--coreml")
        let probe = SpeechSeparator()
        try await probe.start(coreML:coreML)
        let idle = try await probe.separate([Int16](repeating:0,count:24000))
        precondition(!idle.overlap && idle.second.allSatisfy { $0 == 0 })
        let start = ProcessInfo.processInfo.systemUptime
        let check = try await probe.separate(Array(mix.prefix(40000)))
        precondition(check.overlap && check.first.count == 40000 && check.second.count == 40000)
        print("first 2500ms in",Int((ProcessInfo.processInfo.systemUptime-start)*1000),"ms")
        let tail = try await probe.separate([Int16](repeating:0,count:1001))
        precondition(tail.first.count == 1001 && tail.second.count == 1001)
        await probe.stop()
        let format = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
        let source = Feed(format) { fatalError($0.localizedDescription) }
        let capture = try SeparatedCapture(format:format,failed:source.failed)
        let batches = SpeechBatches()
        defer { batches.stop() }
        batches.receivePair(capture.inputs,locale:Locale(identifier:"en_US"),language:"en",bilingual:automatic)
        for feed in capture.inputs { feed.captionPauses(enabled:true) }
        let work = try await capture.start(source,coreML:coreML)
        defer { work.cancel() }
        let translator = TranslationSession(installedSource:.init(identifier:"en"),target:.init(identifier:"ko"))
        try await translator.prepareTranslation()
        let alternate = TranslationSession(installedSource:.init(identifier:"ja"),target:.init(identifier:"ko"))
        let detector = LanguageID()
        var routers = [LanguageRouter(),LanguageRouter()]
        if automatic {
            try await alternate.prepareTranslation()
            try await detector.start()
        }
        for i in stride(from:0,to:mix.count,by:1280) {
            let length = min(1280,mix.count-i)
            let buf = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:UInt32(length))!
            buf.frameLength = buf.frameCapacity
            mix.withUnsafeBufferPointer { buf.int16ChannelData![0].update(from:$0.baseAddress!+i,count:length) }
            source.pipe.continuation.yield(AnalyzerInput(buffer:buf))
        }
        source.pipe.continuation.finish()
        var text = ["",""], translated = ["",""]
        for try await batch in batches.stream.stream {
            guard let lane = batch.first?.lane else { continue }
            precondition(batch.allSatisfy { $0.lane == lane })
            let values:[Heard]
            if automatic, let window = capture.inputs[lane].languageWindow, let end = batch.map(\.end).max() {
                let hint = try await detector.detect(window.window(at:end))
                values = routers[lane].route(batch,hint:hint)
            } else { values = batch }
            for value in values where value.final {
                let session = value.language == "ja" ? alternate : translator
                text[lane] += " "+value.text.lowercased()
                translated[lane] += " "+(try await session.translate(value.text).targetText)
            }
        }
        await work.value
        if automatic { await detector.stop() }
        print(text, translated)
        let aIndex = text.firstIndex { $0.contains("meeting") }
        let bIndex = text.firstIndex { $0.contains(automatic ? "天気" : "weather") }
        guard let aIndex, let bIndex, aIndex != bIndex,
              !text[aIndex].contains("weather"), !text[bIndex].contains("meeting"),
              translated.allSatisfy({ $0.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }) else {
            throw Problem("Expected separate meeting and weather captions")
        }
        let errors = distance(text[aIndex],"what time does our meeting start tomorrow")
        if automatic {
            let japanese = text[bIndex].filter { $0.isLetter }
            guard errors == 0, japanese.contains("今日"), japanese.contains("天気"),
                  translated[bIndex].contains("날씨"), translated[aIndex].contains("회의") else {
                throw Problem("Check bilingual content")
            }
            print("PASS English and Japanese language routes are independent")
        } else {
            let total = errors + distance(text[bIndex],"hello the weather is really nice today")
            print("Full transcript edits",total,"/ 14")
            guard total == 0 else { throw Problem("Incorrect full transcripts") }
        }
        let frame = CGRect(x:-1920,y:10,width:1919,height:1024)
        precondition(!Subtitle.region(frame,column:0).intersects(Subtitle.region(frame,column:1)))
        precondition(Subtitle.region(frame,column:nil) == frame)
        print("PASS overlapping speech, simultaneous lanes, translation, silence and partial tail")
    }
}
