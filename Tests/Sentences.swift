import CoreMedia

@main struct SentenceTests {
    static func main() {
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
