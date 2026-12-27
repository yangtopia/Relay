import Foundation

// Access from one owning actor only. pyannote slots describe a local
// window and must never be used directly as persistent speaker numbers.
final class SpeechActivity {
    private var model:AudioModel?
    private var unavailable = false

    struct Window {
        let frames:[Float]
        let samples:Int
        var count:Int { frames.count / 7 }
        func center(_ i:Int) -> Int { 495 + i * 270 }
        // Class order: silence, three singletons, then pairs 01, 02, 12.
        func joint(_ i:Int) -> Float {
            let j = i*7
            return frames[j+4]+frames[j+5]+frames[j+6]
        }
        // Expected simultaneous speech in the *new* block only. The older
        // audio helps the model distinguish voices but must never trigger a split.
        func overlap(tail n:Int) -> (seconds:Float, peak:Float) {
            var total:Float = 0, peak:Float = 0
            for i in 0..<count where center(i)>=samples-n {
                let p = joint(i)
                total += p
                peak = max(peak,p)
            }
            return (total * (270.0/16000),peak)
        }
        func dominant(ending end:Int) -> Int? {
            let left = end-7_200
            guard left>=0, end<=samples else { return nil }
            var score = [Float](repeating:0,count:3)
            for i in 0..<count where center(i)>=left && center(i)<end {
                for k in 0..<3 { score[k] += frames[i*7+1+k] }
            }
            guard let best=score.indices.max(by:{ score[$0]<score[$1] }),
                  score[best]>=6, 2*score[best]>score.reduce(0,+)+2 else { return nil }
            return best
        }
        // Pool clean runs for the current local speaker. Ignore short
        // flashes and any frames shared with another voice.
        func isolated(_ pcm:Data, speaker:Int, fromSample:Int) -> Data? {
            var first:Int?
            var clean = Data()
            for i in 0...count {
                if i<count && center(i)>=fromSample && frames[i*7+1+speaker]>0.60 {
                    if first == nil { first=i }
                    continue
                }
                if let a=first, i-a>=7 {
                    let from = max(fromSample,center(a)-135)
                    let to = min(samples,center(i-1)+135)
                    clean.append(pcm.subdata(in:from*2..<to*2))
                }
                first=nil
            }
            return clean.count>=9_600 ? Data(clean.suffix(80_000)) : nil
        }
    }

    func analyze(_ pcm:Data) -> Window? {
        guard !unavailable, (16_000...320_000).contains(pcm.count) else { return nil }
        do {
            if model == nil {
                let worker = AudioModel()
                try worker.start("Activity")
                model = worker
            }
            guard let model else { return nil }
            try model.send(pcm,limit:320_000)
            let n = try model.read(4,timeout:1800).withUnsafeBytes { Int($0.loadUnaligned(as:UInt32.self)) }
            guard (1...600).contains(n) else { throw Problem("잘못된 발화 구간입니다.") }
            let bytes = try model.read(n*28,timeout:500)
            return Window(frames:bytes.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) },samples:pcm.count/2)
        } catch {
            stop()
            unavailable = true
            return nil
        }
    }
    func stop() {
        model?.stop()
        model = nil
        unavailable = false
    }
}
