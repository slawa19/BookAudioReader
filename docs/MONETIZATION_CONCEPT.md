# Monetization, Billing, and Growth Concept: Book AudioReader

> **Canonical English document.** Plain-language Russian duplicate: [`MONETIZATION_CONCEPT_RU.md`](MONETIZATION_CONCEPT_RU.md).

- **Date:** 2026-12-08 (revised from 2026-12-06/07 drafts; incorporates owner decisions of **2026-12-08**)
- **Status:** Owner-approved concept → ready for technical specification `docs/specs/005-monetization-and-billing.md` (alongside [`docs/specs/004-translation-recap-quotes.md`](specs/004-translation-recap-quotes.md))
- **Legal Entity:** **Estonian OÜ** (with full VAT registration / `KMKR` from day 1)
- **Target Stack:** `Flutter 3.50.0 (Android, minSdk 31)` + `Google Play Billing` + `RevenueCat (Subscriptions, Paywalls, Webhooks)` + `Firebase Auth & App Check` + `Cloud Firestore (Spark Free Tier)` + `Google Cloud Run (Stateless Proxy + Audio Compression)` + `Google Gemini API (TTS + Translation)`

---

## 1. Executive Summary and Optimal Stack (`$0/month` Fixed Infrastructure)

The goal is to commercialize **Book AudioReader** on **Google Play** with **minimal custom backend code**, **`$0/month` fixed infrastructure cost**, **two clear monthly accounting documents** for the **Estonian OÜ**, and **43–70% net margin on Google payouts** — while keeping the offline book reader and personal Gemini API key mode (**BYOK**) 100% free.

Instead of competing head-on with ElevenReader on raw voice hours alone, the paid plans bundle **AI book translation on the fly + bilingual reading + spoiler-free chapter recaps** (where text API cost is 50–100× cheaper than voice synthesis) together with **Gemini TTS narration**.

### Approved Stack (December 2026 — `$0/month` Fixed Base)

