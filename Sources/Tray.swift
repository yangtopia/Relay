import SwiftUI
import Carbon

@MainActor final class Tray: NSObject, ObservableObject, NSMenuDelegate {
    weak var window: NSWindow?
    var receive: Channel?
    var send: Channel?
    private var registrations: [EventHotKeyRef] = []
    @Published var conflicts: [String] = []
    private var statusItem: NSStatusItem?
    func attach(_ w: NSWindow) {
        window = w
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton] {
            w.standardWindowButton(kind)?.target = self
            w.standardWindowButton(kind)?.action = #selector(hide)
        }
    }
    func configure(_ receive: Channel, _ send: Channel) {
        guard self.receive == nil else { return }
        self.receive = receive
        self.send = send
        let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        let menu = NSMenu(title:"Relay")
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
        refresh()
        // Targeted key events within Relay can bypass Carbon's system hotkeys.
        NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard event.modifierFlags.intersection([.command,.control,.option,.shift]) == [.command,.control,.option],
                  let i = [kVK_ANSI_S,kVK_ANSI_M,kVK_ANSI_R].firstIndex(of:Int(event.keyCode)) else { return event }
            if !event.isARepeat { self?.performKey(UInt32(i+1)) }
            return nil
        }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, key.signature == 0x524C4159 else { return OSStatus(eventNotHandledErr) }
            let tray = Unmanaged<Tray>.fromOpaque(context).takeUnretainedValue()
            let id = key.id
            Task { @MainActor in tray.performKey(id) }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), nil)
        for (i, pair) in [(kVK_ANSI_S,"S"),(kVK_ANSI_M,"M"),(kVK_ANSI_R,"R")].enumerated() {
            var ref: EventHotKeyRef?
            let key = EventHotKeyID(signature:0x524C4159,id:UInt32(i+1))
            let result = RegisterEventHotKey(UInt32(pair.0), UInt32(controlKey | optionKey | cmdKey), key, GetApplicationEventTarget(), 0, &ref)
            if result == noErr, let ref { registrations.append(ref) }
            else { conflicts.append(pair.1) }
        }
    }
    func performKey(_ id: UInt32) {
        switch id {
        case 1: receive?.toggle()
        case 2: send?.toggle()
        default: if window?.isVisible == true && window?.isMiniaturized == false { hide() } else { show() }
        }
    }
    // Keep the same icon in the status area, including while the window is open.
    func refresh() {
        guard let button = statusItem?.button, let receive, let send else { return }
        let icon = NSApp.applicationIconImage!
        let rx = receive.active, tx = send.active
        let label = "Relay · 자막 " + (rx ? "켬" : "끔") + " · 마이크 송신 " + (tx ? "켬" : "끔")
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.image = NSImage(size:NSSize(width:20,height:20),flipped:false) { _ in
            icon.draw(in:NSRect(x:-1,y:-1,width:22,height:22))
            for (active, y, color) in [(rx,CGFloat(2),NSColor.systemMint),(tx,CGFloat(12),NSColor.systemOrange)] where active {
                let dot = NSBezierPath(ovalIn:NSRect(x:13,y:y,width:6,height:6))
                NSColor.black.setStroke()
                dot.lineWidth = 1.5
                dot.stroke()
                color.setFill()
                dot.fill()
            }
            return true
        }
    }
    func menuNeedsUpdate(_ menu:NSMenu) {
        guard let receive, let send else { return }
        menu.removeAllItems()
        func add(_ title:String,_ action:Selector?,key:String = "",enabled:Bool = true,checked:Bool = false) {
            let item = menu.addItem(withTitle:title,action:action,keyEquivalent:key)
            item.target = self
            if !key.isEmpty && key != "q" { item.keyEquivalentModifierMask = [.control,.option,.command] }
            item.state = checked ? .on : .off
            item.isEnabled = enabled && action != nil
        }
        add("Relay 열기",#selector(openPanel),key:"r")
        menu.addItem(.separator())
        add(receive.active ? "시스템 자막 끄기" : "시스템 자막 켜기",#selector(toggleReceive),key:"s",checked:receive.active)
        add(send.active ? "마이크 송신 끄기" : "마이크 송신 켜기",#selector(toggleSend),key:"m",checked:send.active)
        add("이전 문장 표시",#selector(toggleHistory),checked:receive.showPrevious)
        if !conflicts.isEmpty { add("단축키 충돌 · " + conflicts.joined(separator:", "),nil) }
        menu.addItem(.separator())
        add("모두 중지",#selector(stopAll),enabled:receive.active || send.active)
        add("Relay 종료",#selector(quit),key:"q")
    }
    @objc private func openPanel() { show() }
    @objc private func toggleReceive() { performKey(1) }
    @objc private func toggleSend() { performKey(2) }
    @objc private func toggleHistory() { receive?.showPrevious.toggle() }
    @objc func stopAll() { receive?.stop(); send?.stop() }
    @objc private func quit() { NSApp.terminate(nil) }

    // Show the controls at the actual menu bar location on explicit collapse.
    func collapse() {
        hide()
        DispatchQueue.main.async { [weak self] in
            guard let button = self?.statusItem?.button, button.window?.isVisible == true else { return }
            button.performClick(nil)
        }
    }
    @objc func hide() {
        if window == nil, let w = NSApp.windows.first(where:{ $0.title == "Relay" }) { attach(w) }
        window?.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }
    func show() {
        NSApp.setActivationPolicy(.regular)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
}

struct WindowHook: NSViewRepresentable {
    let tray: Tray
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { if let w = view.window { tray.attach(w) } }
    }
}
