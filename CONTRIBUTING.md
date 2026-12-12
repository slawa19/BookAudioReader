# Contributing

Thank you for looking at Book AudioReader. This page covers how to set up the project, run the checks and what a pull
request is expected to follow. How the code is organized is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Change workflow

Use a branch and a pull request for every change. A maintainer checks the evidence before merging.
Keep a pull request focused on one outcome. No direct changes to `main`.

**Minor correction.** All three must stay the same: behavior, meaning and obligations. The full diff must
make that obvious. A prose typo, a spelling correction in a comment or fixing a broken link to the same resource qualifies.
State why in the PR, do a focused check (read the rendered text or open the link), run the normal CI and
obtain PR review. No separate specification or external review cycle is needed for this path.

**Substantive change.** Use this path if unsure. Even a one-line price, permission, claim, license, dependency,
test assertion, build option or code fix belongs here. New store graphics and screenshots also take this path.
Check their dimensions, format, claims against the actual build and the store preview.
Do not split a change into trivial patches to avoid review.

1. **Specify one outcome.** Outside contributors can use a short public issue as the proposal. Ask a maintainer
   to arrange independent review. No paid account is required. Describe the observed problem, expected result, boundaries, checks and exclusions.
   Use a short proposal per independent change. Link related work. Fixes to the same requirement stay together.
2. **Review before implementation.** Have an independent external reviewer assess feasibility, missing decisions
   and acceptance tests. Resolve material findings and re-review substantive revisions before starting work.
3. **Implement and accept.** Make the smallest change that meets the requirements. Reproduce bugs and add a
   regression test. Run the checks below and compare the actual result with each criterion. Record failures,
   skipped checks and any device evidence. A required check that cannot run is still open.
4. **Review after acceptance.** A fresh independent reviewer checks the affected modules in full, relevant
   callers and tests against the agreed behavior. For design or documentation, review the actual output in context.
   Verify each finding on the candidate. Combine duplicates. Fix confirmed defects that affect the requirements,
   safety, cost, privacy or release. Explain rejections. Leave speculative cases and cosmetic preferences out.
5. **Verify the final revision.** After fixes, rerun acceptance and obtain a fresh external review of the corrected
   result. Repeat while material issues remain. Update the current documentation. Report the reviewed revision,
   checks, decisions, remaining risks and CI status. Merge only after required reviews and checks pass.

Use a reviewer independent of the author, such as a maintainer who did not implement the change or an approved
external review service.
Self-review is useful but cannot substitute for independent review. If external review is unavailable, keep the
change pending. Use only authorized channels and sanitized material. Never upload credentials, real books,
private plans or customer data to a public issue or an unapproved reviewer.

## Setup

The scripts in `scripts/` are the way to run everything; they work on Linux x86_64 (this is what CI uses) and in WSL.
There is no need to install Flutter by hand, and none is needed in Windows.

```sh
bash scripts/setup-wsl.sh   # once: Flutter 3.50.0 (Dart 3.14.0), JDK, Android SDK into ~/sdk, then the packages
```

The pinned versions and archive checksums of Flutter, the JDK and the Android toolchain are in `scripts/env.sh`; a
repeated run reuses the finished installation. From Windows the same scripts run through
`wsl.exe -d <distribution> --cd "<project directory>" -- bash scripts/<script>`.

## Checks

```sh
bash scripts/test.sh                                   # the analyzer (infos included, no findings allowed) + all tests
bash scripts/test.sh test/pagination_test.dart         # a selector and options go to `flutter test`
bash scripts/test.sh test/screens_golden_test.dart --update-goldens   # retake docs/prototype/screens/
bash scripts/test.sh test/readme_screenshots_test.dart --update-goldens   # retake docs/screenshots/
```

`docs/prototype/screens/` are golden files: a visual change to a screen fails `test/screens_golden_test.dart` until the
screenshots are retaken, and the changed PNGs are part of the pull request. The README screenshots in
`docs/screenshots/` are taken from an English demo book by `test/readme_screenshots_test.dart`.

The clickable prototype of all screens (fake data, no network, no key) runs in the browser:

```sh
bash scripts/prototype.sh start    # builds the web version and serves it at http://127.0.0.1:8642/
bash scripts/prototype.sh status
bash scripts/prototype.sh stop
```

