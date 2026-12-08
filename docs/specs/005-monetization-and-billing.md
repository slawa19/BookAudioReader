# Spec 005. Monetization, Google Play Billing, Credit Wallet, and Cloud Run Proxy

Status: Draft (2026-12-08; passed Gate 1 blind dual review by Codex Astra and Antigravity Gemini Pro). Implementation starts after owner approval of this spec and the UI prototypes.

## 1. Goals and Decisions

- **D1 (Open-Core Split & GPL-3.0 Compliance).** Keep the open-source core (offline reader for `FB2`/`FB2.ZIP`/`EPUB`/`TXT`, BYOK Gemini TTS/Translation, local `AudioStore`, player, and Dart ports `TtsEngine`, `TranslationEngine`, `BillingAccountPort`, `PaywallPort`, `PlaybackBufferPolicy`, `ChapterDownloadPolicy`, `VoiceSampleAssetPort`) clean under `GPL-3.0` with zero proprietary Google Play Billing, RevenueCat, or Firebase SDK dependencies in the FOSS build (`FLAVOR=foss`). Commercial Google Play builds (`FLAVOR=play`) inject commercial adapters (`CloudProxyTtsEngine`, `CloudProxyTranslationEngine`, `RevenueCatBillingAdapter`, `FirebaseAuthAppCheckAdapter`, `AdaptiveCloudBufferPolicy`, `FirstPurchaseDownloadPolicy`, and bundled static voice preview assets) behind those ports. The sole copyright holder retains dual-distribution rights; any future external contributions to shared modules require a CLA or permissive core separation.
- **D2 (Zero-Sign-In Free Core & Bidirectional `ServiceMode`).** Offline reading and personal Gemini API key mode (**BYOK**) require **no sign-in** and make **zero** calls to company servers. Google Sign-In (`Firebase Auth`) and `Firebase App Check` (Play Integrity) are invoked lazily only when claiming the one-time trial or initiating a Google Play purchase, so balances survive device changes. Persist an explicit `ServiceMode` (`cloud` | `byok` | `unconfigured`) in `AppSettings`, supporting both bidirectional transitions cleanly:
  - **Subscription / Cloud → BYOK:** Entering a personal Gemini API key does **not** sign out, delete the cloud wallet, or cancel Google Play billing. Group 1 of `SettingsScreen` shows a `ServiceMode` segmented switch (`Cloud` | `Personal key`). When the user switches `ServiceMode` to `byok` while `subscriptionStatus == "active"` (auto-renewing), Settings shows an inline non-blocking notice stating that their Google Play subscription remains active until cancelled, with a direct link to `https://play.google.com/store/account/subscriptions`.
  - **BYOK → Subscription / Trial (Cloud):** Claiming the trial or completing a Google Play purchase automatically switches `ServiceMode` to `cloud` while **preserving** the saved personal key in `flutter_secure_storage`, so the user can switch back to `byok` at any time (for example, if monthly cloud hours run out mid-cycle) with 1 tap and without re-entering the key.
  - `ServiceMode` is **never** included in `fingerprint(text, profile, formatId)` (`lib/tts/fingerprint.dart`), so switching between `cloud` and `byok` reuses cached `.m4a` audio and translated chapters at `$0`.
- **D3 (Integer Credit Ledger & 2027 Gemini Tiers).** Ledger accounts use integer credits where `1 credit = $0.001` of raw Gemini API cost (`actualCredits = max(1, ceil(rawCostUsd * 1000))` for any non-zero billable call; `0` on proven zero-usage failure). Users always see remaining balance converted to hours and minutes for the currently active voice tier:
  - **Standard Voice (`gemini-3.8-flash-lite-tts`, cloud default):** `$12.00/1M` audio output tokens + `$1.00/1M` text input tokens (`~1,093 cr/h` at 25 audio tokens/s + ~0.25 input tokens/char).
  - **Studio HD Voice (`gemini-3.8-flash-tts`, optional `~1.5×` rate):** `$18.00/1M` audio output tokens + `$1.00/1M` text input tokens (`~1,633 cr/h`).
  - **AI Translation & Spoiler-Free Recap (`gemini-3.1/3.5-flash-lite` text):** covered by active subscription fair-use allowance or trial Chapter 1 allowance; **not** deducted from TTS voice credits.
  - Offline Android TTS and Fish Audio are excluded. A future self-hosted open TTS model may plug into the same server proxy behind a third tier without client protocol changes.
- **D4 (Responsibility Split & Thin Client).**
  - **Google Play Billing** (`15%` Small Business Program: `10%` service + `5%` billing) acts as Merchant of Record for worldwide VAT.
  - **RevenueCat** handles Play Billing receipt validation, subscription renewals, cancellations, refunds, remote Paywall UI, and server webhook delivery (`$0/mo` up to `$2,500` MTR, `1%` above). RevenueCat is **never** called per paragraph for credit deductions.
  - **Cloud Firestore** (Blaze plan — preserves the 50k reads / 20k writes / 20k deletes daily free quota without hard outages above 20k writes) is the sole authoritative wallet, idempotency, store-transaction, and trial anti-abuse ledger.
  - **Google Cloud Run** (`europe-west1`, stateless Node.js 22/TypeScript service) is the sole trusted writer to Firestore and holder of the server Gemini API key. The Android client does **not** embed the Firestore client SDK and never writes balances directly; it reads wallet state via `GET /v1/wallet`. Both Cloud Run egress and Gemini API appear on the single monthly **Google Ireland Limited** invoice.
