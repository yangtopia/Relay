# Relay 0.6.1 영어 자막 검증 기록

같은 표본으로 진행한 [0.7.0부터 1.0.0까지의 검사 기록](validation/README.md)에서 발화 종료와 화자 인식, 동시 발화 분리 결과를 확인할 수 있습니다.

2026년 12월 27일 Apple Silicon Mac에서 유튜브에 공개된 MIT OpenCourseWare 강의 100개를 순서대로 검사했습니다. 같은 영상은 한 번만 집계했습니다. 자막 수정 과정에서 중복으로 들어간 31단어와 확정되지 않은 감탄사 1개를 발견했고, 0.6.1에서 그 네 구간을 다시 검사해 중복과 불필요한 추가가 사라지는 것을 확인했습니다.

[100회 전체 기록 CSV](youtube-100.csv) · [검증 코드](../Tests/VideoStudy) · [배포판](https://github.com/yangtopia/Relay/releases/tag/v0.6.1)

## 검사 범위

- 22개 영어 강좌에서 영상당 16.00~26.18초씩 총 2,124.54초를 검사했습니다. MIT 강의 페이지의 유튜브 ID와 공식 다운로드 링크, WebVTT 자막을 대조했습니다. ID와 음성 구간의 SHA-256은 모두 달랐습니다.
- 선정한 MIT 강좌의 사이트맵에서 추린 강의 후보 주소 1,049개를 정렬한 뒤 Python 난수 시드 `139851113096198`로 섞었습니다. 유튜브 ID, 다운로드 가능한 원본, 시각이 있는 영어 자막을 갖춘 자료에서 서로 다른 영상 100개를 순서대로 채택했습니다. 영상별 시드는 위 숫자 뒤에 영상 ID를 붙인 문자열입니다.
- 도입부 105초 이후부터 마지막 자막을 기준으로 70초 전까지를 시작점 후보로 삼고, 자막에 음악·박수 등 비언어적 소리 표시가 없는 문장 구간에서 무작위 추출했습니다. 기준 자막을 구할 수 있는 영어 강의에 한정한 결과입니다. 다른 장르나 일본어, 여러 사람이 동시에 말하는 상황까지 대표하지 않습니다.
- FFmpeg로 공식 원본의 해당 구간을 16kHz 모노 PCM으로 변환하고 80ms씩 4배속으로 Relay에 공급했습니다. 영어 고정, 문장 우선, 기기 내 음성 인식과 한국어 번역, 자막 이력 처리를 사용했습니다. 브라우저 화면과 스피커를 직접 캡처하지 않았습니다. 화자와 얼굴 일치율, Google Meet 송신 속도, 번역의 의미 정확도는 별도 평가가 필요합니다.

## 회차별 개선 방식

1. 매회 직전 회차의 계수로 새 영상의 자막을 생성했습니다. 첫 회차는 기존 글자 수 비율로 시작했습니다. 기준 자막은 인식과 번역을 마친 다음 평가할 때만 썼습니다.
2. 공식 영어 자막과 인식 원문, 자막으로 보낸 원문의 단어 차이를 확인했습니다. 한글 포함 여부, 공백과 연속된 점, 문장 정정 횟수도 집계했습니다.
3. 단어 시각이 없는 경우에 대비해 구절 끝 시각을 추정했습니다. 글자 수 비율에 단어 수 비율, 모음 묶음 비율, 내부 구두점, 시작과 끝의 여백을 반영했습니다. 최종 인식기가 돌려준 단어 시각 4,200개와 공식 자막의 구간 경계 3,850개를 별도로 비교했습니다. 자막 경계는 같은 영상 안의 여러 길이 구간에서 반복 측정한 값입니다.
4. 추정값과 기준의 초 단위 차이에 Huber 손실을 적용했습니다. 전환점은 0.35초로 정했습니다. 영상마다 공식 자막 경계에 60%, 최종 인식의 단어 시각에 40%의 가중치를 두었습니다. 두 기준 모두 근사치입니다. 실제 발화와 입 모양이 정확히 맞았는지를 나타내는 값은 아닙니다.
5. 다섯 계수를 한 번 조정한 뒤 해당 회차 손실이 줄어드는 경우에만 기록하고 다음 영상으로 진행했습니다. 100회 모두 이 조건을 충족했습니다. CSV의 `after`가 다음 행의 `before`와 같은지, 산출한 손실과 기록이 일치하는지 다시 확인했습니다. 같은 영상에 맞춘 뒤의 수치로 다음 영상의 성능을 판단하지 않았습니다.

## 결과 해석

| 시각 추정 비교 | 기존 평균 절대 오차 | 개선 평균 절대 오차 | 개선된 영상 |
| --- | ---: | ---: | ---: |
| 각 영상에 들어가기 전 직전 계수 사용 | 561.80ms | 553.59ms | 65/100 |
| 70회차 계수를 고정하고 마지막 30개에서 비교 | 609.28ms | 594.57ms | 22/30 |
| 마지막 30개 중 공식 자막 경계 기준 | 822.91ms | 810.77ms | 19/30 |
| 마지막 30개 중 인식기 단어 시각 기준 | 288.84ms | 270.26ms | 22/30 |

100개 중 34개에서는 새 영상의 오차가 증가했고 첫 회차는 같았습니다. 전체 평균 개선 폭은 8.21ms였습니다. 마지막 30개에 70회차의 값을 적용했을 때 평균 개선 폭은 14.71ms였습니다. 강좌별로 묶어 5,000번 재표집한 후자의 95% 구간은 7.37~20.76ms입니다. 동일한 강좌가 앞뒤에 등장할 수 있으므로 새 화자에 대한 일반화는 검증하지 않았습니다.

이 값은 **구절의 끝 시각을 추정할 때 생기는 오차**입니다. 실제 출력 경로에서 단어 시각 대신 추정식이 쓰인 횟수는 30개 영상에서 38회입니다. 표는 검사점 전체에 같은 식을 적용한 결과이며 자막 표시 지연이나 통역 지연은 따로 측정해야 합니다. 0.6.1은 마지막 30개 영상에 맞춰 다시 조정하지 않은 70회차 값을 사용합니다. 사용자의 음성으로 학습하거나 회의 내용을 저장하지 않습니다.

자막 갱신 825건 중 820건에 한글이 있었습니다. 나머지 5건은 재검사에서 기호, 숫자, 영문자, 약어로 확인했습니다. 빈 자막 또는 연속된 점이 나온 사례는 0건이었습니다. 한글 포함 여부만으로 번역의 정확성을 평가할 수 없습니다.

공식 자막의 영어 단어 5,686개와 비교한 음성 인식 원문의 단어 오류율은 14.53%였고, 자막 처리 후 원문의 오류율은 15.09%였습니다. 대소문자와 구두점은 정규화했고 숫자와 수식의 표기 차이도 오류에 포함했습니다. 위 수치는 **개선 과정에서 기록한 최초 100회**를 그대로 집계한 것으로, 최종 버전으로 전부 다시 측정한 수치는 아닙니다.

## 추가로 발견한 문제

- 26·31회차에서 인식기가 앞쪽 무음을 잘라내며 시작 시각이 각각 3초, 0.24초 이동했습니다. 같은 발화의 앞부분이 다시 표시됐습니다. 54회차부터 겹치는 발화와 앞 문장의 일치 여부를 함께 확인했습니다.
- 50회차는 시작과 끝이 동시에 달라지고 단어도 바뀌었습니다. 68회차부터 겹치는 구간이 충분하면 기존 자막을 수정합니다. 새로 말한 구간이 겹치지 않으면 같은 문장도 유지합니다.
- 76회차는 확정되지 않은 짧은 머뭇거림이 다음 발화에서 자막으로 남았습니다. 87회차부터 영어 미확정 추임새만 구분해 처리했습니다. 짧은 답변과 확정된 감탄사는 유지합니다.
- 마지막 수정본으로 위 네 구간을 다시 확인한 결과, 확정 원문과 표시용 원문의 단어 편집 거리가 각각 8·15·8·1에서 모두 0으로 줄었습니다. 원인 분석과 재검증에 쓴 반복 재생은 100회에 포함하지 않았습니다.

## 다시 실행하기

macOS 26 이상, Apple Silicon, Xcode와 FFmpeg, Python 3.10 이상이 필요합니다. 0.7.0부터는 처음 실행할 때 음성 모델도 내려받습니다. 영어 음성 인식 모델과 영어·한국어 번역 언어팩을 먼저 설치하세요. 저장소 루트에서 아래 명령을 실행합니다.

```sh
./test-video-study.sh 1
./test-video-study.sh 100
```

같은 작업 폴더에서는 기존 회차를 건너뛰고 지정한 총 횟수까지 이어서 실행합니다. 이미 완료한 회차보다 작은 값으로 줄일 수 없습니다. 입력과 결과는 `build/video-study` 아래에만 기록합니다. 현재 코드로 다시 실행하면 이후 반영된 수정, 버전별 인식 결과, 장치 처리 속도 때문에 최초 기록과 차이가 날 수 있습니다. 게시자의 원본과 자막은 저장소에 포함하지 않았습니다. CSV의 `page`에는 [MIT OpenCourseWare](https://ocw.mit.edu/) 강좌별 출처, `youtube`에는 영상과 시작 시각이 있습니다.

## 100회 상세 기록

시간 오차는 해당 영상을 학습하기 전의 값입니다. 조정 항목은 그 회차에서 가장 크게 바뀐 계수입니다. 손실 전후와 계수 다섯 개 전체는 CSV에 기록했습니다. 링크는 해당 회차의 유튜브 구간을 엽니다.

| 회차 | 영상 ID | 한글 포함/출력 | 기존 → 직전 회차 계수(ms) | 주요 조정 | 관찰 사항 |
| ---: | --- | ---: | ---: | --- | --- |
| 1 | [GdHqomimt8c](https://www.youtube.com/watch?v=GdHqomimt8c&t=4533s) | 7/7 | 470.4 → 470.4 | 모음 묶음 | 기준 측정 |
| 2 | [xaSL8yFgqig](https://www.youtube.com/watch?v=xaSL8yFgqig&t=1468s) | 7/7 | 299.1 → 300.9 | 문장 부호 | 오차 증가 |
| 3 | [8WhNaFsFC8I](https://www.youtube.com/watch?v=8WhNaFsFC8I&t=2956s) | 8/8 | 336.8 → 330.2 | 끝 여백 | 오차 감소 |
| 4 | [bQI0OmJPby4](https://www.youtube.com/watch?v=bQI0OmJPby4&t=2013s) | 11/11 | 898.7 → 906.2 | 시작 여백 | 오차 증가 |
| 5 | [rYz83XPxiZo](https://www.youtube.com/watch?v=rYz83XPxiZo&t=2421s) | 11/11 | 607.2 → 611.5 | 끝 여백 | 오차 증가 |
| 6 | [76O3rulk844](https://www.youtube.com/watch?v=76O3rulk844&t=2669s) | 12/12 | 383.6 → 377.3 | 끝 여백 | 오차 감소 |
| 7 | [0Va2dOLqUfM](https://www.youtube.com/watch?v=0Va2dOLqUfM&t=3896s) | 10/10 | 652.2 → 663.9 | 문장 부호 | 오차 증가 |
| 8 | [4nXw-f6NJ9s](https://www.youtube.com/watch?v=4nXw-f6NJ9s&t=2273s) | 9/9 | 450.0 → 432.3 | 문장 부호 | 오차 감소 |
| 9 | [a66tfLdr6oY](https://www.youtube.com/watch?v=a66tfLdr6oY&t=2118s) | 7/7 | 557.7 → 559.6 | 단어 수 | 오차 증가 |
| 10 | [gwa-Rh0u6bs](https://www.youtube.com/watch?v=gwa-Rh0u6bs&t=784s) | 6/6 | 505.2 → 496.0 | 끝 여백 | 오차 감소 |
| 11 | [SZlnoxak4xM](https://www.youtube.com/watch?v=SZlnoxak4xM&t=3870s) | 8/8 | 434.6 → 405.4 | 문장 부호 | 오차 감소 |
| 12 | [8C_T4iTzPCU](https://www.youtube.com/watch?v=8C_T4iTzPCU&t=623s) | 12/13 | 807.2 → 795.9 | 문장 부호 | 기호만 있는 자막 1건 |
| 13 | [Ih4s5IFphCw](https://www.youtube.com/watch?v=Ih4s5IFphCw&t=1422s) | 5/5 | 531.5 → 538.4 | 단어 수 | 오차 증가 |
| 14 | [Xa2jPbURTjQ](https://www.youtube.com/watch?v=Xa2jPbURTjQ&t=2540s) | 8/8 | 477.5 → 479.6 | 시작 여백 | 오차 증가 |
| 15 | [lHhw_SExF1M](https://www.youtube.com/watch?v=lHhw_SExF1M&t=198s) | 7/7 | 322.3 → 322.8 | 시작 여백 | 오차 증가 |
| 16 | [S6JHQ3-bsHk](https://www.youtube.com/watch?v=S6JHQ3-bsHk&t=3278s) | 4/4 | 414.4 → 395.4 | 문장 부호 | 오차 감소 |
| 17 | [6-wh6yvk6uc](https://www.youtube.com/watch?v=6-wh6yvk6uc&t=2782s) | 6/6 | 490.6 → 495.5 | 시작 여백 | 오차 증가 |
| 18 | [k3AiUhwHQ28](https://www.youtube.com/watch?v=k3AiUhwHQ28&t=2187s) | 5/5 | 586.1 → 575.5 | 단어 수 | 오차 감소 |
| 19 | [U6fI3brP8V4](https://www.youtube.com/watch?v=U6fI3brP8V4&t=1475s) | 7/7 | 2304.2 → 2368.4 | 끝 여백 | 오차 증가 |
| 20 | [WwMz2fJwUCg](https://www.youtube.com/watch?v=WwMz2fJwUCg&t=3586s) | 7/7 | 523.2 → 528.4 | 단어 수 | 오차 증가 |
| 21 | [MK_0QHbUnIA](https://www.youtube.com/watch?v=MK_0QHbUnIA&t=1392s) | 7/7 | 534.8 → 522.8 | 시작 여백 | 오차 감소 |
| 22 | [U1g_-FzqUXc](https://www.youtube.com/watch?v=U1g_-FzqUXc&t=3153s) | 9/9 | 343.8 → 325.0 | 시작 여백 | 오차 감소 |
| 23 | [dARl_gGrS4o](https://www.youtube.com/watch?v=dARl_gGrS4o&t=1663s) | 7/7 | 433.5 → 440.9 | 끝 여백 | 오차 증가 |
| 24 | [lWW54ts9Ubo](https://www.youtube.com/watch?v=lWW54ts9Ubo&t=2555s) | 10/10 | 727.7 → 718.7 | 단어 수 | 오차 감소 |
| 25 | [klz2SdQorbA](https://www.youtube.com/watch?v=klz2SdQorbA&t=2134s) | 9/9 | 317.2 → 296.7 | 모음 묶음 | 오차 감소 |
| 26 | [xrypSZU8cBE](https://www.youtube.com/watch?v=xrypSZU8cBE&t=608s) | 9/9 | 548.2 → 592.3 | 문장 부호 | 앞부분 8단어 중복 |
| 27 | [2NMtS1ecb3o](https://www.youtube.com/watch?v=2NMtS1ecb3o&t=2483s) | 10/10 | 633.6 → 638.4 | 단어 수 | 오차 증가 |
| 28 | [EmSmaW-ud6A](https://www.youtube.com/watch?v=EmSmaW-ud6A&t=728s) | 11/11 | 824.3 → 807.1 | 단어 수 | 오차 감소 |
| 29 | [OgO1gpXSUzU](https://www.youtube.com/watch?v=OgO1gpXSUzU&t=1982s) | 12/12 | 569.7 → 478.4 | 문장 부호 | 오차 감소 |
| 30 | [l1BCv3qqW4A](https://www.youtube.com/watch?v=l1BCv3qqW4A&t=2595s) | 10/11 | 708.4 → 697.0 | 시작 여백 | 숫자 자막 1건 |
| 31 | [VSqpYPgxcps](https://www.youtube.com/watch?v=VSqpYPgxcps&t=3252s) | 7/7 | 498.8 → 532.3 | 끝 여백 | 앞부분 15단어 중복 |
| 32 | [K3OFb7RlbVE](https://www.youtube.com/watch?v=K3OFb7RlbVE&t=755s) | 9/9 | 510.7 → 454.4 | 시작 여백 | 오차 감소 |
| 33 | [NS0pxSF0Kmo](https://www.youtube.com/watch?v=NS0pxSF0Kmo&t=195s) | 7/7 | 238.2 → 232.2 | 단어 수 | 오차 감소 |
| 34 | [z3SmljnD_nQ](https://www.youtube.com/watch?v=z3SmljnD_nQ&t=1647s) | 10/10 | 307.3 → 296.2 | 시작 여백 | 오차 감소 |
| 35 | [xWa5_OXI6VM](https://www.youtube.com/watch?v=xWa5_OXI6VM&t=1042s) | 6/6 | 702.8 → 686.3 | 단어 수 | 오차 감소 |
| 36 | [9lX2FENOe4o](https://www.youtube.com/watch?v=9lX2FENOe4o&t=4344s) | 9/9 | 270.6 → 245.9 | 문장 부호 | 오차 감소 |
| 37 | [qu-jyrwW6hw](https://www.youtube.com/watch?v=qu-jyrwW6hw&t=4504s) | 7/7 | 565.0 → 535.2 | 단어 수 | 오차 감소 |
| 38 | [Ts3o2I8_Mxc](https://www.youtube.com/watch?v=Ts3o2I8_Mxc&t=2035s) | 8/8 | 527.9 → 515.9 | 끝 여백 | 오차 감소 |
| 39 | [awpnsGl08bc](https://www.youtube.com/watch?v=awpnsGl08bc&t=2823s) | 12/12 | 575.8 → 545.6 | 문장 부호 | 오차 감소 |
| 40 | [U_Ot1PTuUv4](https://www.youtube.com/watch?v=U_Ot1PTuUv4&t=1242s) | 9/9 | 698.4 → 659.5 | 시작 여백 | 오차 감소 |
| 41 | [6I26_r1BKd8](https://www.youtube.com/watch?v=6I26_r1BKd8&t=2121s) | 8/8 | 707.4 → 739.8 | 끝 여백 | 오차 증가 |
| 42 | [WBJ_iXudb-s](https://www.youtube.com/watch?v=WBJ_iXudb-s&t=1201s) | 11/11 | 873.6 → 868.3 | 끝 여백 | 오차 감소 |
| 43 | [QVKj3LADCnA](https://www.youtube.com/watch?v=QVKj3LADCnA&t=856s) | 8/8 | 594.4 → 533.1 | 문장 부호 | 오차 감소 |
| 44 | [l7mu7-YNSg0](https://www.youtube.com/watch?v=l7mu7-YNSg0&t=1098s) | 7/7 | 430.0 → 471.7 | 끝 여백 | 오차 증가 |
| 45 | [Y_Ac6KiQ1t0](https://www.youtube.com/watch?v=Y_Ac6KiQ1t0&t=1304s) | 6/6 | 367.4 → 378.2 | 단어 수 | 오차 증가 |
| 46 | [tp4_UXaVyx8](https://www.youtube.com/watch?v=tp4_UXaVyx8&t=287s) | 10/10 | 407.2 → 424.4 | 시작 여백 | 오차 증가 |
| 47 | [euO8bqSW_Ow](https://www.youtube.com/watch?v=euO8bqSW_Ow&t=1541s) | 7/7 | 332.4 → 359.1 | 시작 여백 | 오차 증가 |
| 48 | [ocZMDMZwhCY](https://www.youtube.com/watch?v=ocZMDMZwhCY&t=1446s) | 6/6 | 1055.4 → 997.7 | 끝 여백 | 오차 감소 |
| 49 | [TWBB-JlmYUc](https://www.youtube.com/watch?v=TWBB-JlmYUc&t=1442s) | 8/8 | 353.9 → 349.0 | 모음 묶음 | 오차 감소 |
| 50 | [bd-mavr5YlA](https://www.youtube.com/watch?v=bd-mavr5YlA&t=2820s) | 5/5 | 541.4 → 552.0 | 문장 부호 | 시각과 단어가 바뀌며 8단어 중복 |
| 51 | [76dhtgZt38A](https://www.youtube.com/watch?v=76dhtgZt38A&t=396s) | 8/8 | 586.4 → 571.5 | 단어 수 | 오차 감소 |
| 52 | [OT04cEdpK-M](https://www.youtube.com/watch?v=OT04cEdpK-M&t=2687s) | 7/7 | 800.1 → 800.0 | 끝 여백 | 오차 감소 |
| 53 | [9H6muyZjms0](https://www.youtube.com/watch?v=9H6muyZjms0&t=1639s) | 11/11 | 488.2 → 470.0 | 시작 여백 | 오차 감소 |
| 54 | [5w2BvCPuYY0](https://www.youtube.com/watch?v=5w2BvCPuYY0&t=193s) | 5/5 | 346.1 → 337.0 | 끝 여백 | 오차 감소 |
| 55 | [pmolioUklXI](https://www.youtube.com/watch?v=pmolioUklXI&t=1972s) | 8/8 | 469.1 → 486.5 | 시작 여백 | 오차 증가 |
| 56 | [Nz1KZXbghj8](https://www.youtube.com/watch?v=Nz1KZXbghj8&t=2291s) | 7/7 | 358.0 → 373.3 | 문장 부호 | 오차 증가 |
| 57 | [dx98pqJvZVk](https://www.youtube.com/watch?v=dx98pqJvZVk&t=1823s) | 6/6 | 453.4 → 455.1 | 단어 수 | 오차 증가 |
| 58 | [t2hNMFoIv8w](https://www.youtube.com/watch?v=t2hNMFoIv8w&t=2002s) | 14/14 | 459.2 → 457.2 | 문장 부호 | 오차 감소 |
| 59 | [z-meBrqcy_I](https://www.youtube.com/watch?v=z-meBrqcy_I&t=1515s) | 6/6 | 473.1 → 468.9 | 시작 여백 | 오차 감소 |
| 60 | [vE3v2HtAQto](https://www.youtube.com/watch?v=vE3v2HtAQto&t=461s) | 7/7 | 515.7 → 494.3 | 시작 여백 | 오차 감소 |
| 61 | [bBOBSC16NLU](https://www.youtube.com/watch?v=bBOBSC16NLU&t=4057s) | 6/6 | 203.2 → 194.6 | 끝 여백 | 오차 감소 |
| 62 | [a1ZCeFpeW0o](https://www.youtube.com/watch?v=a1ZCeFpeW0o&t=746s) | 7/7 | 581.5 → 580.6 | 문장 부호 | 오차 감소 |
| 63 | [-1BnXEwHUok](https://www.youtube.com/watch?v=-1BnXEwHUok&t=2907s) | 5/5 | 564.4 → 544.0 | 문장 부호 | 오차 감소 |
| 64 | [XX7ePR21Ook](https://www.youtube.com/watch?v=XX7ePR21Ook&t=616s) | 10/11 | 505.2 → 494.7 | 끝 여백 | 약어 자막 1건 |
| 65 | [FLwiEHSEQt8](https://www.youtube.com/watch?v=FLwiEHSEQt8&t=597s) | 9/9 | 569.3 → 607.9 | 단어 수 | 오차 증가 |
| 66 | [R4LyPVfGWtI](https://www.youtube.com/watch?v=R4LyPVfGWtI&t=2657s) | 6/6 | 267.3 → 269.5 | 시작 여백 | 오차 증가 |
| 67 | [2g9OSRKJuzM](https://www.youtube.com/watch?v=2g9OSRKJuzM&t=2346s) | 10/10 | 317.1 → 304.8 | 문장 부호 | 오차 감소 |
| 68 | [EQjwWn-WrdI](https://www.youtube.com/watch?v=EQjwWn-WrdI&t=4081s) | 7/7 | 942.2 → 955.1 | 단어 수 | 오차 증가 |
| 69 | [QXkOaifVfW4](https://www.youtube.com/watch?v=QXkOaifVfW4&t=3249s) | 8/8 | 364.1 → 329.5 | 단어 수 | 오차 감소 |
| 70 | [YfbXB_MSkSY](https://www.youtube.com/watch?v=YfbXB_MSkSY&t=1283s) | 9/9 | 385.2 → 399.1 | 문장 부호 | 오차 증가 |
| 71 | [tVzaX9u6YAE](https://www.youtube.com/watch?v=tVzaX9u6YAE&t=1109s) | 9/9 | 547.5 → 511.9 | 단어 수 | 오차 감소 |
| 72 | [9KbpbBMThTE](https://www.youtube.com/watch?v=9KbpbBMThTE&t=2437s) | 5/5 | 475.9 → 427.9 | 시작 여백 | 오차 감소 |
| 73 | [H-1-X9bkop8](https://www.youtube.com/watch?v=H-1-X9bkop8&t=1702s) | 8/8 | 421.7 → 420.5 | 단어 수 | 오차 감소 |
| 74 | [uNOyxQwIV8o](https://www.youtube.com/watch?v=uNOyxQwIV8o&t=2226s) | 10/11 | 942.7 → 905.9 | 시작 여백 | 문자 자막 1건 |
| 75 | [_YVcjNmjHik](https://www.youtube.com/watch?v=_YVcjNmjHik&t=521s) | 6/7 | 1165.3 → 1129.4 | 시작 여백 | 약어 자막 1건 |
| 76 | [NuY7szYSXSw](https://www.youtube.com/watch?v=NuY7szYSXSw&t=2151s) | 9/9 | 450.6 → 448.3 | 문장 부호 | 미확정 감탄사 1개 |
| 77 | [tKwnms5iRBU](https://www.youtube.com/watch?v=tKwnms5iRBU&t=4834s) | 9/9 | 391.4 → 382.9 | 단어 수 | 오차 감소 |
| 78 | [R9a_NHXrBcg](https://www.youtube.com/watch?v=R9a_NHXrBcg&t=1137s) | 7/7 | 701.1 → 664.9 | 끝 여백 | 오차 감소 |
| 79 | [VYZGlgzr_As](https://www.youtube.com/watch?v=VYZGlgzr_As&t=917s) | 7/7 | 618.1 → 630.9 | 시작 여백 | 오차 증가 |
| 80 | [sZ2qulI6GEk](https://www.youtube.com/watch?v=sZ2qulI6GEk&t=1541s) | 8/8 | 560.6 → 565.0 | 단어 수 | 오차 증가 |
| 81 | [bTyxpoi2dmM](https://www.youtube.com/watch?v=bTyxpoi2dmM&t=544s) | 12/12 | 786.8 → 770.0 | 끝 여백 | 오차 감소 |
| 82 | [o7UCBjGsRTE](https://www.youtube.com/watch?v=o7UCBjGsRTE&t=123s) | 7/7 | 1169.5 → 1117.2 | 단어 수 | 오차 감소 |
| 83 | [t73rjeOj0eY](https://www.youtube.com/watch?v=t73rjeOj0eY&t=754s) | 9/9 | 331.0 → 338.2 | 시작 여백 | 오차 증가 |
| 84 | [IPDZFNh73Kw](https://www.youtube.com/watch?v=IPDZFNh73Kw&t=136s) | 8/8 | 385.0 → 366.5 | 단어 수 | 오차 감소 |
| 85 | [lGGDIGizcQ0](https://www.youtube.com/watch?v=lGGDIGizcQ0&t=737s) | 11/11 | 529.8 → 556.0 | 단어 수 | 오차 증가 |
| 86 | [or6C4yBk_SY](https://www.youtube.com/watch?v=or6C4yBk_SY&t=2664s) | 10/10 | 502.2 → 445.4 | 문장 부호 | 오차 감소 |
| 87 | [qZdm4mpQA_8](https://www.youtube.com/watch?v=qZdm4mpQA_8&t=3459s) | 10/10 | 494.7 → 478.9 | 시작 여백 | 오차 감소 |
| 88 | [eUYIcR1VGns](https://www.youtube.com/watch?v=eUYIcR1VGns&t=3671s) | 6/6 | 593.4 → 622.9 | 시작 여백 | 오차 증가 |
| 89 | [k2inA31Gups](https://www.youtube.com/watch?v=k2inA31Gups&t=1518s) | 12/12 | 354.9 → 323.1 | 시작 여백 | 오차 감소 |
| 90 | [45RQrWHzovU](https://www.youtube.com/watch?v=45RQrWHzovU&t=1863s) | 10/10 | 326.4 → 318.7 | 끝 여백 | 오차 감소 |
| 91 | [_JXPe2J069c](https://www.youtube.com/watch?v=_JXPe2J069c&t=1927s) | 8/8 | 610.9 → 589.1 | 단어 수 | 오차 감소 |
| 92 | [rZ3-nFV6l8w](https://www.youtube.com/watch?v=rZ3-nFV6l8w&t=2617s) | 8/8 | 865.6 → 846.5 | 단어 수 | 오차 감소 |
| 93 | [yndgIDO0zQQ](https://www.youtube.com/watch?v=yndgIDO0zQQ&t=2994s) | 9/9 | 666.7 → 653.9 | 모음 묶음 | 오차 감소 |
| 94 | [XRkgBWbWvg4](https://www.youtube.com/watch?v=XRkgBWbWvg4&t=2433s) | 10/10 | 609.0 → 628.9 | 끝 여백 | 오차 증가 |
| 95 | [lMFgfqRZYoc](https://www.youtube.com/watch?v=lMFgfqRZYoc&t=368s) | 7/7 | 501.8 → 467.7 | 단어 수 | 오차 감소 |
| 96 | [HDYAbIA-DNY](https://www.youtube.com/watch?v=HDYAbIA-DNY&t=2315s) | 7/7 | 477.5 → 467.3 | 단어 수 | 오차 감소 |
| 97 | [CHhwJjR0mZA](https://www.youtube.com/watch?v=CHhwJjR0mZA&t=208s) | 8/8 | 515.1 → 503.3 | 단어 수 | 오차 감소 |
| 98 | [2YeJ-5UAke8](https://www.youtube.com/watch?v=2YeJ-5UAke8&t=863s) | 8/8 | 434.6 → 406.5 | 단어 수 | 오차 감소 |
| 99 | [FQZN92nEC0Q](https://www.youtube.com/watch?v=FQZN92nEC0Q&t=1194s) | 6/6 | 620.8 → 619.9 | 끝 여백 | 오차 감소 |
| 100 | [wu8kXZSAp20](https://www.youtube.com/watch?v=wu8kXZSAp20&t=579s) | 9/9 | 1228.0 → 1210.0 | 단어 수 | 오차 감소 |
