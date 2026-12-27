import SwiftUI
import Translation

private struct SettingRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title:String, @ViewBuilder content:@escaping () -> Content) {
        self.title = title
        self.content = content
    }
    var body: some View {
        HStack(spacing:12) {
            Text(title).frame(width:86,alignment:.leading)
            content()
        }.frame(minHeight:24)
    }
}

struct ChannelView: View {
    @ObservedObject var channel: Channel
    @AppStorage("captionOpacity") private var opacity = CaptionView.defaultOpacity
    @AppStorage("size") private var size = 26.0
    @AppStorage("bubbleFontSize") private var bubbleSize = 26.0
    @AppStorage("englishVoice") private var speaker = EnglishVoice.heart.rawValue
    @AppStorage("englishRate") private var rate = 1.04
    @StateObject private var preview = VoicePreview()
    @State private var installed = Devices.loop != nil
    #if !APP_STORE
    @State private var downloading = false
    @State private var installMessage: String?
    private func installDriver() {
        guard !downloading else { return }
        installed = Devices.loop != nil
        guard !installed else { return }
        downloading = true
        installMessage = nil
        Task {
            defer { downloading = false }
            do {
                let file = try await BlackHoleInstaller.download()
                installed = Devices.loop != nil
                guard !installed else { return }
                try await NSWorkspace.shared.open(file, configuration:NSWorkspace.OpenConfiguration())
                installMessage = "설치 창에서 진행한 뒤 안내에 따라 Mac을 재시동하세요."
            } catch { installMessage = error.localizedDescription }
        }
    }
    #endif
    private var mic: Bool { channel.mic }
    private var accent: Color { mic ? Color(red:0.55,green:0.35,blue:0.92) : Color(red:0.01,green:0.59,blue:0.52) }
    private var status: String {
        let language = channel.active && channel.automatic ? channel.detected : ""
        let who = channel.speakerNumber.map { "화자 \($0)" } ?? ""
        return [language,who,channel.status].filter { !$0.isEmpty }.joined(separator:" · ")
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:12) {
                Image(systemName:mic ? "mic.fill" : "captions.bubble.fill")
                    .font(.system(size:18,weight:.medium)).foregroundStyle(accent)
                    .frame(width:38,height:38).background(accent.opacity(0.12),in:RoundedRectangle(cornerRadius:11))
                    .accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    Text(mic ? "마이크 통역" : "시스템 자막").font(.system(size:15,weight:.semibold))
                    HStack(spacing:5) {
                        Circle().fill(channel.error ? Color.red : channel.active ? accent : Color.secondary.opacity(0.45))
                            .frame(width:6,height:6)
                        Text(status).foregroundStyle(channel.error ? Color.red : .secondary)
                            .font(.callout).lineLimit(2).help(status)
                    }
                }
                Spacer(minLength:6)
                Toggle(mic ? "송신" : "수신",isOn:Binding(get:{channel.active},set:{_ in channel.toggle()}))
                    .toggleStyle(.switch).fontWeight(.medium)
                    .help(mic ? "한국어를 번역해 BlackHole 2ch로 보냅니다." : "Mac에서 재생 중인 소리를 한국어로 번역합니다.")
            }
            if channel.error {
                Button(mic ? "마이크 설정 열기…" : "화면 및 시스템 오디오 녹음 설정 열기…") {
                    let pane = mic ? "Privacy_Microphone" : "Privacy_ScreenCapture"
                    NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?" + pane)!)
                }
                .controlSize(.small)
            }
            Divider().padding(.vertical,2)
            if mic { microphone } else { captions }
            if !channel.original.isEmpty {
                Divider()
                VStack(alignment:.leading,spacing:3) {
                    Text(channel.original).foregroundStyle(.secondary).lineLimit(1)
                    Text(channel.translated).fontWeight(.medium).lineLimit(2)
                }.textSelection(.enabled)
            }
        }
        .padding(.horizontal,19).padding(.vertical,17)
        .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:18))
        .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(.primary.opacity(0.07)))
        .tint(accent)
        .background {
            if let request = channel.download {
                Color.clear.translationTask(request.config) { session in
                    await channel.prepare(request, session: session)
                }.id(request.id)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in installed = Devices.loop != nil }
    }

    @ViewBuilder private var captions: some View {
        SettingRow("번역 언어") {
            Picker("원어",selection:$channel.language) {
                Text("자동 · 영/일").tag("auto")
                ForEach(["en_US","ja_JP","zh_CN","fr_FR","de_DE","es_ES","it_IT","pt_BR"],id:\.self) { code in
                    Text(Locale(identifier:"ko").localizedString(forLanguageCode:String(code.prefix(2))) ?? code).tag(code)
                }
            }.labelsHidden().frame(width:116,alignment:.leading).disabled(channel.active)
            Image(systemName:"arrow.right").foregroundStyle(.secondary)
            Text("한국어").frame(width:80,alignment:.leading)
            Spacer()
            Button {
                if channel.separate {
                    channel.overlay.show("내일 회의는 몇 시에 시작하나요?",preview:true)
                    channel.otherOverlay.show("오전 열 시에 시작해요.",preview:true)
                } else {
                    channel.overlay.show(channel.showPrevious ? "다들 잘 들리시나요? 그럼 회의를 시작하겠습니다." : "그럼 회의를 시작하겠습니다.",preview:true)
                }
            } label: { Label("미리 보기",systemImage:"eye").frame(minWidth:78) }
            .accessibilityLabel("자막 미리 보기")
        }
        SettingRow("동시 발화") {
            Toggle("두 음성 분리",isOn:$channel.separate)
                .toggleStyle(.switch).controlSize(.small).disabled(channel.active)
                .help("수신을 끄고 바꿀 수 있어요. 겹친 두 목소리를 2.5초씩 분리해 좌우에 표시합니다. 얼굴 추적은 쉽니다.")
            if channel.separate {
                Toggle("Core ML",isOn:$channel.useCoreML).controlSize(.small).disabled(channel.active)
                    .help("지원되는 연산에 Core ML을 사용합니다. 기기에 따라 느려질 수 있습니다.")
            }
            Spacer()
            Text(channel.separate ? "좌우 고정 · 2.5초 단위" : "겹치는 대화용 · 실험적 기능")
                .font(.callout).foregroundStyle(.secondary)
        }
        SettingRow("표시 방식") {
            Picker("표시 방식",selection:$channel.bubbles) {
                Text("하단 자막").tag(false)
                Text("말풍선").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width:190,alignment:.leading).disabled(!channel.canChangeMode)
            .help(channel.separate ? "두 음성을 좌우 말풍선에 따로 표시합니다." : "말풍선은 화면에서 화자의 입 움직임을 분석합니다.")
            Spacer()
            Toggle("이전 문장 표시",isOn:$channel.showPrevious)
                .toggleStyle(.switch).controlSize(.small)
                .help("같은 화자의 직전 문장을 현재 자막 위에 흐리게 표시합니다.")
        }
        SettingRow("표시 시점") {
            Picker("표시 시점",selection:$channel.sentenceFirst) {
                Text("문장 우선").tag(true)
                Text("실시간").tag(false)
            }.labelsHidden().pickerStyle(.segmented).frame(width:190,alignment:.leading)
            Spacer()
            Text(channel.sentenceFirst ? "문장이 끝나면 표시" : "말하는 동안 계속 갱신")
                .font(.callout).foregroundStyle(.secondary)
        }.help("문장 우선은 말이 길어지면 구절 단위로 표시합니다. 마이크 송신에는 영향을 주지 않습니다.")
        SettingRow("글자 크기") {
            Slider(value:channel.bubbles ? $bubbleSize : $size,in:18...42,step:2)
                .accessibilityLabel(channel.bubbles ? "말풍선 글자 크기" : "하단 자막 글자 크기")
            value("\(Int(channel.bubbles ? bubbleSize : size)) pt")
        }.onChange(of:channel.bubbles ? bubbleSize : size) { _, value in channel.overlay.setFontSize(value); channel.otherOverlay.setFontSize(value) }
        SettingRow("배경 불투명도") {
            Slider(value:$opacity,in:0...100,step:5).accessibilityLabel("자막 배경 불투명도")
            value("\(Int(opacity))%")
        }.onChange(of:opacity) { _, value in channel.overlay.setOpacity(value); channel.otherOverlay.setOpacity(value) }
    }

    private func value(_ string:String) -> some View {
        Text(string).monospacedDigit().foregroundStyle(.secondary).frame(width:50,alignment:.trailing)
    }

    @ViewBuilder private var microphone: some View {
        SettingRow("번역 언어") {
            Text("한국어").frame(width:116,alignment:.leading)
            Image(systemName:"arrow.right").foregroundStyle(.secondary)
            Picker("송신 언어",selection:$channel.target) {
                Text("영어").tag("en")
                Text("일본어").tag("ja")
            }.labelsHidden().frame(width:100,alignment:.leading).disabled(channel.active || preview.busy)
            Spacer()
            Button { preview.play(language:channel.target) } label: {
                Label(preview.busy ? "중지" : "미리 듣기",systemImage:preview.busy ? "stop.fill" : "play.fill").frame(minWidth:78)
            }.disabled(channel.active)
        }
        .onChange(of:channel.active) { _, active in if active { preview.stop() } }
        .onDisappear { preview.stop() }
        SettingRow("음색") {
            if channel.target == "ja" {
                Text("Kyoko · macOS").foregroundStyle(.secondary)
            } else {
                Picker("음색",selection:$speaker) {
                    ForEach(EnglishVoice.allCases,id:\.rawValue) { voice in
                        Text(voice.title).tag(voice.rawValue)
                    }
                }.labelsHidden().frame(width:190,alignment:.leading).disabled(channel.active || preview.busy)
            }
            Spacer()
        }
        SettingRow("말하기 속도") {
            Slider(value:$rate,in:0.85...1.20,step:0.01).disabled(preview.busy).accessibilityLabel("말하기 속도")
            value(String(format:"%.2f×",rate))
        }
        if let message = preview.message { Text(message).foregroundStyle(.red) }
        HStack(spacing:6) {
            Image(systemName:installed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(installed ? Color.green : Color.orange)
            if installed {
                Text("통화 앱의 마이크를 **BlackHole 2ch**로 선택하세요.").foregroundStyle(.secondary)
            } else {
                Text("송신에는 BlackHole 2ch가 필요합니다.").foregroundStyle(.secondary)
                Spacer()
                #if !APP_STORE
                Button(downloading ? "확인 중…" : "설치…") { installDriver() }
                    .controlSize(.small).disabled(downloading)
                    .help("Existential Audio에서 BlackHole 2ch를 받아 확인하고 macOS 설치 창을 엽니다.")
                #endif
                Button("다시 확인") { installed = Devices.loop != nil }.controlSize(.small)
            }
        }.font(.callout).padding(.top,2)
        .help("Mac 입력에는 실제 마이크를 유지하고 출력은 이어폰을 권장합니다.")
        #if !APP_STORE
        if !installed, let installMessage {
            Text(installMessage).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        #endif
    }
}

struct RelayPanel: View {
    @ObservedObject var receive: Channel
    @ObservedObject var send: Channel
    @ObservedObject var tray: Tray
    @State private var privacy = false
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:10) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:42,height:42)
                    .accessibilityHidden(true)
                Text("Relay").font(.system(size:25,weight:.bold,design:.rounded))
                Spacer()
                Button { tray.stopAll() } label: { Label("모두 중지",systemImage:"stop.fill") }
                    .disabled(!receive.active && !send.active)
            }
            ChannelView(channel:receive)
            ChannelView(channel:send)
            HStack(spacing:15) {
                ForEach([("자막","S"),("송신","M"),("창","R")],id:\.1) { label,key in
                    HStack(spacing:5) {
                        Text(label)
                        Text("⌃⌥⌘" + key).monospaced().padding(.horizontal,5).padding(.vertical,3)
                            .background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:5))
                    }.foregroundStyle(tray.conflicts.contains(key) ? Color.orange : .secondary)
                }
                Spacer()
                Button { privacy.toggle() } label: { Label("기기 내 처리",systemImage:"lock") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .popover(isPresented:$privacy) {
                        VStack(alignment:.leading,spacing:10) {
                            Text("개인정보 처리 안내").font(.headline)
                            Text("자막은 시스템 소리를, 말풍선은 화면 속 얼굴과 입 움직임도 분석합니다. 마이크 통역은 한국어 음성을 번역해 BlackHole로 보냅니다.")
                            Text("Relay는 인식과 번역을 이 Mac에서 처리합니다. 녹음과 영상은 저장하지 않으며 최근 문장은 다음 시작 또는 앱 종료까지 창에 남습니다. 통화 앱으로 전달된 음성은 해당 앱의 정책을 따릅니다.")
                        }.padding(18).frame(width:310)
                    }
            }.font(.callout).padding(.horizontal,4)
        }
        .padding(.horizontal,20).padding(.bottom,18).padding(.top,15)
        .frame(width:560).background(Color(nsColor:.windowBackgroundColor).overlay(.primary.opacity(0.035)))
    }
}

#if !SCREENSHOTS
@MainActor final class RelayDelegate: NSObject, NSApplicationDelegate {
    let receive = Channel(mic:false)
    let send = Channel(mic:true)
    let tray = Tray()

    func applicationDidFinishLaunching(_ notification: Notification) {
        tray.configure(receive,send)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard tray.window != nil else { return true }
        tray.show()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) { tray.stopAll() }
}

@main struct RelayApp: App {
    @NSApplicationDelegateAdaptor(RelayDelegate.self) private var controller
    var body: some Scene {
        // A single SwiftUI Window scene can terminate the entire app as
        // soon as the last window is ordered out. Keep the app resident.
        WindowGroup("Relay",id:"main") {
            RelayPanel(receive:controller.receive,send:controller.send,tray:controller.tray)
                .background(WindowHook(tray:controller.tray))
        }.windowResizability(.contentSize).windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing:.newItem) {}
            CommandGroup(replacing:.saveItem) {
                Button("창 닫기") { controller.tray.hide() }.keyboardShortcut("w")
            }
        }
    }
}
#endif
