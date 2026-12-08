# Spec 005 External Setup & Registration Guide (Google Play, GCP/Firebase, RevenueCat)

> **Canonical English guide.** Plain-language Russian step-by-step instructions: [`SPEC_005_SETUP_GUIDE_RU.md`](SPEC_005_SETUP_GUIDE_RU.md).

- **Date:** 2026-12-08
- **Prerequisites already completed:** Estonian OÜ with full `KMKR` (`24%` VAT ID) registration; permanent Android release signing key stored outside the repository (configured in `.env` and GitHub Secrets).
- **Target Specification:** [`docs/specs/005-monetization-and-billing.md`](specs/005-monetization-and-billing.md).

---

## Stage A — Google Play Console (Estonian OÜ Organization Account)

1. **Create & Verify Organization Developer Account:**
   - Register at Google Play Console (`$25` one-time fee) as an **Organization** using the Estonian OÜ legal name, registry code, **D-U-N-S number**, official address, and OÜ IBAN bank account.
   - Complete identity and organization verification.
2. **Payments Profile & Full `KMKR`:**
   - In **Google Payments Center** (linked to Play Console), enter the Estonian OÜ's **full `KMKR` VAT ID** (`EE...`). Google handles worldwide consumer VAT as Merchant of Record and issues monthly payout statements.
3. **Manual Enrollment in the 15% Small Business Program (CRITICAL before launch):**
   - Open Play Console → **Settings → Developer account → Associated developer accounts / 15% service fee tier** and submit enrollment in the **15% Google Play Small Business Program** (`10%` service + `5%` billing). Verify enrollment shows active before publishing paid products.
4. **Create App & Upload Initial Signed Build to Internal Testing:**
   - Create app **Book AudioReader** (default language per store listing; 5 ASO languages: `en`, `ru`, `pl`, `de`, `uk`).
   - Application ID must match [`pubspec.yaml`](../pubspec.yaml) / Android config: `io.github.slawa19.audiobook_reader`.
   - Upload an initial signed `.aab` / `.apk` to **Internal testing** so Google Play Billing APIs and Play Integrity recognize the package and signing certificate. *(Note: if using Play App Signing, record both the Play App Signing certificate SHA-256 and upload key SHA-256 for Firebase/App Check.)*
5. **Configure Subscriptions & In-App Products (Monetization → Products):**
   - Disable **Subscription Pause** in Play Console monetization settings (or note if enabled; Spec 005 handles `SUBSCRIPTION_PAUSED` cleanly if kept).
   - Create **3 Subscriptions** (each with **Monthly** and **Annual** auto-renewing base plans; configure 5 localized titles/descriptions in `en`, `ru`, `pl`, `de`, `uk`):
     - `read_translate` (`monthly` `$6.99`, `annual` `$49.99`)
     - `listener` (`monthly` `$14.99`, `annual` `$119.99`)
     - `avid_reader` (`monthly` `$29.99`, `annual` `$239.99`)
   - Create **2 One-Time Products (Managed / Consumable)**:
     - `pack_3h` (`$9.99`)
     - `pack_8h` (`$24.99`)
     - *(Do **not** create `$4.99` Pack S on the primary paywall.)*
6. **Enable Play Integrity API & Link GCP Project:**
   - Play Console → **Release → Setup → App integrity → Integrity API** → link the Google Cloud project created in Stage B.
7. **Create Google Play Service Account JSON for RevenueCat:**
   - In Google Cloud Console (**IAM & Admin → Service Accounts**) create a service account (e.g. `revenuecat-play-sync`) and generate a JSON key (stored privately outside Git).
   - In Play Console → **Users and permissions → Invite new users**, add that service account email with **Account permissions**:
     - *View app information and download bulk reports (read-only)*
     - *View financial data, orders, and cancellation survey responses*
     - *Manage orders and subscriptions*

---

## Stage B — Google Cloud & Firebase (Single Project, Blaze Plan)

