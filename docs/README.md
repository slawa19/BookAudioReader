# Documentation

The source of truth is the code. If a document and the code disagree, the code is right.

| Document | What it is about |
|---|---|
| [../CONTRIBUTING.md](../CONTRIBUTING.md) | setting up the environment, running the tests, building an APK, conventions for a pull request |
| [ARCHITECTURE.md](ARCHITECTURE.md) | modules and their dependencies, the book model, storage, page layout, narration, translation, recap and quote cards, measurements |
| [GEMINI_TTS.md](GEMINI_TTS.md) | the shape of the Gemini TTS request, voices, rates, errors, latency measurements; the translation and recap requests and how their cost is counted |
| [RELEASING.md](RELEASING.md) | public releases: how users verify a signed APK (checksum, attestation, certificate); how a release is cut |
| [prototype/README.md](prototype/README.md) | the Flutter screen prototype that sets the look: running it, gestures, palette, screen screenshots |
| [screenshots/](screenshots/) | the README screenshots: the English interface and an English book, taken by `test/readme_screenshots_test.dart` |
| [logo.svg](logo.svg) | the app's mark; the same outlines are in the Android icon |

What changed for a reader of the app, release by release, is in [../CHANGELOG.md](../CHANGELOG.md).

Documentation, code comments, test names and commit messages are written in English. Text that is data stays in its
own language: strings of the interface in the ARB files, book samples, test fixtures, reading-style prompts.
