<p align="center">
  <img src="docs/logo.svg" width="112" alt="Book AudioReader logo: an open book whose text lines on the left page turn into sound bars on the right">
</p>

# Book AudioReader

Book AudioReader is an Android book reader that reads aloud with Google Gemini TTS voices. One position for reading and
listening: read with your eyes, start the voice from any paragraph, and return to the text where it stopped. The
Dart package and the Android applicationId keep the working name `audiobook_reader`.

It is a single-user app: no server, no accounts, no sync. The Gemini key is your own and is kept on the phone in
Android's secure storage.

## Features

- **Books:** FB2, FB2.ZIP, EPUB and TXT — with the "+" button, through "Open with" and through "Share". Table of
  contents, footnotes, images, verse.
- **Reading:** pages, light, sepia and dark themes, font size; the position is saved automatically.
- **Narration:** "Listen" from any paragraph, the sounding paragraph is highlighted, the page turns after the voice.
  "Back" and "forward" move by paragraphs; speed, sleep timer, voice choice with a voice probe.
- **Background:** the sound plays with the screen off; control from the notification, the lock screen and the headset.
- **Money in view:** what has been narrated is stored on the phone and is not paid for a second time; the spend is
  shown in settings; a chapter can be downloaded in advance, and its price estimate is shown before you press.
- **Translation:** a book can be translated on demand, window by window, into Russian, English, Polish, German,
  Ukrainian, Spanish, French, Italian or Portuguese, and read in the original, in the translation or side by side
  (bilingual); narration is chosen separately, so you can read the original and listen to the translation.
- **Recap:** "What happened so far?" gives a summary of the chapters up to the place you have reached, with the
  characters met so far, and nothing about what comes later.
- **Quote cards:** select a sentence (long press, then drag the handles), pick a card theme and format, and share it as
  a video with the narrator's voice, a Telegram voice message, an image, or Markdown text.
- Translation, the recap and a quote's voice clip use your Gemini key as well.
- **Interface languages:** Russian, English, Polish, German, Ukrainian.

What the app deliberately does not do: sync, cloud, accounts or a server of its own; book catalogs, stores and OPDS;
reading statistics and goals; layout customization beyond font size and theme; PDF, DJVU, comics and DRM-protected
books; several voices or roles in one book, editing the text before narration, export of narration to mp3; an in-app
licenses or "About" screen; iOS and tablet layouts.

## Screenshots

<table>
  <tr>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/01-shelf.png" width="190" alt="The shelf with several books"><br>
      <sub>Shelf</sub>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/02-reading.png" width="190" alt="Reading: the start of a chapter"><br>
      <sub>Reading</sub>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/03-reading-panels.png" width="190" alt="Reading with the panels shown: slider, voice, Listen button"><br>
      <sub>Panels</sub>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/04-listening.png" width="190" alt="Listening: the player panel while the book is narrated"><br>
      <sub>Listening</sub>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/05-contents.png" width="190" alt="Table of contents with narrated chapters and a download in progress"><br>
      <sub>Contents and narration</sub>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/06-voice.png" width="190" alt="Choosing the voice of the book, with a sample"><br>
      <sub>Voice</sub>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/07-settings.png" width="190" alt="Settings: key, voice, model, spend, storage"><br>
      <sub>Settings</sub>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/08-listening-dark.png" width="190" alt="Listening in the dark theme"><br>
      <sub>Dark theme</sub>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/09-translation.png" width="190" alt="The reading mode sheet: original, translation or bilingual, narration audio, target language"><br>
      <sub>Translation</sub>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/10-bilingual.png" width="190" alt="Bilingual reading: each paragraph followed by its German translation"><br>
      <sub>Bilingual reading</sub>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/11-recap.png" width="190" alt="A spoiler-free recap of the chapters read so far, with the characters met"><br>
      <sub>Recap</sub>
    </td>
    <td align="center" valign="top" width="25%">
      <img src="docs/screenshots/12-quote.png" width="190" alt="The quote studio: a shareable card with a quote from the book, its author and title"><br>
      <sub>Audio quote</sub>
    </td>
  </tr>