1. **Create One Shared Project & Link OÜ Billing (Blaze):**
   - Create a single project in Firebase Console / Google Cloud Console (e.g., `book-audioreader-prod`).
   - Attach the Estonian OÜ **Google Cloud Billing Account** with the **full `KMKR` VAT ID** (`EE...`) so both **Cloud Run** and **Gemini API** arrive on a single monthly **Google Ireland Limited** invoice with EU B2B reverse charge (`0%` net VAT).
   - Upgrade Firebase to the **Blaze** plan (retains the daily free quota of 50k reads / 20k writes / 20k deletes on Firestore without hard-failing above 20k writes).
2. **Set GCP Billing Budget Alerts:**
   - Cloud Billing → **Budgets & alerts** → create alerts at **`$15`**, **`$50`**, **`$150`**, and **`$500`** (50% / 90% / 100% email notifications to owner).
3. **Enable Required APIs & Provision Firestore:**
   - Enable: `run.googleapis.com` (Cloud Run), `firestore.googleapis.com` (Firestore), `secretmanager.googleapis.com`, `generativelanguage.googleapis.com` (Gemini API), `playintegrity.googleapis.com`, `firebaseappcheck.googleapis.com`.
   - Create **Cloud Firestore** database in **Native mode**, region **`europe-west1`** (same region as Cloud Run).
   - Later at backend deploy: configure Firestore **TTL policies** on `reservations.expiresAt` and `webhook_events.expiresAt`.
4. **Configure Firebase Authentication:**
   - Firebase Console → **Authentication → Sign-in method** → enable **Google**.
   - Firebase Console → **Project settings → Your apps → Add Android app**:
     - Package name: `io.github.slawa19.audiobook_reader`
     - Add **SHA-1** and **SHA-256** fingerprints of your permanent release keystore (and debug keystore for local dev testing; plus Play App Signing SHA-256 if Play App Signing is enabled).
   - Download `google-services.json` (store privately outside public Git; inject via local `.env`/secrets or CI secret for `FLAVOR=play`).
5. **Configure Firebase App Check (Play Integrity):**
   - Firebase Console → **App Check → Apps** → select Android app → register **Play Integrity** provider with the release SHA-256 fingerprint (and Play App Signing SHA-256 if applicable), TTL `1 hour`.
   - Note: Debug provider secret may be registered only for internal dev devices, never shipped in release builds.
6. **Create Server Key & Secret Manager Secrets:**
   - In Google Cloud Console (**APIs & Services → Credentials**) create a dedicated **server API key** for the `book-audioreader-prod` project, restricted solely to **Generative Language API** (`GEMINI_API_KEY`).
   - Generate two strong random secrets (`openssl rand -hex 32`): `DEVICE_PEPPER` and `REVENUECAT_WEBHOOK_SECRET`.
   - Store all three in **GCP Secret Manager** (`GEMINI_API_KEY`, `REVENUECAT_WEBHOOK_SECRET`, `DEVICE_PEPPER`); grant `Secret Manager Secret Accessor` to the Cloud Run runtime service account.

---

## Stage C — RevenueCat Setup

1. **Create Project & Android App:**
   - Create a RevenueCat project (`Book AudioReader`) and add an Android app (`io.github.slawa19.audiobook_reader`).
   - Upload the Google Play **Service Account JSON** from Stage A.7 and verify credentials check turns green.
2. **Import Products, Entitlements & Default Offering:**
   - Import the 6 subscription base plans (`read_translate`, `listener`, `avid_reader` × monthly/annual) and 2 one-time packs (`pack_3h`, `pack_8h`).
   - Configure Entitlements (e.g. `pro` / plan-specific lookup) and default **Offering** / Paywall matching Spec 005 (`Listener` highlighted as Hero; NO `$4.99` Pack S).
3. **CRITICAL Anti-Abuse Setting — Disable Cross-Account Transfers:**
   - Project Settings → **General / Restore behavior** → set to **Keep with original App User ID** (rejects transferring purchases/credits across different Google/Firebase UIDs).
4. **Configure Webhook (after Cloud Run deploy):**
   - Project Settings → **Integrations → Webhooks** → add webhook URL:
     - URL: `https://<cloud-run-service-url>/v1/webhooks/revenuecat`
     - Authorization header value: `Bearer <REVENUECAT_WEBHOOK_SECRET>`
     - Environment: Production (for live) / Sandbox (for testing in staging, ignored by prod via `EXPECTED_RC_ENV=PRODUCTION`).
