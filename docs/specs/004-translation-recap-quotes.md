# Spec 004. Book translation before narration, bilingual mode, AI recap, audio quote cards, and download reliability

Status: Draft (2026-12-08; passed Gate 1 blind dual review by Codex Astra and Antigravity Gemini Pro). Implementation starts after monetization and UI decisions are settled.

## 1. Goals and Decisions

- **D1.** Book translation runs behind a `TranslationEngine` port (parallel to `TtsEngine`), so direct Gemini BYOK and any future server proxy share 100% of reader, cache, and player logic.
- **D2.** No whole-book blocking translation on book open. Translation runs lazily in chapter-bounded sliding windows ahead of the reading/listening position, with an optional user-triggered *"Translate chapter ahead"* action.
- **D3.** Translated blocks preserve `Block.index` 1:1 with the parsed book (`lib/book/model.dart`) so pagination, `ReadingPosition`, narration highlighting, footnotes, and Bilingual Mode stay synchronized without duplicating reader or player logic.
- **D4.** Translated text is persisted immutably to disk **before** TTS fingerprinting (`lib/tts/fingerprint.dart`), so repeated listens hit the existing `audio/<fp>.m4a` cache and LLM non-determinism never causes double TTS billing.
- **D5.** Separate structural invalidation (`parserVersion`) from translation provenance (`translatorVersion`, model tier). Never auto-retranslate persisted blocks on app update or settings changes; offer an explicit user-triggered *"Re-translate chapter"* action instead.
- **D6.** Audio Quote Cards render 100% locally on Android (`minSdk 31`, `$0` server cost) and always include a subtle localized attribution watermark (*"Created with Book AudioReader"*).
- **D7.** Offline fallback TTS voices are deferred (unacceptable quality today); Gemini `3.8 Flash-Lite` (standard) and `3.8 Flash` (HD) tiers remain selectable, leaving room for a future self-hosted open TTS fallback on our own servers.

## 2. Requirements

### Stage 0 — Download Reliability (from AudiobookStudio audit)

- **FR-0 (Bounded retry budget for foreground chapter downloads).** `FileChapterDownloads` enforces a bounded retry budget on transient errors (`408`/`429`/`5xx`/timeout/network): maximum **15 minutes of active retry time** (excluding OS Doze/user pause, measured across active request + backoff time) OR **30 consecutive failed attempts** per stalled segment (resetting once a segment succeeds; backoff capped at 30 s; per-attempt HTTP timeouts clamped below remaining budget). On exhaustion or cancellation, download stops cleanly, **always releases the screen wake lock on every terminal path**, and surfaces the last error.

### Stage 1 — Book Translation Before Narration

- **FR-1 (Single-Flight Lazy Sliding-Window Translation).**
  - Translate on demand in windows of **2,500–3,500 source characters** respecting `Block` boundaries and **never crossing chapter boundaries** (a single `Block` > 3,500 chars is translated alone), prefetching **1 window ahead** of the active cursor.
  - Serialize all translation requests per `(bookId, targetLang)` via a single-flight coordinator that coalesces overlapping triggers (`ReadingPosition` prefetch, `SynthesisQueue` prefetch, *"Translate chapter ahead"*, *"Share audio quote"*). Cancellation tokens on book close/delete abort in-flight work and ensure late responses cannot write or recreate deleted files.

- **FR-2 (Strict 1:1 `Block.index` Alignment, Marker Escaping & Lazy Footnotes).**
  - Send `[{"id": block.index, "text": encodedText}, ...]` and require structured JSON output (`response_schema`) returning exact matching `id`s 1:1 (forbidding paragraph merges or splits).
  - Escape literal `<`, `>`, and `[[` in source `encodedText` before encoding inline `italic`/`bold` tags (`<i>`, `<b>`) and `SpanStyle.noteRef` (`[[N_<noteId>]]` preserving original display label metadata).
  - Validate returned `noteId`s against each block's exact source `noteRef` occurrences (rejecting hallucinated, duplicated, or cross-block moved IDs). Strip malformed inline formatting tags gracefully; reattach any dropped footnote at the end of the block as ` [<label>]` so `TextSpanRange` always has a valid visible tap target.
  - Translate `Book.notes` lazily only when the user taps a footnote reference, passing relevant `TranslationMemory` entries and caching keyed by `(bookId, parserVersion, targetLang, noteId)` (with `translatorVersion` stored as provenance).

