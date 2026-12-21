import AppKit

// Keep the main actor synchronous. No channel worker can start capture
// before this test explicitly cancels it.
@main struct TrayTest {
    @MainActor static func main() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:240,height:180),
                              styleMask:[.titled,.closable,.miniaturizable],
                              backing:.buffered,defer:false)
        let receive = Channel(mic:false), send = Channel(mic:true)
        let tray = Tray()
        tray.receive = receive
        tray.send = send
        tray.attach(window)
        let close = window.standardWindowButton(.closeButton)!
        precondition(close.target === tray && close.action == #selector(Tray.hide))
        precondition(window.standardWindowButton(.miniaturizeButton)?.target !== tray)
        let menu = NSMenu()
        let hasDevice = Devices.loop != nil
        receive.toggle()
        if hasDevice { send.toggle() }
        let rx = receive.generation, tx = send.generation
        for _ in 0..<3 {
            window.orderFrontRegardless()
            precondition(window.isVisible)
            close.performClick(nil)
            precondition(!window.isVisible)
            precondition(receive.active && send.active == hasDevice)
            precondition(receive.generation == rx && send.generation == tx)
            tray.menuNeedsUpdate(menu)
            precondition(menu.item(withTitle:"시스템 자막 끄기")?.state == .on)
            if hasDevice { precondition(menu.item(withTitle:"마이크 송신 끄기")?.state == .on) }
        }
        tray.performKey(1)
        precondition(!receive.active && send.active == hasDevice)
        tray.stopAll()
        tray.menuNeedsUpdate(menu)
        precondition(!send.active && !receive.active)
        precondition(menu.item(withTitle:"모두 중지")?.isEnabled == false)
        print("PASS hide preserves channel sessions and menu states. BlackHole present:",hasDevice)
    }
}