## Building an APK

```sh
bash scripts/build-apk.sh --debug          # debug signing; build/app/outputs/flutter-apk/app-real-debug.apk
bash scripts/build-apk.sh --debug --fake   # a separate app with fake narration: no Gemini key, no cost
bash scripts/build-apk.sh                  # release APK signed with your own key
```

The `--fake` build uses `FAKE_TTS=true`, the applicationId `io.github.slawa19.audiobook_reader.fake` and its own name,
so it installs next to the real app. A release build needs the four values `ANDROID_KEYSTORE_PATH`,
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD` in the environment or in `.env` (copy
`.env.example`; `.env` is not committed). Public releases are cut by `.github/workflows/release.yml`; see
[docs/RELEASING.md](docs/RELEASING.md).

## Dependencies

The scripts run `flutter pub get --enforce-lockfile`, so a build never picks up newer packages than `pubspec.lock`.
To change a dependency, edit `pubspec.yaml`, run `flutter pub get` (from `~/sdk/flutter-3.50.0/bin`) and commit the
updated `pubspec.lock` together with the change.

## Continuous integration

`.github/workflows/ci.yml` runs on every pull request and push to `main`: it installs the toolchain with
`scripts/setup-wsl.sh`, runs `scripts/test.sh` and builds the debug APK and the fake debug APK. It is the same set of
scripts, on a clean Ubuntu, and it must be green. A CI server is slower than a workstation, which matters for the test
rules below.

## Conventions

- **Language.** Documentation, code comments, test names and commit messages are in English. Text that is data stays in
  its own language: the strings of the interface, book samples, test fixtures, reading-style prompts.
- **Interface strings** live only in the ARB files `lib/screens/l10n/app_<language>.arb` (ru, en, pl, de, uk), never in
  screen code. All five files have the same keys and placeholders (`test/l10n_test.dart` checks this). Plural forms are
  ICU plurals; numbers and money are formatted by locale.
- **Line endings are LF** (`.gitattributes`, `.editorconfig`). Check with `git diff --check`.
- **Tests never call Gemini.** Synthesis, translation and recap in tests are fake (`FakeTtsEngine`,
  `FakeTranslationEngine`, `FakeRecapEngine`). Do not add a test or a script that sends a paid request.
- **A test waits for an event, not for a number of frames or a pause.** CI is several times slower than a workstation;
  a fixed wait that is green locally turns red there.
- **A test for a parsing rule shows both sides:** an input where the rule fires and a similar input where it must stay
  silent, so the test cannot pass vacuously.
- **Book parsing uses general rules from the shape and structure of the file.** No literals, word lists or thresholds
  tuned to one book. If no general rule can be found, the feature is left out rather than fitted.
- **The API key** is never printed, committed or written to logs, request URLs or error texts. It is sent only in the
  `x-goog-api-key` header.
- **A failing step does not crash.** A transient network or Gemini error (408, 429, 5xx, timeout) is retried by
  itself; an unclear error stops narration and shows Google's text as is. Do not hide a failure behind notifications or
  a "degraded" branch.
- **Keep the interface minimal.** No element "just in case" and no manual setting where the app can decide itself. Check
  a screen on a narrow phone (320 dp wide) and with a large system font; the tests do this with the `n320` layouts.
- **Module boundaries** follow [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), section 2;
  `test/architecture_test.dart` fails on a forbidden import.
- **Behavior visible only on a device** (background playback, control from the lock screen and the headset, a phone
  call, the system "Back" gesture) cannot be proven by widget tests. Say in the pull request whether it was checked on
  a device or not.
- **If a document and the code disagree, the code is right**; fix the document in the same pull request.

## Before sending a pull request

1. For code and build changes run `bash scripts/test.sh` after your last edit. For documentation or artwork
   check the relevant links, formatting, examples and rendered output. CI must pass for every PR.
2. `git status --porcelain` lists only files you mean to change (CI works on a clean checkout, so an untracked file
   that a test needs makes the local run prove nothing).
3. `git diff --check` is clean.
4. The README, `CHANGELOG.md` (what changed for a reader of the app) and the documents under `docs/` match the change.

By contributing you agree that your work is distributed under the project license, GPL-3.0-or-later (see
[`LICENSE`](LICENSE)).
