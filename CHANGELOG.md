# Changelog

What changed for the reader. Format — [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Details are in the git
history.

## Unreleased

### Fixed

- Recap now follows the active reading mode language (uses the interface language in Original mode and the translation
  language in Translation and Bilingual modes), shows a subtle language caption, and displays localized chapter
  headings when available.
- Opening the table of contents in long books scrolls directly to the current chapter.
- The translation error banner now sits at the bottom above the controls, wraps the full message without truncation,
  and can be dismissed.
- Audio quotes omit inline footnote markers from the displayed quote text.
- Bilingual narration highlights only the active side (original or translation) instead of both boxes.
- The translation language row keeps a stable height on narrow screens, and the quote fragment picker adds a soft fade
  at the top scroll edge.
- Notification artwork falls back to the generated cover placeholder if a saved cover image is missing on disk.
- Local notification covers are passed via `artCacheFile` instead of a private `file://` URI, eliminating Android
  SystemUI `FileNotFoundException` warnings in system logs.

## 0.2.1 — 2026-12-19

The target for GitHub Releases is `v0.2.1`, with `BookAudioReader-0.2.1.apk` as build number 5.

### Changed

- Open Recap from Contents. The translation banner now sits below the reader controls, and chapter downloads
  explain that finished parts are saved.
- Translation and Recap sheets have clearer headings. Quote styles and storage controls fit narrow screens,
  voice previews show how to stop playback, and player buttons have more space between them.
- You can delete your saved Gemini key from Settings.

- External imports stop at 256 MiB. EPUB and zipped FB2 files can contain up to 2,048 entries, with up to
  64 MiB per file and 256 MiB in total after extraction.
- Dry runs use disposable signing keys. The release workflow checks the version, signing certificate and APK manifest.

### Fixed

- Dragging the end of a quote to a period now includes it without selecting the next word, even at a line break.
- CI checks that the dependency lockfile stays unchanged and waits for pending audio work before checking usage.

## 0.2.0 — 2026-12-10

Published in [GitHub Releases](https://github.com/slawa19/BookAudioReader/releases/tag/v0.2.0) as
`BookAudioReader-0.2.0.apk` with `SHA256SUMS`, `NOTICES.txt` and a build-provenance attestation. The build number is 4.

### Added

- **Translation on demand.** The "Reading text" sheet (the translate icon in the header) switches a book between
  Original, Translation and Bilingual (the original and the translation paragraph by paragraph). A chapter is translated
  as you read it, or in full with "Translate chapter" ("Continue" after an interruption, "Re-translate chapter" for a
  fresh version). Footnotes are translated when you open them. Nine target languages (Russian, English, Polish, German,
  Ukrainian, Spanish, French, Italian, Portuguese); the "Translation language" setting follows the interface language
  unless you choose one.
- **Choosing what is narrated.** The narration audio is chosen separately from the view: you can read the original and
  listen to the translation, or the other way round. Narration translates just ahead of the voice, and "Download
  chapter" translates the chapter first.
- **A recap without spoilers.** "What happened so far?" (the book icon in the header) summarizes the chapters up to the
  place you have reached, with the characters and terms met so far, and nothing from later in the book. Summaries of
  finished chapters are kept on the phone.
- **Audio quote cards.** A long press selects a sentence with handles to extend it (up to 1,000 characters); the quote
  button of the player panel takes the paragraph being read. The quote studio offers four card themes, three card
  proportions, a font size, a bilingual quote and a preview with the narrator's voice. A quote is shared as a video
  (MP4), a Telegram voice message, an image (PNG) or Markdown text. Audio that has already been narrated is reused at no
  cost; otherwise a short clip is synthesized.
- Text in right-to-left scripts is laid out in its own direction, also next to left-to-right text in the bilingual view;
  sentences that end with `。`, `！`, `？` and similar signs without a following space are split correctly for narration.

### Changed

- "Download chapter" no longer retries without end: after about 15 minutes of failed attempts, or 30 failures in a row,
  it stops and shows the error. The same limits apply to each translation request.
- The spent counter in settings now includes translation, the recap and quote clips. For translation and the recap it is
  an estimate from the tokens used.
- The reading style of the narrator follows the language that is narrated, so a translation is read in the style of its
  own language.
- "Clear narration" also removes the stored quote clips; translations and recaps are kept, and are removed together with
  the book.

### Fixed

- The text of a quote card, its attribution and the watermark, and the book pages use the app's fonts explicitly, so the
  card looks the same in the exported image as on the screen.

## 0.1.1 — 2026-11-17

Published in [GitHub Releases](https://github.com/slawa19/BookAudioReader/releases/tag/v0.1.1) as
`BookAudioReader-0.1.1.apk` with `SHA256SUMS`, `NOTICES.txt` and a build-provenance attestation. The build number is 3.

### Changed

- The settings no longer have the last row "Open-source licenses" and the license page behind it: the interface keeps
  only what a reader needs. The third-party notices
  (the project license, the libraries and the Flutter engine, the two fonts, the demo-text sources) are still inside
  the APK.

### Added

- Each release carries `NOTICES.txt`: the complete notices file extracted from the published APK, listed in
  `SHA256SUMS`. How to read the notices is in [docs/RELEASING.md](docs/RELEASING.md).

## 0.1.0 — 2026-11-17

The first release, published in [GitHub Releases](https://github.com/slawa19/BookAudioReader/releases/tag/v0.1.0) as
`BookAudioReader-0.1.0.apk` with `SHA256SUMS` and a build-provenance attestation; how to verify it is in
[docs/RELEASING.md](docs/RELEASING.md). The build number is 2.

### Added

- The book shelf: adding with the "+" button, through "Open with" and "Share"; deleting a book and its narration.
- The formats FB2, FB2.ZIP, EPUB, TXT; table of contents, footnotes, images, verse.
- Paged reading: light and dark themes, font size, saving the position.
- Narration with Google Gemini TTS voices: "Listen" from any paragraph, highlight of the sounding paragraph, the page
  following the voice, speed, sleep timer, voice choice with a voice probe.
- The player's "back" and "forward" move by paragraphs.
- Background playback, controls from the notification, the lock screen and the headset.
- What has been narrated is stored on the phone and not paid for again; the spend is visible in settings; "Download
  chapter" with a price estimate.
- The interface in Russian, English, Polish, German and Ukrainian (Ukrainian added on 2026-11-17).
- The app icon: an open book whose lines turn into sound.
- The last row of the settings, "Open-source licenses", opens the standard Flutter license page: the notices of the
  libraries and the engine, the licenses of the Merriweather and Roboto fonts, the sources of the demo texts with the
  CC BY-SA attribution of their Wikisource notes, and the project's own license (GPL-3.0-or-later; the repository has
  the `LICENSE` file).

### Changed

- Diagnostic texts that are not part of a designed interface state (for example, the details of an error from the
  Gemini client) are in English, like Google's own error text that the app shows as is. The interface strings are
  unchanged and stay in the five ARB files.

### Project

- The public name of the app is **Book AudioReader**: the Android label, the license page, the web prototype and the
  README. The repository was renamed to `BookAudioReader` the same day; the Dart package and the applicationId keep
  `audiobook_reader`, so updating an installed app is not affected.
- The repository is prepared for open-source publication under GPL-3.0-or-later (`LICENSE`; the fonts and the demo
  texts keep their own licenses, see `assets/*/SOURCES.txt`). Documentation, code comments, test names and commit
  messages are in English.
- Signed APKs are published in GitHub Releases from a `vX.Y.Z` tag with SHA-256 checksums and a build-provenance
  attestation (`.github/workflows/release.yml`, [docs/RELEASING.md](docs/RELEASING.md)); this is the first one.
- The README has English screenshots (`docs/screenshots/`).

### Fixed

- After "forward" a one-line page could appear, and following the voice was turned off.
- The size of a book on the shelf counted the narration twice after the app restarted.
- The player notification stayed in the shade after the end of the book and after the player was closed.
- A long voice name was truncated on the player panel even though there was room.
- A program error during a request to Gemini stops narration instead of being retried as a network error.
- After pause, paging and "continue" the screen returns to the same page instead of laying the text out again.
- The chapter title on the "Continue" card and in the reading header takes no more than two lines.
- After choosing a chapter in the table of contents the panels do not flash: the page opens at once without them.
- The license page listed the app twice, as "Book AudioReader" and as "audiobook_reader"; now once.
- Android showed the app's notifications as blocked, and they could not be turned on in the system settings. The app
  now asks once, the first time listening starts, whether it may send notifications; listening does not wait for the
  answer, and the player card works either way.