- **D5 (Approved Pricing Catalog & Entitlements).**
  - **Free Forever:** Offline reader + unlimited BYOK (`$0`, no sign-in).
  - **One-Time Trial (Google Sign-In + App Check):** `250 cr` (`trialCredits`, `~14–15 min` Standard) + 1 free Chapter 1 translation allowance (up to `60,000` source chars / 1 chapter).
  - **Monthly & Annual Subscriptions** (subscription credits spend before permanent packs and reset on each monthly cycle):
    - `Read & Translate`: `$6.99/mo` or `$49.99/yr` — `1,500 cr/month` (`~1.4 h` Standard) + `5,000,000` source chars / 30-day translation+recap fair-use (~10 books/mo).
    - `Listener` *(Hero)*: `$14.99/mo` or `$119.99/yr` — `4,500 cr/month` (`~4.1 h` Standard / `~2.8 h` HD) + `5,000,000` source chars / 30-day.
    - `Avid Reader`: `$29.99/mo` or `$239.99/yr` — `10,500 cr/month` (`~9.6 h` Standard / `~6.4 h` HD) + `10,000,000` source chars / 30-day.
  - **Annual Monthly Rollover:** Annual subscribers (`plan.billingPeriod == "annual"`, `subscriptionStatus in {"active", "grace", "cancelled"}`, and `now < effectiveDeadlineMs`) receive exactly **12** monthly `subscriptionCredits` allotments (`grantMonthIdx` in `0..11`) via **lazy in-transaction rollover**:
    - `intervalMs = (subscriptionExpiresAtMs - subscriptionCycleStartMs) / 12`
    - `targetIdx = min(11, floor((now - subscriptionCycleStartMs) / intervalMs))`
    - When `targetIdx > subscriptionGrantMonthIdx`: reset `subscriptionCredits = monthlyCredits` (do not accumulate unused credits across months), advance `subscriptionGrantMonthIdx = targetIdx`, update `subscriptionGrantId = "${subscriptionCycleStartMs}_${targetIdx}"`, and increment `walletRevision`.
  - **Permanent Credit Packs (never expire, spent after trial & subscription):** `Pack 3h` (`$9.99`, `3,000 cr`) and `Pack 8h` (`$24.99`, `8,500 cr`). The `$4.99` Pack S is excluded from the primary paywall.
- **D6 (Server-Side Audio Compression & `AudioStore` Seam).** Gemini returns 24 kHz mono WAV/PCM (`~170 MB/h` raw, `~220 MB/h` base64 JSON). Cloud Run transcodes audio in memory/ephemeral `/tmp` before responding to the client, cutting mobile data and Cloud Run egress by ~10× (`~$0.002/h` egress):
  - `aac_m4a` *(default)*: AAC-LC `48 kbps`, 24 kHz mono in M4A (`faststart`, `~21.6 MB/h`), matching Android `AudioStore` `.m4a` containers and Spec 004 `MediaExtractor` quote stitching with zero client transcoding.
  - `opus_ogg` *(optional)*: Opus `32 kbps`, 48 kHz mono in Ogg (`~14.4 MB/h`).
  - Because `ffmpeg -movflags +faststart` requires a seekable output, Cloud Run writes output to `/tmp/<requestId>.m4a` (cleaned in `finally`) or streams validated `frag_keyframe+empty_moov` tested against Android `MediaExtractor`. Canonical format selection is body `format` (`"aac_m4a"` | `"opus_ogg"`, with `Accept-Audio-Format` header as fallback).
  - Client extends `AudioStore` with `putEncoded(fingerprint, bytes, formatId, {bookId})` so pre-compressed responses are atomically written to disk without decode-reencode loss; `formatId` remains part of `fingerprint(text, profile, formatId)`.
- **D7 (Privacy & Zero-Text Logging).** Cloud Run never logs, persists, or traces book text, chapter titles, translated output, or prompts. Request validation errors and uncaught exception handlers explicitly strip `text`, `blocks`, `sourceText`, and `style` before writing structured logs. Logs record only HMAC-anonymized `uidHash`, `requestId`, endpoint, model ID, `charCount`, credit deltas, `walletRevision`, HTTP status, and latency.
- **D8 (Legal & Accounting Prerequisites).** Estonia OÜ registers full `KMKR` (`24%` VAT ID) from day 1 for EU B2B reverse charge on the unified Google Ireland Limited invoice, enrolls manually in the Google Play `15%` Small Business Program prior to launch, and closes monthly accounting with two documents: (1) Google Play payout statement and (2) unified Google Ireland invoice.

## 2. Requirements

