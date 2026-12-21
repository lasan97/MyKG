# MyKG · 지식노트

A native macOS notebook with a Korean interface. Follow a decision from a meeting note to a topic page, explore its connections, and open the exact revision cited in an answer.

[한국어](README.md) · [Detailed guide in Korean](docs/guide.ko.md)

![Sample graph linking a product launch to its owner, a task and a deadline](docs/images/graph.png)

## Build from source

Use macOS 14 or later with recent Xcode Command Line Tools (`xcode-select --install`). From the extracted or cloned project directory, run

```sh
./Scripts/build-app.sh
open build/MyKG.app
```

The first build downloads LadybugDB and OpenSSL archives, checks their SHA-256 hashes and compiles OpenSSL. The app is signed locally. Run `./Scripts/check.sh` for regression checks.

## Try it without an account

Open **사용 예시** for a guided example. Choose **새 메모** to write a note, click **메모 저장** to save it and press **⌘F** to search. Notes and attachments live in `~/Library/Application Support/MyKG/`. Quit the app before backing up the entire folder.

## Optional AI features

**AI 설정** lets you select separate models for organizing notes, answering questions and checking answers. Connecting an organizer can process existing pending notes. Depending on the task, selected providers may receive note text, clarifications, questions, related wiki entries, quotations and draft answers. For local processing, select a local model for every enabled task. API keys are stored in macOS Keychain.

[MIT © 2026 lasan97](LICENSE) · [LadybugDB notice](Vendor/Ladybug-LICENSE.txt) · [OpenSSL notice](Vendor/OpenSSL-LICENSE.txt)
