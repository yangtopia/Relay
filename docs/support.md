# Relay 설치와 지원

## 설치

Apple Silicon 탑재 Mac과 macOS 26 이상이 필요합니다. [GitHub Releases](https://github.com/yangtopia/Relay/releases/latest)에서 Relay 앱 ZIP을 받아 압축을 풀고 Relay를 응용 프로그램 폴더로 옮기세요. App Store에서 설치했다면 이 단계가 필요 없습니다. 처음 수신 또는 송신할 때 화면의 지시에 따라 언어팩과 권한을 확인하세요.

**자막만 사용하려면** 시스템 자막의 수신을 켜세요. 브라우저나 영상 앱을 바꿔도 계속 표시됩니다.

## 통역 음성을 보내기 위한 첫 설정

다른 앱에서 통역 음성을 마이크 입력으로 받으려면 BlackHole 2ch를 Mac에 한 번 설치해야 합니다. 자막과 음성 미리 듣기는 드라이버 없이도 작동합니다.

1. **GitHub 배포판**에서는 마이크 통역 카드 오른쪽 아래의 **설치…**를 누릅니다. Relay가 제작사에서 공식 패키지를 받고 SHA-256과 macOS 서명을 확인합니다. 장치가 이미 있으면 설치 버튼 대신 초록색 체크 표시가 보입니다.
2. macOS 설치 창에서 설치를 승인하고 안내에 따라 재시동하세요. 관리자 암호는 macOS에서만 입력합니다. 설치 파일 검증에 실패했거나 App Store용 빌드를 사용 중이면 [제작사 홈페이지](https://existential.audio/blackhole/)에서 2ch를 별도로 설치하세요.
3. Relay에서 필요하면 **다시 확인**을 누르세요. 시스템 입력은 실제 마이크로 두고, 통화 앱의 마이크만 **BlackHole 2ch**로 선택하면 됩니다.

<img src="screenshots/driver-install.png" width="560" alt="BlackHole이 없을 때 GitHub 배포판의 마이크 통역 카드 아래에 보이는 설치 버튼">

위 화면은 가상 마이크가 없는 상태를 재현한 예시입니다. 드라이버는 Relay와 별도로 설치되므로 앱을 삭제해도 남습니다. 필요하면 [제작사의 제거 절차](https://github.com/ExistentialAudio/BlackHole#uninstallation-instructions)를 따르세요.

## 자주 묻는 질문

**Google Meet에 번역 음성이 들리지 않아요.** Mac의 기본 마이크는 실제 마이크로 두고 통화 앱의 마이크만 BlackHole 2ch로 선택하세요. [Google Meet 설정 순서](../README.md#google-meet-설정)를 확인하세요. 이어폰을 사용하면 상대방의 소리가 내 마이크로 다시 들어갈 가능성이 줄어듭니다.

**자막이 보이지 않아요.** 미리 보기로 표시를 확인하고 시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 녹음에서 Relay가 허용되어 있는지 확인하세요. 말풍선은 수신 시작 시 포인터가 있던 화면을 분석합니다. 보호된 콘텐츠는 캡처가 제한될 수 있습니다.

**언어가 자꾸 바뀌어요.** 수신을 끄고 원어를 사용 중인 언어로 고정한 후 다시 켜세요.

**창이나 아이콘을 찾을 수 없어요.** ⌃⌥⌘R로 창을 불러오세요. 시스템 설정 → 메뉴 막대 → 메뉴 막대에서 허용에서 Relay를 확인하세요.

**문제가 계속되나요?** [GitHub에 이슈를 작성](https://github.com/yangtopia/Relay/issues/new)하면서 macOS 버전, Relay 버전과 재현 순서를 알려 주세요. 계정 정보, 녹음, 실제 회의 화면이나 대화는 제외하세요.

[개인정보 처리방침](privacy.md) · [Relay 소개](../README.md)