- **FR-1 (Cloud Run Proxy API, Resource Bounds & Security Middleware).**
  - Host in `europe-west1` over HTTPS only (`--min-instances=0`, `--max-instances=10`, `1 vCPU`, `1 GiB` RAM, `--concurrency=6`, `timeout=60s`).
  - Enforce an instance-local transcode concurrency semaphore (`<= 4` concurrent `ffmpeg` jobs) and cap decoded Gemini PCM payload at `<= 25 MB` (~540 s at 24 kHz mono) so worst-case memory remains safely inside `1 GiB` RAM.
  - Apply a `40 s` `AbortController` timeout on upstream Gemini fetches (strictly below Cloud Run's `60 s` request timeout) so hung upstream calls settle reservations cleanly before process termination.
  - Every `/v1/*` client endpoint requires:
    1. Valid `Authorization: Bearer <Firebase ID Token>` (`verifyIdToken(token, checkRevoked)` with `checkRevoked = true` on `/v1/trial/claim` and `/v1/account`);
    2. Valid `X-Firebase-AppCheck` token verified via Firebase Admin SDK. Replay protection (`consume: true`, using a fresh limited-use App Check token on every HTTP attempt) is enabled **only** on `POST /v1/trial/claim` and `DELETE /v1/account`; `/v1/tts`, `/v1/translate`, `/v1/recap`, and `/v1/wallet` use standard cached Play Integrity App Check tokens (`consume: false`) to avoid exhausting Play Integrity daily quota and adding per-paragraph attestation latency;
    3. Strict input allowlists and payload caps:
       - `POST /v1/tts`: `model` in `{"gemini-3.8-flash-lite-tts", "gemini-3.8-flash-tts"}`, `voiceId` in the 30 documented Gemini voices, `text` non-empty and `<= 4,000` UTF-16 chars, `style` `<= 300` chars, `format` in `{"aac_m4a", "opus_ogg"}`, mandatory `Idempotency-Key` matching `^[A-Za-z0-9_-]{16,64}$`.
       - `POST /v1/translate`: `targetLang` BCP-47 tag, `blocks` JSON array (`blocks.length <= 100`, `<= 12,000` total source chars), optional `isTrialChapterOne` flag with `bookIdHash` (`^[a-f0-9]{16,64}$`), `trialChapterIndex` (`int >= 0`), and `trialChapterCompleted` (`bool`).
       - `POST /v1/recap`: `targetLang`, `mode` (`chapter` | `prefix`), source text `<= 30,000` chars.
       - `GET /v1/wallet`: returns current wallet snapshot (`walletRevision`, `trialCredits`, `subscriptionCredits`, `packCredits`, `pendingReservationsCount`, `planId`, `subscriptionStatus`, `subscriptionExpiresAtMs`, `graceExpiresAtMs`, `translationWindowStartMs`, `translationCharsUsed`, `translationCharsLimit`, `trialChapterUsed`, `trialTranslatedChars`, `firstPaidPurchaseAtMs`, `serverTimeMs`), lazily executing any due expiration, stale reservation sweep, or annual monthly rollover inside a Firestore transaction before returning.
       - `POST /v1/trial/claim`: requires `X-Device-Id` (client-scoped Android ID salted & HMAC-SHA256 hashed on server with `DEVICE_PEPPER` secret — never stored raw).
       - `DELETE /v1/account`: revokes tokens, deletes `users/{uid}` and active reservations, marks account deleted, and deletes the Firebase Auth user (see FR-9).
       - `POST /v1/webhooks/revenuecat`: authenticated solely by constant-time comparison against `REVENUECAT_WEBHOOK_SECRET` Bearer header (no Firebase/App Check headers).
  - Enforce a per-user concurrent in-flight limit (`activeReservationIds.length < 3`, returning `429 too_many_in_flight` if exceeded; matches client `synthesisConcurrency = 2` + 1 voice/quote headroom).
  - Never leak the server Gemini API key or internal stack traces in HTTP responses or logs.

- **FR-2 (Firestore Schema & Atomic Reserve → Reconcile Ledger).**
  - Collections:
    - `users/{uid}`: `{ walletRevision: int, trialGranted: bool, trialCredits: int, trialChapterUsed: bool, trialBookIdHash?: string, trialChapterIndex?: int, trialTranslatedChars: int, subscriptionCredits: int, packCredits: int, activeReservationIds: string[], planId?: string, billingPeriod?: "monthly"|"annual", subscriptionStatus: "none"|"active"|"grace"|"cancelled"|"expired"|"paused", subscriptionCycleStartMs?: int, subscriptionExpiresAtMs?: int, graceExpiresAtMs?: int, subscriptionGrantMonthIdx?: int, subscriptionGrantId?: string, lastSubEventAtMs?: int, translationWindowStartMs?: int, translationCharsUsed: int, firstPaidPurchaseAtMs?: int, velocityEvents: [{id: string, tsMs: int, credits: int}], updatedAtMs: int }`.
    - `reservations/{uid}_{idempotencyKey}`: `{ uid, status: "in_flight"|"settled", outcome?: "charged"|"refunded"|"billable_failure"|"server_loss_refunded"|"stale_refunded", reservedFrom: { trial: int, sub: int, pack: int }, reservedTotal: int, grantId?: string, createdAtMs: int, expiresAt?: Timestamp (set to +24h ONLY when settled; null while in_flight) }`.
    - `store_transactions/{transactionKey}`: `{ uid, kind: "sub_grant"|"pack"|"upgrade", productId: string, grantCredits: int, status: "applied"|"reversed", updatedAtMs: int }` (no TTL; prevents refund-before-purchase replay and double grants).
    - `webhook_events/{eventId}`: `{ type, uid, processedAtMs: int, expiresAt: Timestamp (90d TTL) }`.
    - `demo_devices/{deviceHash}`: `{ grantedAtMs: int, uidHash: string }` (no TTL; permanent heuristic deterrent).
    - `deleted_accounts/{uid}`: `{ deletedAtMs: int }` (no TTL; prevents late webhooks from recreating deleted user docs).
    - `system/trial_budget_{YYYY-MM-DD}`: `{ claimedLiabilityUsd: double, claimCount: int, updatedAtMs: int }` (updated ONLY on `POST /v1/trial/claim`).
  - **Lazy Maintenance Helper (run at start of `/v1/wallet`, `/v1/tts`, `/v1/translate`, `/v1/recap` transactions):**
    1. **Stale reservation sweep:** Iterate `user.activeReservationIds` (max 3 docs, read directly by ID — zero composite index required). For each reservation where `status == "in_flight"` and `now - createdAtMs > 120_000`, atomically refund `reservedFrom` (checking `grantId` for `sub`), set reservation `status = "settled"`, `outcome = "stale_refunded"`, `expiresAt = now + 24h`, set its `velocityEvents` entry `credits = 0`, and remove its ID from `activeReservationIds`.
    2. **Authoritative deadline expiration:** Compute `effectiveDeadlineMs = subscriptionStatus == "grace" ? (graceExpiresAtMs ?? subscriptionExpiresAtMs) : subscriptionExpiresAtMs`. If `subscriptionStatus in {"active", "grace", "cancelled"}` and `effectiveDeadlineMs != null` and `now >= effectiveDeadlineMs`, expire locally: set `subscriptionStatus = "expired"`, `subscriptionCredits = 0`, clear `subscriptionCycleStartMs`, `subscriptionExpiresAtMs`, `graceExpiresAtMs`, `subscriptionGrantMonthIdx`, `subscriptionGrantId`.
    3. **Annual monthly rollover:** Run D5 rollover if `billingPeriod == "annual"` and `subscriptionStatus in {"active", "grace", "cancelled"}`.
    4. **Translation window reset:** If `translationWindowStartMs == null` or `now - translationWindowStartMs >= 30 * 86400_000`, reset `translationWindowStartMs = now` and `translationCharsUsed = 0`.
  - **Reservation Formula (`POST /v1/tts`):**
    - Upper-bound duration: `estSeconds = max(3.0, text.length * 0.095)`.
    - `estAudioTokens = ceil(estSeconds * 25)`, `estInputTokens = ceil(text.length * 0.5) + 100`.
    - `rawEstimate = ceil((estAudioTokens * audioDollarsPerM + estInputTokens * inputDollarsPerM) / 1000)` (`12`/`18` audio, `1` input).
    - `reserveCredits = clamp(rawEstimate, 5, 600)`; `minExpectedCredits = max(1, ceil(text.length * 0.055 * 25 * audioDollarsPerM / 1000))`.
  - **Atomic Pre-Call Transaction (`POST /v1/tts`):**
    1. Run Lazy Maintenance Helper.
    2. Read `reservations/{uid}_{idempotencyKey}`: if `"in_flight"` → return `409 idempotency_in_flight`; if `"settled"` → return `409 idempotency_already_settled` with `outcome` (`"charged"` | `"refunded"` | ...).
    3. If `activeReservationIds.length >= 3` → return `429 too_many_in_flight`.
    4. If within 48h guard (`now - firstPaidPurchaseAtMs < 48h`), prune `velocityEvents` older than `now - 3600_000` and check `sum(velocityEvents.credits) + reserveCredits <= 4000` (see FR-5).
    5. Compute `totalBalance = trialCredits + subscriptionCredits + packCredits`.
       - Normal: if `totalBalance >= reserveCredits`, `charge = reserveCredits`.
       - **Tail-drain:** if `totalBalance < reserveCredits` AND `activeReservationIds.isEmpty` AND `totalBalance >= minExpectedCredits`, `charge = totalBalance`.
       - Else abort with `402 insufficient_credits`.
    6. Deduct `charge` in order `trialCredits → subscriptionCredits → packCredits`, append `idempotencyKey` to `activeReservationIds`, append velocity event (if in 48h window) with `credits: charge`, increment `walletRevision`, and write `reservations/{uid}_{idempotencyKey}` (`status: "in_flight"`, `grantId: user.subscriptionGrantId`, `expiresAt: null`).
  - **Atomic Post-Call Reconciliation Transaction (`POST /v1/tts`):**
    - Assert `userSnap.exists` AND `resSnap.exists` AND `res.status == "in_flight"`; if already settled (e.g., swept during a slow call), abort cleanly without modifying balances or `activeReservationIds`.
    - Classify upstream + transcode result into three paths:
      1. **Valid encoded audio:** compute `actualCredits = max(1, ceil((audioTokens * audioRate + inputTokens * inputRate) / 1000))` (fallback `ceil(pcmSeconds * 25 * audioRate / 1000)` if `usage` omitted). Set `outcome = "charged"`.
      2. **Proven zero-usage failure / aborted timeout / `0`-frame empty PCM:** `actualCredits = 0`, `outcome = "refunded"` (full refund; no user charge).
      3. **Billable upstream error (`usage > 0` on error) OR server-side `ffmpeg` transcode error after valid Gemini audio:** if server `ffmpeg` transcoding failed after receiving Gemini audio, refund user (`userCharge = 0`, `outcome = "server_loss_refunded"`) and record `internalLossCredits` in logs so users never pay for a server encoding defect; if Gemini returned a permanent content error with nonzero `usage`, settle `userCharge = actualCredits`, `outcome = "billable_failure"`.
    - Settle `delta = userCharge - reservedTotal`:
      - If `delta <= 0`: refund `-delta` in inverse order (`pack` up to `reservedFrom.pack` → `sub` up to `reservedFrom.sub` **only if `user.subscriptionStatus in {"active", "grace", "cancelled"}` AND `user.subscriptionGrantId == res.grantId`**, otherwise discard expired/rolled-over `sub` refund → `trial` up to `reservedFrom.trial`).
      - If `delta > 0`: deduct `min(delta, totalBalance)` in order `trial → sub → pack` (floors at `0`).
    - Update `velocityEvents` item matching `idempotencyKey` from `reservedTotal` to `userCharge` (if still inside 60m window; prune expired items).
    - Set `res.status = "settled"`, `res.outcome = outcome`, `res.expiresAt = now + 24h`, remove `idempotencyKey` from `activeReservationIds`, and increment `walletRevision`.
    - Return audio bytes (on success) + headers `X-Wallet-Revision`, `X-Balance-Total`, `X-Balance-Sub`, `X-Balance-Pack`, `X-Balance-Trial`, `X-Credits-Charged`, `X-Audio-Format`.

- **FR-3 (RevenueCat Webhook Processing & Subscription Lifecycle).**
  - Verify `Authorization: Bearer <REVENUECAT_WEBHOOK_SECRET>` in constant time. Return `200 OK` immediately after idempotent commit.
  - Gate on environment: if `event.environment !== EXPECTED_RC_ENV` (e.g., `"SANDBOX"` hitting production), log and return `200 OK` without modifying balances. Return `200 OK` on `TEST` events.
  - Validate `app_user_id` is a valid Firebase `uid` (reject anonymous `$RCAnonymousID:*` client purchases by requiring Firebase Sign-In before `Purchases.logIn(uid)` + `purchasePackage()`). If `deleted_accounts/{uid}` exists, acknowledge `200 OK` without recreating `users/{uid}`.
  - Run a single Firestore transaction per webhook:
    - Check `webhook_events/{event.id}`: if present, return `200 OK` (`idempotent_duplicate`).
    - Map `product_id` (and `new_product_id` for `PRODUCT_CHANGE`) via server-side allowlist to `{ kind: "sub"|"pack", planId, billingPeriod, monthlyCredits, packCredits }`.
    - Key financial grants/reversals in `store_transactions/{transactionKey}` (`event.transaction_id` for packs/upgrades; `${event.original_transaction_id}_${event.purchased_at_ms}` for sub cycles) so **refund-before-purchase** records `status: "reversed"` and blocks any later purchase webhook for that transaction from granting credits, and **lifecycle ordering** (`lastSubEventAtMs`) never suppresses a delayed financial grant (`INITIAL_PURCHASE` / `RENEWAL`):
      - `NON_RENEWING_PURCHASE` (`Pack 3h` / `Pack 8h`): if `store_transactions/{transactionKey}` is not `"applied"` and not `"reversed"`, increment `packCredits += packCredits`, mark `"applied"`, set `firstPaidPurchaseAtMs` if null.
      - `INITIAL_PURCHASE` / `RENEWAL`: if `store_transactions/{transactionKey}` is not `"applied"` and not `"reversed"`, set `planId`, `billingPeriod`, `subscriptionCycleStartMs = event.purchased_at_ms`, `subscriptionExpiresAtMs = event.expiration_at_ms`, `subscriptionGrantMonthIdx = 0`, `subscriptionGrantId = "${event.purchased_at_ms}_0"`, `subscriptionCredits = monthlyCredits`, `translationWindowStartMs = event.purchased_at_ms`, `translationCharsUsed = 0`, `firstPaidPurchaseAtMs ??= now`, mark `"applied"`; update `subscriptionStatus = "active"` only if `event.event_timestamp_ms >= (user.lastSubEventAtMs ?? 0)` (so a delayed `RENEWAL` still installs credits/dates without un-cancelling a newer `CANCELLATION`).
      - `PRODUCT_CHANGE`: resolve new SKU from `event.new_product_id`. If `newPlan.monthlyCredits > oldPlan.monthlyCredits` (immediate Play upgrade): if `store_transactions/{upgradeKey}` not applied/reversed, add `delta = newPlan.monthlyCredits - oldPlan.monthlyCredits` to `subscriptionCredits`, update `planId` & `billingPeriod` & `subscriptionExpiresAtMs = event.expiration_at_ms`, mark `"applied"`. If `newPlan.monthlyCredits <= oldPlan.monthlyCredits` (downgrade or billing-period change effective at next renewal on Play): keep current `subscriptionCredits` and `planId` until `RENEWAL`.
      - `CANCELLATION`:
        - If `event.cancel_reason == "CUSTOMER_SUPPORT"` (Play refund/voided purchase): mark `store_transactions/{transactionKey}` as `"reversed"`; if subscription, set `subscriptionStatus = "expired"`, `subscriptionCredits = 0`, clear cycle/expiration fields; if pack, set `packCredits = max(0, packCredits - packCredits)`.
        - Otherwise (normal user cancel): if `event.event_timestamp_ms >= (user.lastSubEventAtMs ?? 0)`, set `subscriptionStatus = "cancelled"` — keep remaining `subscriptionCredits` and translation access until `subscriptionExpiresAtMs`.
      - `UNCANCELLATION`: if `event.event_timestamp_ms >= (user.lastSubEventAtMs ?? 0)` and `now < subscriptionExpiresAtMs`, set `subscriptionStatus = "active"`.
      - `BILLING_ISSUE`: if `event.event_timestamp_ms >= (user.lastSubEventAtMs ?? 0)`, set `subscriptionStatus = "grace"` and `graceExpiresAtMs = event.grace_period_expiration_at_ms ?? (subscriptionExpiresAtMs + 7 * 86400_000)`.
      - `SUBSCRIPTION_EXTENDED`: update `subscriptionExpiresAtMs = max(subscriptionExpiresAtMs ?? 0, event.expiration_at_ms)`.
      - `SUBSCRIPTION_PAUSED`: set `subscriptionStatus = "paused"` (Play pause disabled in Play Console if unused; handled cleanly if received).
      - `EXPIRATION`: match current cycle (`event.purchased_at_ms == subscriptionCycleStartMs` or `event.event_timestamp_ms >= (user.lastSubEventAtMs ?? 0)`), set `subscriptionStatus = "expired"`, `subscriptionCredits = 0`, clear cycle/expiration/grantId fields (never touch `packCredits`).
      - `TRANSFER`: disable cross-user transfers in RevenueCat project settings; if received, log alert and acknowledge `200` without duplicating credits.
    - Always increment `walletRevision` on state mutation and record `webhook_events/{event.id}` (`90d TTL`).

- **FR-4 (Trial Anti-Abuse & Global Daily Trial Budget Cap).**
  - `POST /v1/trial/claim` runs a Firestore transaction:
    1. Read `users/{uid}`, `demo_devices/{deviceHash}`, and `system/trial_budget_{UTC_YYYY_MM_DD}`.
    2. If `users/{uid}.trialGranted == true` → return `409 trial_already_claimed` (client refreshes wallet).
    3. If `demo_devices/{deviceHash}` exists → return `403 trial_device_used`.
    4. Reserve **full granted trial liability** at claim time: `claimLiabilityUsd = 0.27` (`250 cr` TTS = `$0.25` + Ch.1 translation = `$0.02`). If `budget.claimedLiabilityUsd + claimLiabilityUsd > DAILY_TRIAL_BUDGET_USD` (default `$20.0`) → return `503 trial_budget_exhausted`.
    5. Set `users/{uid}.trialGranted = true`, `users/{uid}.trialCredits = 250`, increment `walletRevision`, create `demo_devices/{deviceHash}`, and increment `system/trial_budget_{date}.claimedLiabilityUsd += 0.27`, `claimCount += 1`.
  - Note: `POST /v1/tts` never writes to `system/trial_budget_{date}`, eliminating single-document write contention during playback. Note also that `X-Device-Id` (Android ID) is a low-friction heuristic rather than hardware-bound attestation; `DAILY_TRIAL_BUDGET_USD` + Google Sign-In + Play Integrity `App Check` (`consume: true`) provide the hard financial ceiling.
  - Trial translation (`POST /v1/translate` with `isTrialChapterOne: true`): allowed only when `trialGranted == true`, `!trialChapterUsed`, `bookIdHash` matches `(trialBookIdHash ?? bookIdHash)`, `trialChapterIndex` matches `(user.trialChapterIndex ?? trialChapterIndex)`, and cumulative `trialTranslatedChars + requestChars <= 60,000`. Atomically reserve/increment `trialTranslatedChars` pre-call (and set `trialChapterUsed = true` when `trialChapterCompleted == true` or `trialTranslatedChars >= 60_000`; refund chars on proven `0`-usage provider failure).
  - `503 trial_budget_exhausted` surfaces a localized message explaining today's free trial quota is full and offering paid plans or immediate free BYOK/offline reading.

- **FR-5 (48-Hour First-Purchase Bulk-Download Guard & Consumption Reporting).**
  - Server records immutable `firstPaidPurchaseAtMs` on the user's first paid `INITIAL_PURCHASE` or `NON_RENEWING_PURCHASE` (and `WalletStore` caches `firstPaidPurchaseAtMs` locally so offline cold-starts honor the guard).
  - While `now - firstPaidPurchaseAtMs < 48 * 3600 * 1000`:
    1. **Client guard (`ChapterDownloadPolicy`):** *"Download chapter"* in TOC/Reader checks `wallet.isInFirstPurchaseGuard` and disables bulk pre-generation with an inline explanation that streaming playback works immediately and chapter downloads unlock after 48 hours (BYOK mode is never restricted).
    2. **Server velocity guard:** `POST /v1/tts` tracks settled + in-flight credits over a sliding `60`-minute window on `users/{uid}.velocityEvents`. Pre-call checks `sum(credits in last 60m) + reserveCredits <= 4000` (`4,000 cr/60m` supports uninterrupted `2×` Studio HD `~3,266 cr/h` playback while blocking automated full-book scraping). On settlement/sweep, the entry's `credits` is reconciled from `reserveCredits` to `userCharge` (`0` on failure). Exceeding `4,000` returns `HTTP 429` with `{"code": "first_purchase_rate_limit", "retryAfterSeconds": ...}` calculated from the oldest events that must expire to fit `reserveCredits`.
  - **Consumption telemetry:** After non-trivial usage on a non-renewing pack or initial purchase during the refund window, report digital consumption state via Google Play / RevenueCat configuration to deter download-and-refund abuse.

- **FR-6 (Adaptive Playback Pre-Buffer in Cloud Mode).**
  - Extract buffer target selection in `FileNarrationController` / `SynthesisQueue` behind `PlaybackBufferPolicy`:
    - `ByokBufferPolicy`: fixed `120 s` (preserves current `reserveTarget = Duration(seconds: 120)`).
    - `AdaptiveCloudBufferPolicy` (active when `ServiceMode == cloud`):
      - Start at **`35 s`** (within approved `30–45 s` window).
      - Track `continuousListeningElapsed` across active playback (`playing` state).
      - Once `continuousListeningElapsed >= 150 s` (2.5 min), expand reserve target to **`105 s`** (within `90–120 s` window).
      - On stop, close, manual seek, chapter jump, voice/source change, or pause `> 30 s`, reset **both** `continuousListeningElapsed = 0` and target back to **`35 s`**.
      - Clamp effective reserve target to `min(policyTarget, remainingSleepTimer, estimatedAffordableSeconds)`. When a prefetch request hits `402 insufficient_credits`, `SynthesisQueue` stops new requests immediately while letting already-ready continuous segments play out until reaching the unready boundary before entering `stopped` (`ARCHITECTURE.md §6.3`).

- **FR-7 (Zero-Cost Bundled Voice Previews & Local Replay Cache).**
  - In `FLAVOR=play`, bundle 30 short (~3–4 s) pre-recorded preview clips (one per Gemini voice, Standard tier) in `assets/voice_samples/<voice>.m4a` (`VoiceSampleAssetPort`). Playing a voice sample in `VoiceScreen` plays from APK assets at **`$0` server cost** and works offline.
  - In `FLAVOR=foss` (BYOK), keep `FileVoiceSampler` calling the user's personal Gemini key as before.
  - Re-listening to previously narrated segments and changing playback speed (`0.75×–2×`) always resolve via local `AudioStore` cache at **`$0` server cost** and **0 credit deductions**.

- **FR-8 (Client Integration, Error Taxonomy & 5-Language Localization).**
  - Implement `CloudProxyTtsEngine implements TtsEngine` and `CloudProxyTranslationEngine implements TranslationEngine`:
    - Sends Firebase ID Token + fresh App Check token per HTTP attempt + unique `Idempotency-Key` (`^[A-Za-z0-9_-]{16,64}$`) for `POST /v1/tts`.
    - Updates `WalletStore` from `X-Balance-*` response headers and `GET /v1/wallet` **only when `response.walletRevision >= local.walletRevision`** (monotonic guard prevents concurrent older responses from moving displayed balance backward).
    - **Post-purchase sync:** After `Purchases.purchasePackage()` completes, client enters an *"Activating purchase…"* state and polls `GET /v1/wallet` with short backoff (up to `10 s`) until the webhook update appears before resuming `SynthesisQueue`.
  - **Translation & Recap Accounting:** `POST /v1/translate` and `POST /v1/recap` run a pre-call Firestore transaction checking lazy window reset + `subscriptionStatus in {"active", "grace", "cancelled"}` + `now < effectiveDeadlineMs` + `translationCharsUsed + inputChars <= planLimit` (`5,000,000` or `10,000,000` per 30-day window) and atomically incrementing `translationCharsUsed` (refunding on proven `0`-usage provider errors).
  - **Complete HTTP Error Mapping:**
    - `400` / `413` / `422` → permanent `TtsError` / `TranslationError` (invalid payload; never retry).
    - `401 unauthorized` → refresh Firebase ID token once and retry with a fresh App Check token; if still `401`, surface permanent sign-in prompt.
    - `402 insufficient_credits` → permanent `TtsError(reason: TtsErrorReason.paymentRequired)` → opens in-app RevenueCat Paywall on *"Top up"*.
    - `402 subscription_required` / `402 trial_chapter_used` (from `/v1/translate` or `/v1/recap`) → opens Paywall highlighting `Read & Translate`+ (never prompts buying a raw TTS Pack for translation).
    - `403 app_check_failed` → permanent error asking user to install/update from Google Play.
    - `403 trial_device_used` → localized message that trial was already claimed on this device, offering paid plans or free BYOK.
    - `409 trial_already_claimed` → refresh `GET /v1/wallet` to sync UI.
    - `409 idempotency_in_flight` → `TemporaryTtsError` (backoff with same key).
    - `409 idempotency_already_settled` → if `outcome == "refunded"|"server_loss_refunded"|"stale_refunded"`, regenerate key and retry once; if `outcome == "charged"|"billable_failure"`, treat as permanent error without duplicate synthesis.
    - `429 too_many_in_flight` or `429 upstream_rate_limit` or `408`/`5xx`/timeout/network drop → `TemporaryTtsError` handled by `SynthesisQueue` exponential backoff.
    - `429 first_purchase_rate_limit` or `429 fair_use_exceeded` → **permanent** error with localized explanation (no retry storm).
    - `503 trial_budget_exhausted` → localized friendly notice offering paid plans or free BYOK/offline reading.
  - **Settings Screen Integration (`SettingsScreen` 4-Group Layout):** Embed cloud/BYOK controls directly into the existing 4 rounded `_Group` cards (`lib/screens/settings_screen.dart`): Group 1 hosts `ServiceMode` (`Cloud` / `Personal key`), account/balance/trial/key status, and any active Play subscription warning when switched to BYOK; Group 2 keeps `Voice` / `Model` / `Language` (with `Model` opening the existing `_ModelSheet` radio sheet updated in Cloud mode to show `Standard` `1×` vs `Studio HD` `1.5×` with live remaining-hours preview); Group 3 shows `Spent` by month in BYOK mode (hidden in pure Cloud mode); Group 4 keeps `Storage` + `Clear`.
  - All new UI strings live in `lib/screens/l10n/app_{ru,en,pl,de,uk}.arb` with identical keys and ICU plurals for hours/minutes.

- **FR-9 (Account Deletion, Sign-Out & Offline Behavior).**
  - Settings provides *"Delete cloud account"* (visible when signed in). If the user has an active subscription, the confirmation dialog warns them to also cancel renewal in Google Play Store (as account deletion does not cancel Play billing). Calling `DELETE /v1/account`:
    - Server revokes refresh tokens (`revokeRefreshTokens(uid)`), deletes `users/{uid}` and `activeReservationIds` (max 3; settled reservations expire automatically via 24h TTL), creates `deleted_accounts/{uid}`, and calls `firebaseAuth.deleteUser(uid)`.
    - Server retains only anonymized `demo_devices/{deviceHash}` tombstone (no linkable PII), `store_transactions`, and statutory tax/refund webhook logs (`webhook_events`) as disclosed in the Google Play Data Safety & Privacy Policy.
  - *"Sign out"* switches `ServiceMode` back to `byok` (if key present) or `unconfigured`, clears in-memory/cached `WalletStore`, and leaves all local books, reading positions, translations, and cached `.m4a` audio untouched.
  - Offline mode: if user already has cached `.m4a` audio or translated chapters on disk, offline reading and cached playback work with zero network calls even in `cloud` mode.

- **FR-10 (Deployment, Cost Caps & Launch Readiness).**
  - Provision Firebase **Blaze** plan, GCP Billing daily/monthly budget alerts (`$15`, `$50`, `$150`, `$500`), and `DAILY_TRIAL_BUDGET_USD` enforced inside Cloud Run.
  - Deploy Firestore TTL policies for `reservations.expiresAt` (set only when settled) and `webhook_events.expiresAt` (90d).
  - Configure Play Integrity SHA-256 release signing certificate fingerprint in Firebase App Check (`PlayIntegrityProvider`) and disable cross-user `TRANSFER` in RevenueCat project settings.
  - Document deployment recipe (zero secrets in git; secrets via GCP Secret Manager: `GEMINI_API_KEY`, `REVENUECAT_WEBHOOK_SECRET`, `DEVICE_PEPPER`).

## 3. Acceptance Criteria

- **SC-1 (Open-Core Isolation):** `FLAVOR=foss` builds and passes full `scripts/test.sh` (including `test/architecture_test.dart`) with zero Firebase, RevenueCat, or Play Billing packages linked or imported; offline reading and BYOK narration/translation work identically to Spec 001/004 without sign-in.
- **SC-2 (Atomic Wallet, Deadlines & Concurrency):** Backend integration tests (Firestore emulator + mocked Gemini) prove: (a) 3+ concurrent `POST /v1/tts` calls cannot drive `trialCredits + subscriptionCredits + packCredits < 0`; (b) reserve-then-reconcile refunds exact change in reverse order (`pack → sub → trial`), rejects refunds when `grantId` or `subscriptionStatus` changed, and makes `"settled"` transition exactly-once even when stale-sweep (`> 120 s`) races with normal completion; (c) tail-drain spends remaining credits down to `0` when `activeReservationIds` is empty; (d) annual rollover grants at most 12 monthly allotments (`0..11`) across 365/366 days and never triggers on monthly or expired/refunded plans; (e) expired subscriptions/grace periods revoke `subscriptionCredits` lazily without waiting for webhooks; (f) `walletRevision` increases monotonically; (g) server `ffmpeg` transcode errors refund user `0` charge cleanly.
- **SC-3 (Webhook Idempotency & Lifecycle):** Backend tests verify duplicate `event.id` returns `200` with zero double-crediting; `SANDBOX` events are ignored in production; out-of-order `CANCELLATION` before `RENEWAL` does not block renewal credits; refund-before-purchase on `store_transactions` blocks subsequent grant; `PRODUCT_CHANGE` upgrades add deterministic delta while downgrades defer until `RENEWAL`; `CANCELLATION` (`CUSTOMER_SUPPORT`) revokes subs and packs floored at `0`; `EXPIRATION` zeros `subscriptionCredits` while preserving `packCredits`.
- **SC-4 (Trial Anti-Abuse, Translation Cap & Budget):** Backend tests verify duplicate `deviceHash` receives `403 trial_device_used`; daily trial liability cap (`$0.27`/claim) stops new claims at `503 trial_budget_exhausted` without blocking TTS writes; Chapter 1 trial translation enforces atomic `60,000` char / single-book/chapter limits; concurrent `/v1/translate` calls cannot exceed `5M`/`10M` 30-day limits and return `402 subscription_required` for pack-only users.
- **SC-5 (Adaptive Buffer & 48h Guard):** Client tests (fake clock + `SynthesisQueue`) prove cloud mode starts prefetch at `35 s`, expands to `105 s` after `150 s` continuous playback, resets both `continuousListeningElapsed` and target to `35 s` on seek/pause `> 30 s`, and finishes ready segments before stopping on prefetch `402`. During the first 48h after `firstPaidPurchaseAtMs`, *"Download chapter"* is gated in UI (including offline from cached `WalletStore`) and server `> 4,000 cr/60 min` (reconciled on settle) returns permanent `429 first_purchase_rate_limit` without retry storms; post-purchase polling waits for webhook sync before resuming.
- **SC-6 (Compression, Zero-Cost Previews & Privacy):** Cloud Run transcode test verifies 24 kHz PCM input produces valid playable `aac_m4a` (~10× smaller than raw PCM) and `opus_ogg` inside `1 GiB` RAM limits, accepted by `AudioStore.putEncoded`; voice previews in `play` flavor make 0 HTTP calls; server log assertions confirm zero book text/title/translation substrings appear in logs even on validation/error paths.
- **SC-7 (UI, Settings Integration & Localization):** `scripts/test.sh` passes all 5 ARB parity checks (`ru`, `en`, `pl`, `de`, `uk`), bidirectional `Cloud ↔ BYOK` state tests (preserving the BYOK key across cloud purchases and showing the active-subscription Play Manage warning when switched to `byok`), and narrow-screen (`320 × 640`, font scale `1.3×`) widget/golden tests for `SettingsScreen`, `_ModelSheet`, and Paywall triggers without overflow or contrast violations.

## 4. Out of Scope

- `$4.99` Pack S on the primary paywall (may be evaluated later only as an in-app subscriber top-up).
- Offline/device robotic Android TTS and Fish Audio.
- Lemon Squeezy or external web checkout inside the Google Play APK.
- Referral bonus mechanics, community marketing guides, paid Google App Campaigns, and the standalone web/Telegram 1-paragraph interactive demo.
- Self-hosted open TTS model deployment (deferred to a future server-side tier behind the same Cloud Run proxy).

## 5. Changelog

- **2026-12-08:** Drafted Spec 005 from owner-approved `docs/MONETIZATION_CONCEPT.md` (2026-12-08) and existing codebase seams (`TtsEngine`, `AudioStore`, `SynthesisQueue`, `FileChapterDownloads`, `AppSettings`, Spec 004 `TranslationEngine`).
- **2026-12-08:** Passed Gate 1 blind dual review (Codex Astra + Antigravity Gemini Pro). Incorporated all confirmed `[P0]`/`[P1]`/`[P2]` fixes: bounded annual rollover (`0..11` via `intervalMs`, `grantId` refund isolation, clearing dates on expiration/refund, lazy deadline enforcement); `activeReservationIds` array on `users/{uid}` eliminating composite-index queries, conditional once-only settlement + `expiresAt` TTL only after settlement + `40 s` upstream timeout; `store_transactions` ledger & `new_product_id` + `CUSTOMER_SUPPORT` + `SANDBOX` guards in RevenueCat webhooks; `consume: true` App Check scoped strictly to `/v1/trial/claim` and `/v1/account`; full liability accounting (`$0.27`/claim) on `POST /v1/trial/claim` eliminating TTS write hot-spots; `4,000 cr/60m` reconciled 48h velocity cap supporting `2×` HD playback; `1 GiB` RAM / `concurrency=6` + `/tmp` seekable `faststart`; atomic `/v1/translate` & `/v1/recap` accounting + complete HTTP error taxonomy + post-purchase wallet polling + monotonic `walletRevision`.
- **2026-12-08 (Owner review follow-up):** Clarified bidirectional `Subscription ↔ BYOK` transitions in `D2` (preserving personal key on purchase, `Cloud | Personal key` switch in Group 1 of `SettingsScreen`, non-blocking active Play renewal warning with `play.google.com/store/account/subscriptions` link when using BYOK), and aligned `FR-8`/`SC-7` with the existing 4-group `SettingsScreen` and `_ModelSheet` layout.
