import CoreMedia
import Foundation
import Speech
import Translation

@main struct SentenceTests {
    static func corrections() {
        func heard(_ text:String, _ end:Double, _ lang:String = "en", final:Bool = false) -> Heard {
            Heard(text:text,range:CMTimeRange(start:.zero,end:CMTime(seconds:end,preferredTimescale:16000)),final:final,language:lang)
        }
        var router = LanguageRouter()
        let phrase = "Hello, the weather is beautiful today."
        let partial = heard(phrase + " What",3)
        let settled = heard(phrase,2.4,final:true)
        precondition(router.route([partial],hint:"en").count == 1)
        precondition(router.route([settled],hint:"en").map(\.text) == [phrase])
        precondition(router.route([partial,settled],hint:"en").isEmpty)
        router = LanguageRouter()
        let early = heard("Hello, the weather is beautiful",2)
        _ = router.route([early,heard("こんにちは",1.5,"ja")],hint:"ja")
        precondition(router.route([settled],hint:"en").map(\.text) == [phrase])
        // The English recognizer can arrive first on the Japanese stream.
        // A late language decision is a correction, not a second utterance.
        let jpStart = heard("今日はとてもいい天",2.5,"ja")
        let jpEnd = heard("今日はとてもいい天気ですね。",2.82,"ja",final:true)
        for initialHint:String? in [nil, "en", "ja"] {
            router = LanguageRouter()
            let first = router.route([heard("You're w",2.5),jpStart],hint:initialHint)
            if initialHint == "en" { precondition(first.first?.language == "en") }
            precondition(router.route([jpEnd],hint:"ja").map(\.text) == [jpEnd.text])
        }
        router = LanguageRouter()
        precondition(router.route([heard("You're w",2.5)],hint:"ja").isEmpty)
        precondition(router.route([jpStart],hint:"ja").map(\.text) == [jpStart.text])
        precondition(router.route([jpEnd],hint:"ja").map(\.text) == [jpEnd.text])
        precondition(router.route([jpEnd],hint:"ja").isEmpty)
        // Same start and end, no Whisper hint, and a mixed-script guess.
        // Test both coalesced finals and each possible delivery order.
        let english = heard("What time does our meeting start tomorrow?",2.74,final:true)
        let phonetic = heard("Wat time Dos Ileting stor tomorrow",2.74,"ja",final:true)
        for batches in [[[english,phonetic]],[[phonetic],[english]],[[english],[phonetic]]] {
            router = LanguageRouter()
            let wrong = heard("Watタイム",2.74,"ja")
            precondition(router.route([heard(english.text,2.74),wrong],hint:nil).first?.language=="ja")
            let result = batches.flatMap { router.route($0,hint:nil) }
            precondition(result.map(\.text)==[english.text])
            precondition(router.route([english],hint:nil).isEmpty)
        }
        print("PASS: shortened final and complete opening after automatic language switch")
        let cases = [
            ("en","Let's meet at three.","Let's meet at three."),
            ("en","Let's meet at three.","Let's meet at five."),
            ("en","Let's meet at three.","Let's meet at seven."),
            ("en","Let's meet at nine.","Let's meet at eleven."),
            ("en","We can approve it.","We cannot approve it."),
            ("en","It costs 15 dollars.","It costs 50 dollars."),
            ("ja","会議は午後三時です。","会議は午後三時です。"),
            ("ja","会議は午後三時です。","会議は午後五時です。"),
            ("ja","会議は午後三時半です。","会議は午後五時です。"),
            ("ja","会議は午後三時です。","会議は午後五時半です。"),
            ("ja","予約を変更します。","予約を変更しません。"),
            ("ja","来週の月曜日です。","来週の火曜日です。"),
            ("en","We can.","We cannot."),
            ("en","We can.","We can not approve it."),
            ("en","It is nowhere.","It is now here."),
            ("en","Pay 3.14.","Pay 3,14."),
            ("en","Pay 3.14.","Pay 314."),
            ("en","Pay 314.","Pay 3.14."),
            ("en","Pay 3.","Pay 3.14.")
        ]
        for (lang, early, real) in cases {
            var gate = SentenceGate()
            let next = lang == "en" ? "Bring the contract." : "資料をお持ちください。"
            let sep = lang == "en" ? " " : ""
            precondition(gate.accept(heard(early,1.25,lang)).isEmpty)
            let first = gate.accept(heard(early+sep+next,2.35,lang))
            precondition(first.map(\.text) == [early],early)
            let final = heard(real+sep+next,2.7,lang,final:true)
            let result = gate.accept(final)
            var labels = [early]
            for item in result {
                precondition(item.range.duration.seconds > 0)
                labels.removeLast(item.replacing)
                labels.append(item.text)
            }
            precondition(labels == [real,next],"\(early) → \(labels)")
            precondition(result.count == (early == real ? 1 : 2))
            if result.count == 2 { precondition(result[0].range.end == result[1].range.start) }
            precondition(gate.accept(final).isEmpty)
        }
        print("PASS: \(cases.count) English/Japanese cumulative finals, negation, numbers, intact following sentence")

        var gate = SentenceGate()
        _ = gate.accept(heard("One.",1))
        _ = gate.accept(heard("One. Two.",2))
        _ = gate.accept(heard("One. Two. Three.",3))
        let changed = gate.accept(heard("One. Ten. Three.",3.5,final:true))
        precondition(changed.map(\.text) == ["Ten.","Three."] && changed.map(\.replacing) == [1,0])
        gate = SentenceGate()
        _ = gate.accept(heard("One.",1))
        _ = gate.accept(heard("One. Two.",2))
        _ = gate.accept(heard("One. Two. Three.",3))
        let shorter = gate.accept(heard("One.",1.2,final:true))
        precondition(shorter.count == 1 && shorter[0].replacing == 2 && shorter[0].text == "One.")
        gate = SentenceGate()
        _ = gate.accept(heard("Yes.",1))
        _ = gate.accept(heard("Yes. Yes.",1.9))
        let repeated = gate.accept(heard("Yes. Yes.",2,final:true))
        precondition(repeated.map(\.text) == ["Yes."] && repeated[0].replacing == 0)
        gate = SentenceGate()
        _ = gate.accept(heard("We can.",1))
        _ = gate.accept(heard("We can. Next.",2))
        precondition(gate.accept(heard("We cannot agree",2.4)).isEmpty)
        let merged = gate.accept(heard("We cannot agree today.",2.5,final:true))
        precondition(merged.count == 1 && merged[0].replacing == 1 && merged[0].text == "We cannot agree today.")
        gate = SentenceGate()
        _ = gate.accept(heard("Ready.",1.25))
        var line = heard("Ready. Next sentence.",2.35)
        var a = AttributedString("Ready.")
        var b = AttributedString(" Next sentence.")
        a.audioTimeRange = CMTimeRange(start:.zero,end:CMTime(value:9,timescale:10))
        b.audioTimeRange = CMTimeRange(start:CMTime(value:9,timescale:10),end:CMTime(value:22,timescale:10))
        line.indexWords(a+b,offset:CMTime(value:1,timescale:10))
        let timed = gate.accept(line)
        precondition(timed.count == 1 && timed[0].range.end.seconds == 1)
        print("PASS: multiple pieces, shortened or merged finals, repeated text, word timing and offset")
        let f = CaptionTiming.features("I agree.",in:"I agree. Please bring the documents tomorrow.",seconds:6)
        let base = f.estimate([0,0,0,0,0])
        precondition(abs(base - 6*8/Double("I agree. Please bring the documents tomorrow.".count)) < 1e-7)
        for weights in [CaptionTiming.calibrated,[3,3,3,3,3],[-3,-3,-3,-3,-3]] {
            let actual = f.estimate(weights)
            precondition(actual > 0 && actual < 6 && abs(actual-base) <= 0.650001)
        }
        print("PASS: bounded fallback and word timing priority")
        func shifted(_ text:String,_ start:Double,_ end:Double,_ final:Bool) -> Heard {
            let time = CMTimeRange(start:CMTime(seconds:start,preferredTimescale:16000),
                                   end:CMTime(seconds:end,preferredTimescale:16000))
            return Heard(text:text,range:time,final:final,language:"en")
        }
        for lead in [0.24,3.0] {
            gate = SentenceGate()
            let first = "The meeting starts in the morning."
            let full = first + " Bring the contract."
            _ = gate.accept(shifted(first,0,4.88,false))
            let early = gate.accept(shifted(full,0,5.76,false))
            precondition(early.map(\.text) == [first])
            let settled = gate.accept(shifted(full,lead,5.76,true))
            precondition(settled.map(\.text) == ["Bring the contract."] && settled[0].replacing == 0)
            precondition(settled[0].range.start.seconds >= lead)
            let repeated = gate.accept(shifted(first,5.76,8.3,true))
            precondition(repeated.map(\.text) == [first] && repeated[0].replacing == 0)
        }
        gate = SentenceGate()
        _ = gate.accept(shifted("Meet at three.",0,3.0,false))
        _ = gate.accept(shifted("Meet at three. Bring it.",0,4.2,false))
        let revised = gate.accept(shifted("Meet at five. Bring it.",0.24,4.2,true))
        precondition(revised.map(\.text) == ["Meet at five.","Bring it."] && revised[0].replacing == 1)
        print("PASS: leading silence trimmed by 240 ms or 3 s without replaying the opening")
        gate = SentenceGate()
        _ = gate.accept(shifted("Meet at three.",0,3.0,false))
        _ = gate.accept(shifted("Meet at three. Bring it.",0,5.0,false))
        let trimmed = gate.accept(shifted("Meet at five. Bring it.",0.72,4.72,true))
        precondition(trimmed.map(\.text) == ["Meet at five.","Bring it."] && trimmed[0].replacing == 1)
        print("PASS: revised words with both endpoints trimmed")
        for word in ["Uh","Um...","No.","Yes.","Go."] {
            gate = SentenceGate()
            _ = gate.accept(shifted(word,0,1.04,false))
            let carry = gate.accept(shifted("To review",1.2,2.32,false))
            if word.hasPrefix("U") { precondition(carry.isEmpty) }
            else { precondition(carry.map(\.text) == [word]) }
        }
        gate = SentenceGate()
        precondition(gate.accept(shifted("Uh.",0,1.04,true)).map(\.text) == ["Uh."])
        print("PASS: abandoned English fillers, short answers, confirmed interjections")
    }
    // Test the displayed history with real on-device translations. No
    // language packs are required for the default, deterministic tests.
    @MainActor static func translatedCorrections() async throws {
        for (lang,old,new,tail) in [
            ("en","The meeting starts at three.","The meeting starts at five.","Bring the contract."),
            ("ja","会議は午後三時半です。","会議は午後五時です。","資料をお持ちください。"),
            ("en","We can approve it.","We cannot approve it.","Bring the contract."),
            ("ja","予約を変更します。","予約を変更しません。","資料をお持ちください。")
        ] {
            let session = TranslationSession(installedSource:.init(identifier:lang),target:.init(identifier:"ko"))
            try await session.prepareTranslation()
            var gate = SentenceGate()
            var history = CaptionHistory()
            let sep = lang == "ja" ? "" : " "
            var rendered = [String]()
            for (text,final,t) in [(old,false,1.2),(old+sep+tail,false,2.3),(new+sep+tail,true,2.6)] {
                let range = CMTimeRange(start:.zero,end:CMTime(seconds:t,preferredTimescale:16000))
                for item in gate.accept(Heard(text:text,range:range,final:final,language:lang)) {
                    let output = CaptionGaps.clean(try await session.translate(item.text).targetText)
                    history.accept(output,revision:item.replacing > 0,replacing:item.replacing)
                    rendered.append(output)
                }
            }
            precondition(rendered.count == 3 && rendered[0] != rendered[1])
            precondition(history.previous == rendered[1] && history.current == rendered[2])
            print("PASS",lang,rendered)
        }
    }

