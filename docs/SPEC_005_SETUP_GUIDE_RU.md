# Пошаговая инструкция по регистрации и настройке сервисов для Spec 005

> **Русская практическая инструкция** к каноническому документу [`SPEC_005_SETUP_GUIDE.md`](SPEC_005_SETUP_GUIDE.md).
> **Уже готово:** эстонская OÜ с полным номером плательщика НДС (`KMKR`, 24%) и постоянный релизный ключ подписи Android-приложения (хранится вне Git в `.env` и GitHub Secrets).

Ниже приведён точный порядок действий, чтобы ничего не переделывать дважды. В самом конце документа собрана **сводная шпаргалка со всеми точными значениями** (ID товаров, цены, регионы, лимиты, секреты), которые нужно копировать в формы при регистрации.

---

## Этап А. Google Play Console (аккаунт организации OÜ)

1. **Создать и верифицировать аккаунт разработчика (Organization):**
   - Зарегистрироваться в Google Play Console (`$25` единоразово) как **Организация** на вашу эстонскую OÜ (потребуются регистрационные данные OÜ, **D-U-N-S номер**, документы директора и IBAN расчётного счёта компании).
   - Пройти верификацию организации.
2. **Привязать полный `KMKR` в платёжном профиле:**
   - В **Google Payments Center** (связанном с Play Console) указать действующий полный **KMKR** номер OÜ (`EE...`). Google выступает Merchant of Record, сам собирает НДС покупателей по миру и присылает 1 ежемесячную выписку по выплате.
3. **Вручную подать заявку на льготную комиссию `15%` (Small Business Program):**
   - В Play Console → **Настройки → Аккаунт разработчика → Программа 15% сервисного сбора** оформить участие **до старта продаж**. Это снижает общую комиссию Google Play с 30% до **15%** (`10%` сервисный сбор + `5%` биллинг).
4. **Создать приложение и загрузить первую сборку во внутреннее тестирование (Internal testing):**
   - Название приложения: **Book AudioReader** (языки витрины для ASO: `ru`, `en`, `pl`, `de`, `uk`).
   - Идентификатор пакета (`applicationId`): **`io.github.slawa19.audiobook_reader`**.
   - Загрузить первый подписанный APK/AAB в **Internal testing**, чтобы в Google Play открылись настройки биллинга и Play Integrity.
   - *Важно:* если включите Google Play App Signing, запишите **оба** отпечатка SHA-256 — и вашего upload-ключа, и ключа Play App Signing.
5. **Завести подписки и разовые пакеты (Монетизация → Товары):**
   - Рекомендуется отключить *Subscription Pause* (паузу подписки) в настройках подписок Play Console (хотя сервер Spec 005 безопасно обработает её, даже если останется включённой).
   - Создать **3 подписки** (у каждой два автопродлеваемых базовых плана — `monthly` и `annual`, названия/описания на 5 языках):
     1. `read_translate` — «Чтение и перевод» (`$6.99/мес`, `$49.99/год`)
     2. `listener` — «Слушатель» (`$14.99/мес`, `$119.99/год`)
     3. `avid_reader` — «Книгоман» (`$29.99/мес`, `$239.99/год`)
   - Создать **2 разовых товара (In-app products / Managed)**:
     1. `pack_3h` — «Пакет 3 часа» (`$9.99`)
     2. `pack_8h` — «Пакет 8 часов» (`$24.99`)
     - *Пакет за `$4.99` создавать НЕ нужно.*
6. **Подключить Play Integrity API:**
   - В Play Console → **Выпуск → Настройка → Целостность приложений (App integrity) → Integrity API** привязать проект Google Cloud из Этапа Б.
7. **Создать сервисный аккаунт Google Play для RevenueCat:**
   - В Google Cloud Console (**IAM & Admin → Service Accounts**) создать сервисный аккаунт (например, `revenuecat-play-sync`) и скачать **JSON-ключ** (хранить приватно, вне Git).
   - В Play Console → **Пользователи и права → Пригласить** добавить email этого сервисного аккаунта и выдать права на приложение:
     - просмотр информации о приложении и отчётов;
     - просмотр финансовых данных и заказов;
     - управление заказами и подписками.

---

