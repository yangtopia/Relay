import AVFoundation
import Speech

// Exercise the production reconnect logic without opening a microphone,
// playing speech, changing the system route or sending audio to BlackHole.
@MainActor private final class Driver: MicDriver {
    var running = false
    var attempts = 0
    var shouldThrow = false
    var send: (@Sendable (AVAudioPCMBuffer) -> Void)?
    var notify: (@Sendable () -> Void)?
    func start(buffer:@escaping @Sendable (AVAudioPCMBuffer) -> Void,
               changed:@escaping @Sendable () -> Void) throws {
        precondition(!running)
        attempts += 1
        send = buffer
        notify = changed
        if shouldThrow { throw Problem("Simulated input route unavailable") }
        running = true
    }
    func stop() { running = false }
    static func silence(_ rate:Double = 24000) -> AVAudioPCMBuffer {
        let f = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1)!
        let pcm = AVAudioPCMBuffer(pcmFormat:f,frameCapacity:2048)!
        pcm.frameLength = 2048
        memset(pcm.floatChannelData![0],0,2048*MemoryLayout<Float>.size)
        return pcm
    }
}

@main @MainActor struct MicReconnect {
    private static func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by:.seconds(6))
        while !condition() {
            precondition(ContinuousClock.now < deadline, "Timed out waiting for input state")
            try await Task.sleep(for:.milliseconds(15))
        }
    }

    static func main() async throws {
        let format = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
        var failures = 0
        var states = [MicConnection.State]()
        var device: AudioObjectID = 1
        var drivers = [Driver]()
        let feed = Feed(format) { _ in failures += 1 }
        let mic = MicConnection(feed:feed,report:{states.append($0)},makeDriver:{
            let driver = Driver()
            drivers.append(driver)
            return driver
        },input:{device},validate:{ if $0 == 99 { throw Problem("Loopback") } })
        mic.start()
        let first = drivers[0]
        let oldChange = first.notify!, oldBuffer = first.send!
        precondition(states == [.connecting] && first.running)
        first.send?(Driver.silence(48000))
        try await wait { states.last == .listening }
        first.notify?()
        try await Task.sleep(for:.milliseconds(80))
        precondition(states == [.connecting,.listening])
        first.running = false
        for _ in 0..<6 { oldChange() }
        try await wait { states.last == .reconnecting }
        try await wait { first.attempts == 2 }
        oldBuffer(Driver.silence(48000))
        oldChange()
        try await Task.sleep(for:.milliseconds(75))
        precondition(states.last == .reconnecting && first.attempts == 2)
        first.send?(Driver.silence())
        try await wait { states.last == .listening }
        precondition(feed.queue.sync { feed.converter?.inputFormat.sampleRate == 24000 })
        for _ in 0..<16 {
            first.send?(Driver.silence())
            try await Task.sleep(for:.milliseconds(80))
        }
        precondition(first.attempts == 2 && first.running && states.count == 4)
        print("PASS 48 → 24 kHz, harmless notification, duplicate notifications, stale tap and silence")

        // No notification, engine claims to be running but stops producing buffers.
        try await wait { states.last == .reconnecting }
        try await wait { drivers.count == 2 }
        drivers[1].send?(Driver.silence())
        try await wait { states.last == .listening }
        device = 2
        try await wait { !drivers[1].running }
        try await wait { drivers.count == 3 }
        drivers[2].send?(Driver.silence(44100))
        try await wait { states.last == .listening }
        precondition(feed.queue.sync { feed.converter?.inputFormat.sampleRate == 44100 })
        device = 99
        drivers[2].notify?()
        try await wait { failures == 1 }
        precondition(drivers.allSatisfy { !$0.running })
        mic.stop()
        print("PASS stalled input, device change and rejection of the loopback route")

        device = 1
        let startup = Driver()
        let session = MicConnection(feed:feed,report:{states.append($0)},makeDriver:{startup},
                                    input:{device},validate:{_ in})
        session.start()
        try await wait { startup.attempts == 2 }
        precondition(states.last == .reconnecting)
        startup.send?(Driver.silence())
        try await wait { states.last == .listening }
        startup.running = false
        startup.notify?()
        try await wait { states.last == .reconnecting }
        session.stop()
        startup.send?(Driver.silence())
        startup.notify?()
        try await Task.sleep(for:.milliseconds(750))
        precondition(!startup.running && startup.attempts == 2 && states.last == .reconnecting)
        print("PASS no first buffer, cancellation during retry, late callbacks after stop")

        let broken = Driver()
        broken.shouldThrow = true
        let limit = MicConnection(feed:feed,report:{states.append($0)},makeDriver:{broken},
                                  input:{device},validate:{_ in})
        limit.start()
        try await wait { failures == 2 }
        precondition(broken.attempts == 5 && !broken.running)
        limit.stop()
        print("PASS retry limit, no endless restarts")
    }
}