5. **Copy Public Client SDK Key:**
   - Copy RevenueCat **Google Play Public API Key** (`goog_...`) for `FLAVOR=play` client configuration.

---

## Stage D — Master Reference Sheet (All Input Values)

| Parameter | Exact Value / Format | Where Used |
|---|---|---|
| **App Name** | `Book AudioReader` | Play Console, Firebase, RevenueCat |
| **Android Package (`applicationId`)** | `io.github.slawa19.audiobook_reader` | Play Console, Firebase, RevenueCat, App Check |
| **Legal Entity & VAT ID** | Estonian OÜ + existing full `KMKR` (`EE...`) | Play Payments Profile, GCP Billing |
| **Store Fee Tier** | Google Play Small Business Program (`15%`) | Play Console (manual enrollment before launch) |
| **Primary Region** | `europe-west1` (Belgium, EU) | Cloud Run + Cloud Firestore (Native mode) |
| **ASO / Store Languages** | `en`, `ru`, `pl`, `de`, `uk` | Play Console listing & product localizations |
| **Sub 1 (`Read & Translate`)** | ID `read_translate` · plans `monthly` (`$6.99`), `annual` (`$49.99`) · `1,500 cr/mo` + `5M chars/30d` | Play Console, RevenueCat, Cloud Run allowlist |
| **Sub 2 (`Listener` — Hero)** | ID `listener` · plans `monthly` (`$14.99`), `annual` (`$119.99`) · `4,500 cr/mo` + `5M chars/30d` | Play Console, RevenueCat, Cloud Run allowlist |
| **Sub 3 (`Avid Reader`)** | ID `avid_reader` · plans `monthly` (`$29.99`), `annual` (`$239.99`) · `10,500 cr/mo` + `10M chars/30d` | Play Console, RevenueCat, Cloud Run allowlist |
| **Pack 1 (`Pack 3h`)** | ID `pack_3h` · `$9.99` · `3,000 cr` (non-expiring) | Play Console, RevenueCat, Cloud Run allowlist |
| **Pack 2 (`Pack 8h`)** | ID `pack_8h` · `$24.99` · `8,500 cr` (non-expiring) | Play Console, RevenueCat, Cloud Run allowlist |
| **Cloud Run Sizing** | `--memory=1Gi --cpu=1 --concurrency=6 --min-instances=0 --max-instances=10 --timeout=60s` | Cloud Run deployment (`europe-west1`) |
| **Cloud Run Env Vars** | `EXPECTED_RC_ENV=PRODUCTION`, `DAILY_TRIAL_BUDGET_USD=20.0` | Cloud Run service config |
| **Secret Manager Secrets** | `GEMINI_API_KEY`, `REVENUECAT_WEBHOOK_SECRET`, `DEVICE_PEPPER` | GCP Secret Manager (never in Git) |
| **Firestore TTL Fields** | `reservations.expiresAt`, `webhook_events.expiresAt` | Firestore TTL policies |
| **GCP Billing Alerts** | `$15`, `$50`, `$150`, `$500` | GCP Billing → Budgets & alerts |
| **Keystore Fingerprints** | Inspect from existing `.env` keystore using `keytool -list -v -keystore <path> -alias <alias>` (or `apksigner verify --print-certs <signed.apk>`) | Firebase Auth + App Check Play Integrity |
| **RevenueCat Restore Mode** | `Keep with original App User ID` (transfers disabled) | RevenueCat Project Settings |
| **Webhook URL & Auth** | `https://<cloud-run-url>/v1/webhooks/revenuecat` · Header `Authorization: Bearer <REVENUECAT_WEBHOOK_SECRET>` | RevenueCat Webhooks |
| **Private Artifacts to Keep Outside Git** | `google-services.json`, RevenueCat `goog_...` key, Play Service Account JSON, 3 Secret Manager secrets | Local private secrets / GitHub Secrets for `FLAVOR=play` |