</table>

The screenshots are taken by a test on the prototype's fake data: the book is the opening of *Alice's Adventures in
Wonderland* (public domain, Project Gutenberg); nothing is narrated or paid for. The German translation and the recap
in the last row are short texts written for this project, not machine output.

## Requirements and cost

- Android 12 or newer (`minSdk 31`).
- **Your own Gemini API key** (get one in Google AI Studio), entered in the app's settings. Narration is paid by you
  directly to Google; the project has no server and takes no payment.
- Narration is paid: about $0.8 per hour of audio until 2026-12-31 and about $1.6 from 2027-01-01 on the default model
  (3.8 Flash); a book of 500 thousand characters is about $8 and $15 respectively. The calculation and the
  measurements are in [docs/GEMINI_TTS.md](docs/GEMINI_TTS.md), section "Price". Only a small reserve is narrated ahead,
  not the whole book.
- Translation and the recap are paid by tokens to the same key; their price has not been measured. The voice clip of a
  quote card is an ordinary narration request, free if that text has already been narrated. Nothing is translated until
  you switch a book to a translated view, press "Translate chapter", use a quote in a translation or listen to the
  translation (it is translated just ahead of the voice); the recap is built only when you ask for it.
- Settings show one amount per month (the current and the previous). Narration is counted from the tokens Google
  reports; translation and the recap are counted from their tokens at fixed rates built into the app, so for them the
  number is an estimate (details in the same document, section "Text requests: translation and recap").
- Only Gemini needs the network: no analytics, no crash reports, no book catalogs. The text of a paragraph sent for
  narration, translation or the recap is the only thing that leaves the phone.

## Status