## Этап Б. Google Cloud и Firebase (один общий проект на тарифе Blaze)

1. **Создать 1 проект и привязать биллинг OÜ с `KMKR`:**
   - В Firebase Console / Google Cloud Console создать единый проект, например `book-audioreader-prod`.
   - Привязать платёжный аккаунт эстонской OÜ с полным **`KMKR`** (`EE...`). Тогда и Cloud Run, и Gemini API будут приходить **одним общим счётом в месяц от Google Ireland Limited** с нулевым обратным начислением НДС.
   - Переключить Firebase на тариф **Blaze** (бесплатная квота Firestore 50 тыс. чтений / 20 тыс. записей в день сохраняется полностью, но при всплеске выше 20 тыс. база не упадёт с отказом).
2. **Поставить бюджетные оповещения (Billing Alerts):**
   - В Google Cloud Billing → **Budgets & alerts** настроить уведомления на почту при расходе **`$15`**, **`$50`**, **`$150`** и **`$500`**.
3. **Включить нужные API и создать Firestore:**
   - Включить API: **Cloud Run**, **Cloud Firestore**, **Secret Manager**, **Generative Language API (Gemini)**, **Play Integrity API**, **Firebase App Check API**.
   - Создать базу **Cloud Firestore** в режиме **Native mode**, регион **`europe-west1`** (Бельгия, ЕС — тот же регион, что и Cloud Run).
   - Позже при деплое сервера включить политику TTL для полей `reservations.expiresAt` и `webhook_events.expiresAt`.
4. **Настроить Firebase Authentication (Вход через Google):**
   - Firebase Console → **Authentication → Sign-in method** → включить **Google**.
   - Firebase Console → **Project settings → Add Android app**:
     - Package name: **`io.github.slawa19.audiobook_reader`**.
     - Добавить **SHA-1** и **SHA-256** отпечатки вашего постоянного релизного ключа подписи (а также debug-ключа для локальной отладки и Play App Signing SHA-256, если используется).
   - Скачать файл **`google-services.json`** (хранить только приватно / в секретах сборки `FLAVOR=play`, в открытый репозиторий не класть!).
5. **Настроить Firebase App Check (Play Integrity):**
   - Firebase Console → **App Check → Apps** → выбрать Android-приложение → привязать провайдер **Play Integrity** с SHA-256 релизного ключа (TTL по умолчанию `1 hour`).
6. **Создать серверный ключ Gemini и положить секреты в Secret Manager:**
   - В Google Cloud Console (**APIs & Services → Credentials**) создать отдельный API-ключ именно для сервера, ограничив его только **Generative Language API** (`GEMINI_API_KEY`).
   - Сгенерировать две случайные 32-байтовые строки (например, через `openssl rand -hex 32`):
     - `REVENUECAT_WEBHOOK_SECRET`
     - `DEVICE_PEPPER`
   - Сохранить все три значения в **GCP Secret Manager** (`GEMINI_API_KEY`, `REVENUECAT_WEBHOOK_SECRET`, `DEVICE_PEPPER`).

---

## Этап В. Настройка RevenueCat

1. **Создать проект и подключить Android-приложение:**
   - В панели RevenueCat создать проект `Book AudioReader` и добавить Android-приложение с пакетом **`io.github.slawa19.audiobook_reader`**.
   - Загрузить **Service Account JSON** из Этапа А.7 и убедиться, что проверка доступа в Google Play зелёная.
2. **Импортировать товары и собрать витрину (Offerings):**
   - Импортировать 3 подписки (6 базовых планов) и 2 разовых пакета (`pack_3h`, `pack_8h`).
   - Создать Entitlement и дефолтный **Offering / Paywall** (выделить **Слушатель / Listener** как рекомендуемый; без пакета `$4.99`).
3. **КРИТИЧЕСКАЯ настройка анти-абуза (отключить перенос покупок):**
   - В Project Settings → **Restore behavior** выбрать **`Keep with original App User ID`** (запрещает переносить уже купленные подписки/кредиты с одного аккаунта Google на другой).