- **FR-3 (Consistent Entities, Terms, Contrasts, and Actions/Idioms via `TranslationMemory`).**
  - Maintain an append-only `memory.json` per `(bookId, targetLang)` on disk with 4 typed sections (every entry records `firstSeenBlock` for spoiler safety and provenance):
    1. `entities`: characters, places, organizations, titles, artifacts (`source`, `target`, `aliases[]`, `genderNote`, `firstSeenBlock`);
    2. `terms`: technical/domain/worldbuilding concepts (`source`, `target`, `contrastWith[]` for `≠` pairs that must never collapse onto the same target rendering, `firstSeenBlock`);
    3. `actionsIdioms`: recurring signature actions, abilities/skills, idioms, catchphrases, metaphors (`source`, `target`, `note`, `firstSeenBlock`);
    4. `styleCard`: 2–4 line narrative tense, pronoun register (e.g. `ты`/`вы`), and narrator tone.
  - **Bootstrap:** On first translation of a book, seed `TranslationMemory` from book metadata + TOC + the first narrative body window (allowing `styleCard` refinement after skipping frontmatter/epigraphs).
  - **Anti-drift + prefix caching:** Keep the full append-only `memory.json` on disk for canonical **first-seen-wins** enforcement (eviction never deletes canonical history from disk). Inject a deterministic prompt subset (up to 120 entries, prioritizing entities, `contrastWith` pairs, multi-word `actionsIdioms`, and active chapter terms) in the static `system` instruction refreshed at chapter boundaries for Gemini prefix caching, AND pass any newly discovered intra-chapter additions in a dynamic `[CHAPTER GLOSSARY SO FAR]` section in the `user` message (sequencing dependent windows within a chapter through the preceding memory commit) alongside:
    - `[PREVIOUS TRANSLATION]`: last 3–4 already-translated blocks (~600–1,000 chars in the **target language**, read-only);
    - `[LOOKAHEAD SOURCE]`: next 1–2 source blocks (~300 chars, read-only).

