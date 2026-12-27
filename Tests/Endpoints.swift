import AVFoundation
import Foundation

@main struct Endpoints {
    static func main() throws {
        let fmt = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
        var gained = 0
        for name in ["ko","en","ja","brief","empty"] {
            var samples = [Int16](repeating:0,count:4096)
            if name != "empty" {
                let bytes = try Data(contentsOf:URL(fileURLWithPath:"build/endpoint-\(name).pcm"))
                samples += bytes.withUnsafeBytes { Array($0.bindMemory(to:Int16.self)) }
            }
            samples += [Int16](repeating:0,count:16000)
            let smart = TurnDetector(), fallback = TurnDetector(enabled:false)
            var old = [Int](), new = [Int](), probabilities = [Float]()
            for i in stride(from:0,to:samples.count,by:320) {
                let n = min(320,samples.count-i)
                let pcm = AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:UInt32(n))!
                pcm.frameLength = UInt32(n)
                samples.withUnsafeBufferPointer { pcm.int16ChannelData![0].update(from:$0.baseAddress!+i,count:n) }
                let time = (i+n)/16
                if fallback.boundary(pcm) { old.append(time) }
                if smart.boundary(pcm) {
                    precondition(smart.quiet >= 0.26)
                    new.append(time)
                    probabilities.append(smart.completion)
                }
            }
            print(name,"ms",old,new,"scores",probabilities,"predictions",smart.predictions,"early",smart.advanced)
            precondition(smart.available && !fallback.available)
            if name=="empty" { precondition(new.isEmpty && old.isEmpty && smart.predictions==0) }
            else {
                precondition(!old.isEmpty && old.count == new.count)
                for (a,b) in zip(old,new) { precondition(b <= a && a-b <= 220) }
                if name=="brief" { precondition(old == new) }
                gained += smart.advanced
            }
        }
        precondition(gained > 0)
        var pause = MicPause()
        for _ in 0..<55 { precondition(!pause.boundary(rms:0.07,duration:0.02)) }
        for _ in 0..<18 { precondition(!pause.boundary(rms:0,duration:0.02,completed:false)) }
        precondition(!pause.boundary(rms:0.07,duration:0.02,completed:true))
        print("PASS silent, brief, model unavailable, incomplete pause and completed turns")
    }
}