4. **Настроить Webhook (после деплоя Cloud Run):**
   - Project Settings → **Integrations → Webhooks** → добавить вебхук:
     - URL: `https://<адрес-cloud-run>/v1/webhooks/revenuecat`
     - Заголовок Authorization: `Bearer <REVENUECAT_WEBHOOK_SECRET>`
5. **Скопировать публичный ключ SDK:**
   - Скопировать **RevenueCat Google Play Public API Key** (`goog_...`) для передачи в клиентскую сборку `FLAVOR=play`.

---

## Этап Г. Все исходные данные для ввода на этапах регистрации (Шпаргалка)

| Что спрашивают при регистрации / настройке | Точное значение | Где используется |
|---|---|---|
| **Название приложения** | `Book AudioReader` | Play Console, Firebase, RevenueCat |
| **Package name / `applicationId`** | `io.github.slawa19.audiobook_reader` | Play Console, Firebase, RevenueCat, App Check |
| **Юрлицо и НДС** | Эстонская OÜ + действующий полный **`KMKR` (`EE...`)** | Play Payments Profile, Google Cloud Billing |
| **Льготная комиссия Google Play** | **Small Business Program (`15%`)** | Play Console (включить вручную до релиза) |
| **Регион сервера и базы** | **`europe-west1`** (Бельгия, ЕС) | Google Cloud Run + Cloud Firestore (Native) |
| **Языки витрины (ASO)** | `ru`, `en`, `pl`, `de`, `uk` | Play Console (описание и названия товаров) |
| **Подписка 1 (SKU / планы / лимит)** | `read_translate` · `monthly` (`$6.99`), `annual` (`$49.99`) · `1 500 кр/мес` + `5M зн./30д` | Play Console, RevenueCat, Cloud Run |
| **Подписка 2 — Hero** | `listener` · `monthly` (`$14.99`), `annual` (`$119.99`) · `4 500 кр/мес` + `5M зн./30д` | Play Console, RevenueCat, Cloud Run |
| **Подписка 3** | `avid_reader` · `monthly` (`$29.99`), `annual` (`$239.99`) · `10 500 кр/мес` + `10M зн./30д` | Play Console, RevenueCat, Cloud Run |
| **Разовый пакет 1** | `pack_3h` · `$9.99` · `3 000 кр` (бессрочный) | Play Console, RevenueCat, Cloud Run |
| **Разовый пакет 2** | `pack_8h` · `$24.99` · `8 500 кр` (бессрочный) | Play Console, RevenueCat, Cloud Run |
| **Параметры Cloud Run** | `--memory=1Gi --cpu=1 --concurrency=6 --min-instances=0 --max-instances=10 --timeout=60s` | Деплой Cloud Run в `europe-west1` |
| **Переменные среды Cloud Run** | `EXPECTED_RC_ENV=PRODUCTION`, `DAILY_TRIAL_BUDGET_USD=20.0` | Конфигурация Cloud Run |
| **Имена секретов в Secret Manager** | `GEMINI_API_KEY`, `REVENUECAT_WEBHOOK_SECRET`, `DEVICE_PEPPER` | GCP Secret Manager (не в Git!) |
| **Поля TTL в Firestore** | `reservations.expiresAt`, `webhook_events.expiresAt` | Политики TTL в Firestore |
| **Пороги оповещений бюджета** | `$15`, `$50`, `$150`, `$500` | GCP Billing → Budgets & alerts |
| **Как достать SHA-1 / SHA-256 ключа** | `keytool -list -v -keystore <путь_из_.env> -alias <алиас>` или `apksigner verify --print-certs <signed.apk>` | Firebase Auth + App Check Play Integrity |
| **Поведение восстановления RevenueCat** | **`Keep with original App User ID`** (трансфер отключён) | RevenueCat Project Settings |
| **URL и авторизация вебхука** | `https://<cloud-run-url>/v1/webhooks/revenuecat` · заголовок `Authorization: Bearer <REVENUECAT_WEBHOOK_SECRET>` | RevenueCat Webhooks |
| **Что передать к старту Spec 005 (приватно, вне Git)** | 1) `google-services.json`, 2) публичный ключ RevenueCat `goog_...`, 3) подтверждение названий/доступа к проекту GCP и 3 секретам в Secret Manager | Локальная сборка `FLAVOR=play` и деплой прокси |