- **FR-4 (Guardrails, Bounded Retries, Terminal States, Immutable Persistence & Speech Sync).**
  - Validate every returned window in pure Dart before committing: exact 1:1 `Block.index` set, non-empty output for non-empty spoken blocks, script-pair-aware length bounds, locale-normalized numeric consistency check (excluding `[[N_...]]` markers), and context-leakage check (exempting known `TranslationMemory` phrases). Treat length-ratio and repeated-phrase anomalies as suspicion triggers rather than unconditional rejection on valid repetitions or CJK↔European translations.
  - Failure & retry rules: on validation failure, retry the window once, then bisect recursively down to single-block calls; transient HTTP/network errors (`408`/`429`/`5xx`/timeout) use a finite bounded retry budget matching FR-0 (sharing `FileChapterDownloads`'s budget when triggered during chapter download). On exhaustion or permanent `SAFETY`/`RECITATION`/`4xx` errors, stop dependent synthesis cleanly, preserve already-committed blocks, and surface the sanitized error without leaking API keys (no infinite retries, no missing blocks passed to TTS).
  - Atomically commit `ch_<idx>.json` + reconciled `memory.json` (structural key: `parserVersion` + `targetLang`; provenance metadata: `translatorVersion` + `model`; persisting display text alongside versioned `speechText` with `noteRef`, residual markdown, decorative emojis, and URL->domain cleanup; stripping `U+0301` without NFD decomposition so Latin diacritics like `café` remain intact) **before** making blocks visible to `SynthesisQueue`.
  - Track translation token/dollar spend separately from TTS spend. Provide an explicit user-triggered *"Re-translate chapter"* action.

### Stage 2 — Bilingual Reading Mode & AI Chapter Recap

- **FR-5 (Bilingual Reading Mode, Global Target Language & Decoupled Narration Source).**
  - **Target translation language (global-only):**
    1. *Smart default:* matches the current app interface language (`"Same as interface"` in `SettingsScreen`), so translating a foreign book works in 1 tap with zero setup.
    2. *Global override:* a single `Translation language` row in `SettingsScreen` Group 2 (`Same as interface` + supported target languages). No per-book language picker in the reader `文A` sheet (which keeps only Screen Mode, Narration Source, and a passive link to `Settings`).
    3. *Full disk isolation:* `(bookId, targetLang)` folders (`translations/<targetLang>/ch_<idx>.json` as sparse `blockIndex → TranslatedBlock`, `memory.json`, `recaps/<targetLang>.json`) remain independent; switching the global language preserves old translations on disk for instant `$0` return, initializes the new language cleanly from scratch via FR-1/FR-3 (using `[PREVIOUS SOURCE]` fallback when starting mid-chapter), uses `readingStyleFor(targetLang)` when narrating translation, and resets active playback/downloads via `restartSession()` and `FileChapterDownloads.profileChanged()`.
  - Explicitly separate **View Mode** (`Original` / `Translation` / `Bilingual` — final Bilingual layout decided in prototype) from **Narration Source** (`Original` / `Translation`; in `Bilingual` view, default narration source is `Translation` unless switched to `Original`).
  - Tag `SynthesisQueue` requests and playback events with `(narrationSource, sessionGeneration)`. Toggling narration source invalidates incompatible pending queue items, clamps `ReadingPosition` to the current `Block.index` boundary, and keeps text highlighting synchronized with audio.

- **FR-6 (Spoiler-Free AI Chapter Recap — "What Happened Previously?").**
  - Record an exclusive `endBlock` boundary on every cached chapter summary in `books/<bookId>/recaps/<targetLang>.json` (keyed structurally by `parserVersion`).
  - Persist summaries **only for fully completed chapters** (`endBlock <= currentBlock`); summarize the active in-progress chapter prefix (`[chapter.firstBlock .. currentBlock]`) live without caching it. Exclude any `TranslationMemory` entries with `firstSeenBlock > currentBlock`.
  - Support Original mode (summarizing source text when untranslated) and batch/cap cold-start catch-up with visible progress if Recap is first opened deep in a book.

### Stage 3 — Audio Quote Cards & Quote Export

- **FR-7 (Local Audio Quote Card with Custom User Text Selection & Mandatory Attribution Watermark).**
  - Accessible from reader text selection (*"Audio quote"*) and the player panel (*"Quote"*).
  - **Custom user text selection & fine-trimming:** Long-press on `BookPage` starts a text selection with draggable start/end handles (defaulting to the tapped sentence or paragraph, freely adjustable to any custom substring or cross-paragraph span up to `1,000` characters). The floating pill offers `[Read from here]` + `[Audio quote]`. Inside the Audio Quote Builder, start/end trim handles remain available so the user can fine-tune the exact quote boundaries (including when opened from the Player Panel).
  - **Audio resolution (D4-safe, zero fabricated timestamps):**
    1. Check `AudioStore.has(fingerprint(selectedSpeechText, profile, formatId), bookId: book.id)` first: when the user's selection matches an already-cached whole block or segment, reuse that cached audio immediately at `$0` / `0` credits.
    2. For custom sub-block or cross-block selections, synthesize the exact `selectedSpeechText` on demand via `TtsEngine` (showing the duration/credit estimate before confirming when cloud-billed) and store the resulting clip in an LRU-bounded `quotes_cache/<fp>.m4a` (reused at `$0` across theme/format switches, cleared by `clearAllNarration` / book deletion, and never mutating the book's reading `audio/` cache).
  - **Bilingual custom quotes:** Whole-block selections pair 1:1 via `Block.index`. For custom sub-block selections, auto-preselect the matching sentence index in the paired parent block when sentence counts match (otherwise prefill the parent block) and expose direct start/end trim handles on the paired snippet inside the Quote Builder. For Bilingual Quote on an untranslated block, trigger single-block translation on demand and use the active narration source (default Translation, toggleable to Original in the Builder).
  - Android `minSdk 31` rendering pipeline (`$0` server cost): render the static card (3 themes: blurred cover / warm paper / night indigo, Merriweather typography, book title/author, mandatory localized attribution watermark *"Created with Book AudioReader"*, plus Bilingual Quote preset) **once** in Flutter to a single bitmap/texture, then composite only the animated waveform + progress bar natively onto `MediaCodec.createInputSurface()` (hardware Canvas/GLES; zero 900-frame PlatformChannel RGBA transfers). Align all video dimensions to 16px multiples (`1080×1920` for `9:16`, `1088×1360` or `1080×1344` for `4:5`, `1080×1080` for `1:1`) with `c2.android.avc.encoder` fallback.
  - For multi-block audio or Telegram `.ogg` voice note export: decode source `.m4a` to PCM → concat/resample → re-encode (AAC for MP4, 48 kHz `audio/opus` with valid `OpusHead` CSD for `MUXER_OUTPUT_OGG`). Auto-evict temporary exported quote files from cache after sharing.

- **FR-8 (Markdown Quote Export).**
  - One-tap copy/share of the user-selected quote text (optional original+translation, book title, author, chapter) as clean Markdown for Obsidian, Notion, or Telegram Saved Messages.

## 3. Acceptance Criteria

- **SC-1.** Full `scripts/test.sh` is green; all translation, recap, and quote tests use fake engines (zero live Gemini calls).
- **SC-2.** Cross-window translation preserves canonical translations for seeded `entities`, `terms` (with `≠` contrasts), and `actionsIdioms` both across chapters and between windows within the same chapter; re-opening the book performs 0 re-translation calls and reuses existing `audio/<fp>.m4a` files when audio is retained and voice settings are unchanged.
- **SC-3.** Validation tests show both firing and silent cases for 1:1 ID mismatch, footnote escaping/recovery, valid repeated phrases, locale-normalized numbers, CJK↔European length bounds, `U+0301` vs Latin diacritics, and finite degradation exhaustion.
- **SC-4.** AI Recap tests verify zero text and zero `TranslationMemory` entries after `ReadingPosition` are ever used, including rewind after reading ahead with cached chapter summaries.
- **SC-5.** On a physical Android device (`minSdk 31`), Audio Quote Card export produces valid playable MP4 (`9:16`, `4:5`, `1:1`) and Telegram `.ogg` Opus voice note containing the localized attribution watermark; custom sub-paragraph user selections synthesize the exact selected text once into `quotes_cache/` and perform `0` re-synthesis calls when switching aspect ratios, themes, or `.ogg` export, while whole-block selections reuse existing `audio/<fp>.m4a` at `0` cost.
- **SC-6.** `FileChapterDownloads` stops cleanly and releases the screen wake lock on exhaustion (15 min active time or 30 attempts) and cancellation.

## 4. Out of Scope

- Monetization, billing, subscription tiers, and Cloud Run proxy (covered separately in monetization spec).
- Offline/local fallback TTS voices (deferred until quality is acceptable or a self-hosted open model is deployed).
- Referral mechanics, marketing guides/articles, and standalone web/Telegram 1-paragraph interactive demo (tracked outside the Android APK).

## 5. Changelog

- **2026-12-08:** Drafted Spec 004 and passed Gate 1 blind dual review (Codex Astra + Antigravity Gemini Pro). All confirmed `[P0]`/`[P1]`/`[P2]` findings (single-flight coordinator, chapter-bounded windows, intra-chapter glossary delta injection, append-only disk memory + `parserVersion` vs provenance split, finite retry budgets & terminal states, spoiler-safe `endBlock` recap boundary, whole-block quote audio alignment, static-card + native `MediaCodec` Surface waveform rendering with 16px-aligned dimensions and 48 kHz Opus `.ogg` export, decoupled view vs narration source) incorporated before implementation.
- **2026-12-08 (Owner review follow-up):** Updated `FR-7`, `FR-8`, and `SC-5` to support custom user text selection with draggable start/end handles (`<= 1,000` chars) on `BookPage` and in the Quote Builder, reusing `AudioStore` when matching a cached block/segment and synthesizing exact custom spans into an isolated `quotes_cache/`.
- **2026-12-08 (Target language simplification):** Simplified `FR-5` to a global-only `Translation language` setting (`"Same as interface"` default + `SettingsScreen` Group 2 override), removing per-book target language switching and cross-language glossary merging while preserving full `(bookId, targetLang)` cache isolation on disk.
