# Contributing

Thanks for helping! A few rules keep users' libraries safe:

- **Never** ask for or attach users' videos, file names, dates or locations. Use the in-app diagnostic report.
- Any change that touches verification or deletion (`Sources/Core/CompressionPipeline.swift`, `JobStore.swift`) needs a test and a clear description of the failure it prevents.
- Only Apple frameworks (PhotoKit, AVFoundation, VideoToolbox, Accelerate): no ffmpeg or other binaries in the app.
- Build with `xcodegen generate` and run `xcodebuild test` before opening a pull request.

Design notes and decisions are in `SPEC.md` and `docs/`. Write code comments, docs and commit messages in English; issues in English or Italian are welcome. Every new interface string goes into `Sources/App/Localizable.xcstrings` with its Italian translation (a test checks this).