The first release was 0.1.0 (2026-11-17); the version in this repository is 0.2.0, which adds translation, bilingual
reading, the recap and quote cards. The signed APKs are on the
[Releases page](https://github.com/slawa19/BookAudioReader/releases), each with a checksum and a build-provenance
attestation. How to verify one is in [docs/RELEASING.md](docs/RELEASING.md); what changed in each release is in
[CHANGELOG.md](CHANGELOG.md). Reading, narration, the player and background playback have been used on a real phone;
what depends on the device (the lock screen, headphones, a phone call) can only be checked on a device.

## Install

Signed APKs are published on the [Releases page](https://github.com/slawa19/BookAudioReader/releases) (the first one,
[v0.1.0](https://github.com/slawa19/BookAudioReader/releases/tag/v0.1.0), is out): GitHub Actions builds them from a
version tag. Download the APK and open it on the phone (Android asks to allow installs from your browser or file
manager). How to verify the file before installing it: [docs/RELEASING.md](docs/RELEASING.md). You can also build the
app yourself, as below.

To install an APK you built yourself: `adb install -r build/app/outputs/flutter-apk/app-real-release.apk`.

## Build from source

The working environment is Linux (x86_64) or WSL. The script installs the pinned versions of Flutter 3.50.0, the JDK
and the Android SDK; Flutter is not needed in Windows.

```sh
bash scripts/setup-wsl.sh           # once: Flutter, JDK, Android SDK in ~/sdk, packages
bash scripts/test.sh                # the analyzer with no findings and all tests
bash scripts/build-apk.sh --debug   # APK with the debug key → build/app/outputs/flutter-apk/
bash scripts/build-apk.sh           # APK with the permanent key from .env (see .env.example)
bash scripts/build-apk.sh --debug --fake   # a separate app with a fake voice: no Gemini key, no cost
bash scripts/prototype.sh start     # the web prototype of the screens at http://127.0.0.1:8642/
```

From Windows the same commands are run through
`wsl.exe -d <distribution> --cd "<project directory>" -- bash scripts/…`. The setup, the checks, the conventions and
what a pull request should contain are in [CONTRIBUTING.md](CONTRIBUTING.md).

Tests never call Gemini: synthesis in them is fake.

## Code layout

```
lib/
  app/         the composition root: connects the modules, the theme
  screens/     screens and interface strings (ARB, five languages)
  reader/      laying the text out into pages
  playback/    the narration controller, the synthesis queue, the player, the timer, "Download chapter", quote clips
  library/     the shelf and file-based storage, settings, spend
  tts/         the Gemini TTS client, splitting the text into pieces, voices
  translation/ translation, the recap and quote text: Gemini clients, windows, validation, the glossary, caches
  audio/       the audio store and the encoder
  platform/    channels to Android: files, the AAC encoder, the media session, quote export and sharing
  book/        the book model and the FB2 / EPUB / TXT parsers
android/      the Android shell (Kotlin): file intake, the encoder, the player service, the MP4 / Opus quote exporter
test/         tests; the dependency rules between modules are checked by architecture_test.dart
scripts/      environment setup, tests, build, prototype
docs/         architecture, Gemini TTS, releasing, the screen prototype, screenshots
```

Who may depend on whom and why — [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), section 2.

## Documentation

| Document | What it is about |
|---|---|
| [CONTRIBUTING.md](CONTRIBUTING.md) | setting up, running the tests, building an APK, conventions for a pull request |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | modules, the book model, layout, narration, storage, translation, recap, quote cards |
| [docs/GEMINI_TTS.md](docs/GEMINI_TTS.md) | the Gemini TTS request, voices, price, measurements; the translation and recap requests |
| [docs/RELEASING.md](docs/RELEASING.md) | verifying a signed APK; cutting a release |
| [docs/prototype/README.md](docs/prototype/README.md) | the clickable screen prototype, palette, fonts, screens |
| [docs/README.md](docs/README.md) | the index of the documents |
| [CHANGELOG.md](CHANGELOG.md) | what changed for the reader |

If a document and the code disagree, the code is right.

## License

Copyright (C) 2026 Slawa Gorobets

Book AudioReader is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
version (GPL-3.0-or-later). It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more
details. The full text is in the [`LICENSE`](LICENSE) file; if you did not receive it, see
<https://www.gnu.org/licenses/>.

All source files in this repository are under this license unless stated otherwise. The exceptions:

- The fonts Merriweather and Roboto in `assets/fonts/` are under the SIL Open Font License 1.1 (the license texts are
  next to them, the sources are in `assets/fonts/SOURCES.txt`).
- The demo texts in `assets/demo/` are public-domain works (Pushkin, Chekhov) taken from Wikisource; three short
  editorial notes in the Pushkin text are (c) Wikisource contributors, CC BY-SA 4.0. The sources and revisions are in
  `assets/demo/SOURCES.txt`. The demo covers and the illustration are drawn by a script and are under the project
  license.
- The English demo book behind the screenshots above, `test/fixtures/screenshots_en/` (Lewis Carroll, public domain,
  from Project Gutenberg without its markers and license text), is a test fixture and is not part of the app; see its
  `SOURCES.txt`.

The app has no licenses page. The notices of everything it bundles (the project license, the two font licenses, the
demo-text sources with the CC BY-SA attribution, the libraries and the Flutter engine) are inside the APK and are also
attached to each release as `NOTICES.txt`, extracted from the published APK (since 0.1.1; see
[docs/RELEASING.md](docs/RELEASING.md)). The project's own part of them is the [`NOTICES`](NOTICES) file in this
repository.

The author's related projects: DocxAICorrector (translating and preparing books) and AudiobookStudio (narrating a book
to mp3 by chapters).

## Disclaimer

This project is not affiliated with, endorsed by or sponsored by Google. Gemini and Android are trademarks of
Google LLC.