| Layer | Approved Choice | Monthly Fixed Cost | Why This Choice |
| :--- | :--- | :---: | :--- |
| **Payments & Global VAT** | **Google Play Billing** (`15%` total under Small Business Program: `10%` service + `5%` billing) | `$0` | Lowest total fee on Google Play (external gateways still pay Google's `10%` service fee + `~5% + $0.30–$0.50` processing). Google acts as Merchant of Record for worldwide VAT. *(Lemon Squeezy is excluded: shuts down March 31, 2027.)* |
| **Subscriptions, Paywall UI & Lifecycle Webhooks** | **RevenueCat** (`$0/month` up to `$2,500` monthly tracked revenue; `1%` above) | `$0` *(until >`$2.5k`/mo)* | Handles Play Billing receipt validation, renewals, cancellations, refunds, and remote paywall updates via webhooks. **Not** called per-paragraph for credit deductions (avoids RevenueCat's `480 req/min` project-wide API v2 ceiling and `HTTP 422` insufficient-balance bypass). |
| **Sign-In & Trial Anti-Abuse** | **Firebase Auth** (Google Sign-In, free up to 50k MAU) + **Firebase App Check** (Play Integrity) | `$0` | Free reader & free personal API key require **no sign-in**. Google Sign-In is requested only when claiming the free trial or before the first purchase, so balances survive phone changes. |
| **Wallet & Atomic Balance Ledger** | **Cloud Firestore** (Free Spark Tier: 50k reads / 20k writes per day) | `$0` *(pay-as-you-go pennies at scale)* | Stores `subscriptionCredits` (spent first, reset on renewal), `packCredits` (never expire), and trial anti-farm records (`demo_granted/{uid}`, `demo_devices/{hash}`). Enables millisecond **reserve-before-call → refund-change-after-response** transactions, closing concurrency races and negative-balance exploits. |
| **Stateless API Proxy** *(only custom backend, ~250 lines)* | **Google Cloud Run** (`europe-west1`, Always Free: 2M req, 180k vCPU-s, 360k GiB-s) | `$0` compute *(~$0.002/h compressed egress)* | Verifies Firebase ID token + App Check, reserves estimated cost in Firestore, calls Gemini TTS (`v1beta/interactions`) or Gemini text translation with the server secret key, reconciles exact token cost in Firestore, receives RevenueCat webhooks, and **compresses returned audio to Opus/AAC (`~20 MB/h` vs `~220 MB/h` base64 WAV/PCM — 10× lower egress)**. Appears on the **same Google Ireland invoice** as Gemini API. |
| **Voice & Translation Models** | **Gemini 3.8 Flash-Lite** (Standard default, `~1,093 cr/h`) & **Gemini 3.8 Flash** (Studio HD, `~1,633 cr/h`, `1.5×` credit rate); **Gemini Flash-Lite** for translation & recaps; **Free Personal Key (BYOK)** | `$0` for BYOK | Offline Android TTS is excluded (unacceptable listening quality). Fish Audio is excluded (no cheaper than Gemini). A future self-hosted open TTS model may be added later as a server fallback if quality meets expectations. |
| **Licensing Model** | **Open-Core Split** | `$0` | Keeps the open-source reader & free BYOK clean under open licensing, while commercial Play Billing / RevenueCat / Cloud Run proxy code lives in a separate commercial integration module behind `TtsEngine` and `TranslationEngine` (avoiding `GPL-3.0` linking conflicts). |

### Critical Technical & Anti-Abuse Guardrails

1. **Reserve → Reconcile Transaction (No Free-Generation Loop):** Before calling Gemini, the proxy atomically deducts a conservative upper-bound estimate in Firestore (`reserveCredits`). After Gemini returns actual `usage` tokens, the proxy credits back `(reserveCredits - actualCredits)`. Parallel requests from [`SynthesisQueue`](../lib/playback/synthesis_queue.dart#L12) (`synthesisConcurrency = 2`) cannot race past zero balance.
2. **Adaptive Playback Buffer in Paid/Trial Mode:** Local playback currently pre-buffers `reserveTarget = 120 s`. For cloud-billed accounts, start at **`30–45 s`** and expand to `90–120 s` only after 2–3 minutes of continuous listening, preventing stop-and-rewind sessions from wasting trial minutes.
3. **Zero-Cost Voice Previews & Replay:** All 30 voice samples are bundled as static assets in the APK (`$0` cost). Re-listening and speed changes (`0.75–2×`) hit the on-device [`AudioStore`](../lib/audio/audio_store.dart) cache (`$0`).
4. **48-Hour First-Purchase Bulk-Download Guard:** Throttle *"Download chapter"* bulk pre-generation during the first 48 hours after a user's first purchase and report consumed digital goods to Google Play to deter download-and-refund abuse.
5. **Global Daily Trial Budget Cap:** Hard daily spend ceiling on Cloud Run / Google Cloud for trial users (e.g., `$15–$25/day` at launch) plus zero logging/storage of user book text on the server.

---

## 2. Estonia OÜ: Taxes, Full VAT (`KMKR`), and 2-Document Bookkeeping

- **Corporate Income Tax (CIT):** `0%` on retained and reinvested profits inside the OÜ. `22%` (`22/78 ≈ 28.21%` of net dividend) applies **only** when distributing dividends.
- **Full `KMKR` (Estonian VAT ID, `24%` standard rate) from Day 1:** Both Google Play payouts and Google Cloud / Gemini invoices are cross-border B2B services with **Google Ireland Limited**, where the €40,000 domestic VAT threshold does not apply. Limited VAT registration (*piiratud maksukohustuslane*) would force paying **24% Estonian VAT on every Gemini/Cloud Run bill without input deduction** (+24% direct loss). With full `KMKR` entered in Google Play Merchant Profile and Google Cloud Billing:
  - **Monthly Google Cloud / Gemini Invoice:** EU B2B reverse charge (`+24%` output and `-24%` input VAT cancel to **0% net VAT cost**).
  - **Monthly Google Play Payout:** Google handles end-user VAT globally as MoR. Payouts from Google Ireland are reported in `KMD` (verify EU vs non-EU export line classification with the Estonian accountant for `VD`).
- **Two Monthly Accounting Documents:** (1) Google Play monthly payout statement; (2) single unified Google Ireland Limited invoice covering both Cloud Run and Gemini API.
- **OÜ Break-Even:** `$0/month` incremental overhead if using an existing OÜ; if maintaining a dedicated OÜ (`~€100/month ≈ $108/month`), covered by **~16–22 `Listener` subscribers** or **~31–38 `Read & Translate` subscribers**.

---

## 3. Pricing Plans and Unit Economics (2027 Gemini Rates)

### Baseline Cost & Revenue Assumptions
- **Gemini TTS rates (effective `2027-01-01`, [`docs/GEMINI_TTS.md`](GEMINI_TTS.md)):**
  - `1 Credit = $0.001` raw Gemini API cost (`ceil(cost_usd * 1000)`).
  - **Standard Voice (`gemini-3.8-flash-lite-tts`, default):** `$12.00/1M` audio + `$1.00/1M` input = **`$1.093 / billed hour`** (`~1,093 cr/h`; 500k-char book ≈ 9.6 h ≈ `$10.50`).
  - **Studio HD Voice (`gemini-3.8-flash-tts`, optional `1.5×` rate):** `$18.00/1M` audio + `$1.00/1M` input = **`$1.633 / billed hour`** (`~1,633 cr/h`).
- **Gemini Translation & Recap rates (`gemini-3.1/3.5-flash-lite` text):** `~$0.08–$0.20` per 500k-char book (~50–100× cheaper than TTS); Chapter 1 trial translation `~$0.02`.
- **Variable Overheads:** `1.04×` raw TTS cost (retries/aborted chunks + compressed Cloud Run egress `~$0.002/h`) + `3%` refund/grace-period reserve on Google Payout.
- **Store & VAT Base:** `15%` Google Play Small Business fee *(manual enrollment required before launch; one-time packs above `$1M/year` rise to `25%`)*. EU average `20%` storefront VAT gives **Google Payout = `70.83%` of retail price**.

### A. Free Tier & Trial (`$0`)

- **Free Forever:** Full offline reader (`FB2`, `FB2.ZIP`, `EPUB`, `TXT`) + **free personal Gemini API key (BYOK)** — no sign-in required, `$0` company cost.
- **One-Time Trial (Google Sign-In + App Check):** **`250` credits (`~14–15 min` Standard voice) + free translation of Chapter 1 (`~$0.02`)**.
  - Max cost per user: `$0.28`; realistic average (`70%` activate × `80%` finish): **`~$0.16` per install**.
  - Effective organic trial cost per paying user at `5%` conversion = **`$3.20`** (paid back in **< 1 month** on `Listener` or even a single `Pack 3h`).

### B. Monthly & Annual Subscriptions (EU 20% VAT Base)

Monthly subscription credits reset at billing cycle end (spent before permanent packs). Annual plans spread usage across 12 months (`50–55%` realistic annual utilization).

| Plan | Price | What Is Included | Google Payout *(20% VAT)* | Total COGS *(100% / 65% usage)* | Refund Reserve (3%) | **OÜ Profit @ 100% usage** *(% of Payout)* | **OÜ Profit @ 65% usage** *(% of Payout)* | **After 22% Dividend CIT (100%)** |
| :--- | :---: | :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Read & Translate** | **\$6.99 / mo** | Unlimited fair-use AI book translation (~10 books/mo), Bilingual Mode, AI Recaps + **1,500 cr** (`~1.4 h` Standard) | **\$4.95** | \$1.96 / \$1.31 | \$0.15 | **\$2.84** *(57.4%)* | **\$3.49** *(70.5%)* | **\$2.22** *(44.8%)* |
| **Read & Translate (Annual)** | **\$49.99 / yr** *(\$4.17/mo)* | Same benefits + **1,500 cr/month** (`18,000 cr/yr`) | **\$35.41** | \$23.52 / \$12.36 *(50%)* | \$1.06 | **\$10.83** *(30.6%)* | **\$21.99** *(62.1% @ 50%)* | **\$8.45** *(23.9%)* |
| **Listener** *(Hero)* | **\$14.99 / mo** | Everything above + **4,500 cr** (`~4.1 h` Standard / `~2.8 h` HD) | **\$10.62** | \$5.13 / \$3.39 | \$0.32 | **\$5.17** *(48.7%)* | **\$6.91** *(65.1%)* | **\$4.03** *(38.0%)* |
| **Listener (Annual)** | **\$119.99 / yr** *(\$10.00/mo)* | Everything above + **4,500 cr/month** (`54,000 cr/yr`) | **\$84.99** | \$61.56 / \$35.09 *(55%)* | \$2.55 | **\$20.88** *(24.6%)* | **\$47.35** *(55.7% @ 55%)* | **\$16.29** *(19.2%)* |
| **Avid Reader** | **\$29.99 / mo** | Everything above + **10,500 cr** (`~9.6 h` Standard — full book / `~6.4 h` HD) | **\$21.24** | \$11.42 / \$7.50 | \$0.64 | **\$9.19** *(43.2%)* | **\$13.11** *(61.7%)* | **\$7.16** *(33.7%)* |
| **Avid Reader (Annual)** | **\$239.99 / yr** *(\$20.00/mo)* | Everything above + **10,500 cr/month** (`126,000 cr/yr`) | **\$169.99** | \$137.04 / \$76.87 *(55%)* | \$5.10 | **\$27.85** *(16.4%)* | **\$88.02** *(51.8% @ 55%)* | **\$21.73** *(12.8%)* |

### C. Permanent Credit Packs (Non-Expiring, Spent After Subscription)

The `$4.99` Pack S is removed from the primary paywall because its `$1.56` profit cannot recover paid-acquisition or trial CAC cleanly; it may return later only as an in-app subscriber top-up.

| Pack | Price | Credits (`Standard` / `HD`) | Google Payout *(20% VAT)* | COGS + 4% | Reserve (3%) | **OÜ Profit** *(% of Payout)* | **After 22% CIT** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Pack 3h** | **\$9.99** | **3,000 cr** (`~2.7 h` / `~1.8 h`) | **\$7.08** | \$3.12 | \$0.21 | **\$3.74** *(52.9%)* | **\$2.92** |
| **Pack 8h** | **\$24.99** | **8,500 cr** (`~7.8 h` / `~5.2 h`) | **\$17.70** | \$8.84 | \$0.53 | **\$8.33** *(47.1%)* | **\$6.50** |

### D. Geographic & VAT Stress Test (Worst-Case 100% Quota Utilization)

| Plan | Price | **US (0% VAT)** *(% Payout)* | **EU Avg (20% VAT)** *(% Payout)* | **Estonia (24% VAT)** *(% Payout)* | **Worst EU: Hungary (27% VAT)** *(% Payout)* |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **Pack 3h** *(3,000 cr)* | \$9.99 | **\$5.12** *(60.3%)* | **\$3.74** *(52.9%)* | **\$3.52** *(51.4%)* | **\$3.37** *(50.3%)* |
| **Pack 8h** *(8,500 cr)* | \$24.99 | **\$11.76** *(55.4%)* | **\$8.33** *(47.1%)* | **\$7.78** *(45.4%)* | **\$7.38** *(44.1%)* |
| **Read & Translate** *(1,500 cr)* | \$6.99 | **\$3.80** *(64.0%)* | **\$2.84** *(57.4%)* | **\$2.69** *(56.1%)* | **\$2.58** *(55.1%)* |
| **Listener** *(4,500 cr)* | \$14.99 | **\$7.23** *(56.7%)* | **\$5.17** *(48.7%)* | **\$4.84** *(47.1%)* | **\$4.60** *(45.9%)* |
| **Avid Reader** *(10,500 cr)* | \$29.99 | **\$13.31** *(52.2%)* | **\$9.19** *(43.2%)* | **\$8.52** *(41.4%)* | **\$8.05** *(40.1%)* |

**Every plan yields `40.1%–64.0%` OÜ margin on Google Payout even at 100% consumption in the highest-VAT EU country.**

---

## 4. Competitive Positioning and Viral Growth (`$0` Ad Spend First)

### Why This Wins Against Competitors
- **vs ElevenReader (`$11/mo`, 10 free h/mo):** ElevenReader owns cheaper in-house voice models, so we do not fight a raw voice-hour price war. We win on **native `FB2`/`FB2.ZIP`/`EPUB` book reading + instant AI book translation + bilingual view + spoiler-free chapter recaps + free personal API key (BYOK)** — features ElevenReader does not offer.
- **vs Speechify (`$29/mo`, `$139/yr`) & NaturalReader (`$13.90–$25.90/mo`):** Our `$6.99/mo` (`$49.99/yr`) entry tier and `$14.99/mo` hero tier undercut Speechify with genuine literary reading ergonomics.
- **vs Speech Central (`$9.99` for BYOK) & ReadEra (`$14.99` robotic TTS):** Free BYOK + studio-grade Gemini voices and book translation.

### Approved Organic Viral Mechanics (Specified in [`specs/004-translation-recap-quotes.md`](specs/004-translation-recap-quotes.md))
1. **Local Audio Quote Cards (`$0` server cost):** Whole-block audio quote video/voice generator (`9:16` TikTok/Reels/Shorts, `4:5`/`1:1` Feeds, Telegram `.ogg` voice note / square video, Bilingual Quote preset) rendered on-device with a **mandatory localized attribution watermark (*"Created with Book AudioReader"*)**.
2. **Language Learning & Bilingual Mode:** Tap-to-peek / interleaved parallel text + `$0` cached re-listening.
3. **Markdown Quote Export:** One-tap export (quote, translation, book, author, chapter) for Obsidian, Notion, and Telegram Saved Messages.
4. **Standalone Web / Telegram 1-Paragraph Try-It Demo (outside APK):** Let visitors paste one foreign paragraph and hear instant translation + Gemini narration (`~$0.005`/demo) before downloading from Google Play.
5. **5-Language ASO (`en`, `ru`, `pl`, `de`, `uk`):** Target non-English book/TTS search queries underserved by US-centric apps.

*Deferred to a later separate marketing phase:* referral bonuses, community launch guides/articles (`r/ProgressionFantasy`, `r/litrpg`, `r/AO3`, `r/languagelearning`, etc.), and paid Google App Campaigns (to be tested in Poland/CEE only after organic `Install → Trial → Purchase` conversion confirms `≥ 5–8%`).

---

## 5. Decision Log (2026-12-08) and Next Specifications

| # | Decision (2026-12-08) | Outcome |
| :---: | :--- | :--- |
| 1 | **Product & pricing line** | Switch value anchor to **AI Book Translation + Bilingual Mode + AI Recap + Gemini TTS**: Free (`$0`, BYOK + `250 cr` trial + Ch. 1 translation), `Read & Translate` (`$6.99/mo`, `$49.99/yr`), `Listener` (`$14.99/mo`, `$119.99/yr`), `Avid Reader` (`$29.99/mo`, `$239.99/yr`), and permanent `Pack 3h` (`$9.99`) / `Pack 8h` (`$24.99`). Drop `$4.99` Pack S from primary paywall. |
| 2 | **Backend & wallet stack** | **RevenueCat** (subscriptions, paywalls, webhooks) + **Cloud Firestore** (atomic reserve-then-reconcile credit wallet + anti-farm flags) + **Google Cloud Run** (~250-line proxy with Opus/AAC compression + translation endpoint) on the same Google Ireland invoice. |
| 3 | **Voice tiers** | **Standard (`3.8 Flash-Lite`, default)** and **Studio HD (`3.8 Flash`, `1.5×`)**; offline Android TTS and Fish Audio excluded; self-hosted open TTS kept as deferred future fallback. |
| 4 | **Open-Core licensing** | Separate open-source core (reader + BYOK) from the commercial Play Billing / proxy wrapper behind `TtsEngine` and `TranslationEngine`. |
| 5 | **Virality & features spec** | Recorded in [`docs/specs/004-translation-recap-quotes.md`](specs/004-translation-recap-quotes.md) (Gate-1 reviewed by Codex Astra + Gemini Pro). |
| 6 | **Next step** | Draft and Gate-1 review **`docs/specs/005-monetization-and-billing.md`**, and design UI prototypes/mockups for Bilingual Mode, AI Recap, and Audio Quote Cards. |