    @MainActor static func main() async throws {
        corrections()
        if CommandLine.arguments.contains("--translate") { try await translatedCorrections() }
        var gate = SentenceGate()
        func accept(_ text:String, _ end:Int64, start:Int64 = 0, final:Bool = false, lang:String = "en") -> [String] {
            let range = CMTimeRange(start:CMTime(value:start,timescale:10),end:CMTime(value:end,timescale:10))
            let output = gate.accept(Heard(text:text,range:range,final:final,language:lang))
            precondition(output.allSatisfy { $0.final && $0.range.duration.seconds > 0 })
            return output.map(\.text)
        }
        // A partial can reverse meaning, or appear to end before a correction.
        precondition(accept("We can.",10).isEmpty)
        precondition(accept("We cannot attend",21).isEmpty)
        precondition(accept("We cannot attend today.",27,final:true) == ["We cannot attend today."])
        precondition(accept("We cannot attend today.",27,final:true).isEmpty)
        precondition(accept("Yes.",33,start:27,final:true) == ["Yes."])
        precondition(accept("Yes.",38,start:33,final:true) == ["Yes."])
        gate = SentenceGate()
        precondition(accept("Hello,",10).isEmpty)
        precondition(accept("Hello, the weather is beautiful",20).isEmpty)
        precondition(accept("..., the weather is beautiful today.",25,final:true) == ["Hello, the weather is beautiful today."])
        gate = SentenceGate()
        precondition(accept("We cannot approve",15).isEmpty)
        precondition(accept("We cannot approve the release",30).isEmpty)
        precondition(accept("We ..... approve the release today.",35,final:true) == ["We cannot approve the release today."])
        gate = SentenceGate()
        precondition(accept(".....",7).isEmpty)
        precondition(accept("…",8,final:true).isEmpty)
        precondition(accept("..... Welcome...back.",23,start:8,final:true) == ["Welcome back."])
        gate = SentenceGate()
        precondition(accept("We should wait until tomorrow",22).isEmpty)
        precondition(accept("We ..... wait until tomorrow.",26,final:true) == ["We wait until tomorrow."])
        gate = SentenceGate()
        precondition(accept("Good ... morning.",15).isEmpty)
        precondition(accept("Good ... morning. Can you hear",26) == ["Good morning."])
        precondition(accept("Good morning. Can you hear me?",31,final:true) == ["Can you hear me?"])
        precondition(CaptionGaps.clean("..... 오늘은...회의가 있습니다.") == "오늘은 회의가 있습니다.")
        precondition(CaptionGaps.clean("… 오늘 . . . 회의는 ⋯⋯ 몇 시인가요?") == "오늘 회의는 몇 시인가요?")
        precondition(CaptionGaps.clean("……, 3.14달러와 U.S. $10.50입니다.") == "3.14달러와 U.S. $10.50입니다.")
        precondition(CaptionGaps.clean("A.B.C. 1.2.3. 3.14") == "A.B.C. 1.2.3. 3.14")
        precondition(CaptionGaps.clean("。。。。。テストです。") == "テストです。")
        precondition(CaptionGaps.clean(".... ....").isEmpty)
        print("PASS: leading and embedded ellipses, confirmed gaps, numbers, initials and punctuation")
        gate = SentenceGate()
        precondition(accept("We planned to ship, but we cannot",24).isEmpty)
        precondition(accept("We planned to ship, but we cannot release yet.",42).isEmpty)
        precondition(accept(", you, but we cannot release yet.",46,final:true) == ["We planned to ship, but we cannot release yet."])
        gate = SentenceGate()
        precondition(accept("The price is 3.14",17).isEmpty)
        precondition(accept("The price is 3.14 dollars.",29).isEmpty)
        precondition(accept("The price is 3.14 dollars. Is that",41) == ["The price is 3.14 dollars."])
        precondition(accept("The price is 3.14 dollars! Is that correct?",46,final:true) == ["Is that correct?"])
        gate = SentenceGate()
        precondition(accept("こんにちは。",11,lang:"ja").isEmpty)
        precondition(accept("こんにちは、今日は",20,lang:"ja").isEmpty)
        precondition(accept("こんにちは、今日は晴れですね。",35,lang:"ja").isEmpty)
        precondition(accept("こんにちは、今日は晴れですね。明日",45,lang:"ja") == ["こんにちは、今日は晴れですね。"])
        precondition(accept("こんにちは。今日は晴れですね。明日は雨です。",54,final:true,lang:"ja") == ["明日は雨です。"])
        gate = SentenceGate()
        let first = "We spoke about last quarter"
        let second = "and then discussed this year's forecast"
        precondition(accept(first + ", and then",42).isEmpty)
        precondition(accept(first + ", " + second,52).isEmpty)
        precondition(accept(first + ", " + second + ".",55,final:true) == [first + ", " + second + "."])
        gate = SentenceGate()
        precondition(accept(first + ", and then",54).isEmpty)
        precondition(accept(first + ", " + second,68) == [first])
        precondition(accept(first + ", " + second + ".",76,final:true) == [second + "."])
        gate = SentenceGate()
        let schedule = "Before we start the meeting, I would like to review this week's schedule"
        precondition(accept(schedule,34).isEmpty)
        precondition(accept(schedule + ", and we should",45) == [schedule])
        precondition(accept(schedule + ", and we should check the budget.",60,final:true) == ["and we should check the budget."])
        gate = SentenceGate()
        precondition(accept("We need to test the final version before we send",82).isEmpty)
        precondition(accept("We need to test the final version before we send the files",95).count == 1)
        gate = SentenceGate()
        precondition(accept("明日の予定は",12,lang:"ja").isEmpty)
        precondition(accept("明日の予定は何ですか",27,lang:"ja").isEmpty)
        precondition(accept("I",36,start:27) == ["明日の予定は何ですか"])
        precondition(accept("I agree.",42,start:27,final:true) == ["I agree."])
        print("PASS sentence boundaries, corrections, repeated replies, cumulative Japanese, long speech, switch")
    }
}
