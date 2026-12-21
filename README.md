# MyKG · 지식노트

**회의에서 바뀐 결정과 그 근거를 함께 찾는 macOS 메모 앱입니다.**

“개관식 장소가 어디였지?” 첫 회의에서는 본관으로 정했고, 다음 회의에서 별관으로 바꿨습니다. 두 번째 메모를 정정으로 반영하면 현재 위키에는 별관이 남습니다. 이전 결정이 궁금하면 정정 이력에서 당시 원문을 열 수 있습니다.

[사용 안내](docs/guide.ko.md) · [English](README.en.md) · [기여 방법](CONTRIBUTING.md)

![연결 지도에서 신제품 출시를 시작으로 담당자 민지, 출시 자료 준비, 12월 18일을 따라가는 화면](docs/images/graph.png)

*예시 데이터로 본 연결 지도입니다. 관계 이름을 누르면 아래에 근거가 된 메모가 나타납니다.*

## 로컬 빌드

macOS 14 이상과 최신 Xcode Command Line Tools가 필요합니다. Apple Silicon과 Intel용 빌드 스크립트를 제공합니다. 개발 도구가 없다면 `xcode-select --install`로 먼저 설치하세요.

소스 압축을 풀거나 저장소를 복제한 뒤, 프로젝트 폴더에서 실행하세요.

```sh
./Scripts/build-app.sh
open build/MyKG.app
```

첫 빌드에서는 LadybugDB와 OpenSSL을 내려받아 SHA-256을 확인하고 OpenSSL을 컴파일합니다. 인터넷 연결이 필요합니다. 앱은 로컬 실행용으로 서명됩니다.

## 처음 3분

1. **사용 예시**에서 계정 없이 질문과 인용문을 살펴보세요.
2. **새 메모**에 “목요일까지 수정 견적서를 보낸다”를 적고 저장하세요. **⌘F**로 ‘견적서’를 찾을 수 있습니다.
3. **AI 설정**에서 정리 모델을 연결하면 대기 중인 메모도 처리됩니다. **할 일**과 **주제별 정리**에서 결과를 확인하세요. 답변 모델을 지정하면 **메모에 질문**에서 인용 당시의 원문까지 열 수 있습니다.

## 내 메모는 어디로 가나요?

저장과 검색은 AI 없이 동작합니다. 원문과 첨부파일은 Mac의 `~/Library/Application Support/MyKG/`에 보관합니다. API 키는 macOS 키체인에 저장합니다.

**AI를 연결하면** 작업에 따라 메모 본문, 보충 문답, 질문, 관련 위키와 인용문, 답변 초안이 선택한 공급자에게 전송될 수 있습니다. 업무 자료를 넣기 전에 [업무별 전송 범위](docs/guide.ko.md#모델과-저장-위치)를 확인하세요. 중요한 결정은 인용된 원문과 대조하세요.

## 구현과 검증

```mermaid
flowchart LR
    A[메모와 수정 이력] --> B[(SQLite)]
    B --> C[AI 정리]
    C --> D[근거가 연결된 사실과 할 일]
    D --> B
    B --> E[Markdown 위키]
    B --> F[MIT © 2026 lasan97](LICENSE) · [LadybugDB 연결 지도]
    E --> G[인용이 있는 답변]
    B --> G
```

[저장과 버전 관리](Sources/MyKG/Library.swift) · [위키 생성](Sources/MyKG/KnowledgeWiki.swift) · [그래프 탐색](Sources/MyKG/GraphExploration.swift) · [정정 테스트](Tests/ClaimCorrectionChecks.swift)

`./Scripts/check.sh`로 회귀 검사를 실행합니다. 실제 두벌식 입력, 파일 드래그, 외부 계정 로그인은 별도 확인이 필요합니다.

[MIT © 2026 lasan97](LICENSE) · [LadybugDB 고지](Vendor/Ladybug-LICENSE.txt) · [OpenSSL 고지](Vendor/OpenSSL-LICENSE.txt)
