# LocalCutCore package

This package has the two layers below the app. The
[architecture page](../../docs/architecture.md#layers) gives their rules.

| Target | Contents |
| --- | --- |
| `LocalCutCore` | Project and document models, keyframes, transitions, render planning, captions, beat, voice and reframe algorithms, capability rules, encoder budget, diagnostics |
| `LocalCutPlatform` | Capture, live publishing, overlay decoding, sound adapters, frame scaling, and Apple's models for speech, translation, drafts, faces, people and added frames |

`LocalCutPlatform` has no package tests. The app tests cover it.

`LocalCutCore` uses strict memory safety. `LocalCutPlatform` does not, because most of
its code calls C interfaces, and `unsafe` on nearly every call would say little.

```bash
swift build --package-path Packages/LocalCutCore --target LocalCutPlatform
swift test --package-path Packages/LocalCutCore
```

Run the commands from the root of the repository. The reasons for the WebRTC and
Lottie packages are in [decisions](../../docs/decisions.md#dependencies).
