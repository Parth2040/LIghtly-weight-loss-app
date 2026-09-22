# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

**Light: Weight Loss Tracker** — a native iOS app (SwiftUI) for logging weight, tracking progress toward a goal, viewing charts/calendar history, and chatting with an AI coach. Subscription-gated via RevenueCat. Bundle id `com.meetpatel.light`.

It is now a **client + server** app:

- **`app/`** — the SwiftUI iOS app. It is **local-first**: all UI reads from an on-device UserDefaults cache, so it works offline. A networking layer syncs that cache with the backend.
- **`backend/`** — a real **Flask + MongoDB** API (`server.py`) that owns accounts, weigh-ins, progress photos, AI-coach chat, and feedback. It is deployed (the app talks to `https://weight-loss-app-backend.vercel.app`). Earlier revisions were fully client-side with an empty backend; that is no longer true.

## Build & run

The Xcode project lives under `app/`, not the repo root. All paths below are relative to the repo root.

```bash
# Build the iOS app for a simulator (pick any installed iOS 26.5 simulator)
xcodebuild -project "app/Light - Weight loss app.xcodeproj" \
  -scheme "Weight Loss app" \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Or open in Xcode and Cmd+R
open "app/Light - Weight loss app.xcodeproj"

# Run the backend locally (uses backend/.env)
cd backend && pip install -r requirements.txt && python server.py   # serves on $PORT (default 8000)
```

- **Deployment target: iOS 17.0** (the floor is Swift Charts, which needs iOS 16, plus `@Observable` which needs iOS 17). Swift 5.0.
- App dependencies are Swift Packages resolved automatically by Xcode: **PostHog** (analytics + session replay), **RevenueCat** / **RevenueCatUI** (subscriptions + paywall). Also uses system frameworks `StoreKit` (review prompt) and `Network` (reachability).
- The Xcode project uses **file-system-synchronized groups** — any `.swift` (or resource like `PrivacyInfo.xcprivacy`) dropped into `app/Weight Loss app/` is compiled automatically; you do **not** edit `project.pbxproj` to add files.
- There is **no test target, linter, or CI**. "Run tests" has nothing to run. Verification = `xcodebuild … build` for the app, and `python -m py_compile server.py` (plus running it against Mongo) for the backend.

## iOS source layout (`app/Weight Loss app/`)

- **`Weight_Loss_appApp.swift`** — entry point. `AppDelegate` (SDK config + starts `NetworkMonitor`), `SubscriptionManager` (RevenueCat state + the review-account override), and `RootGate` (subscription/offline wall).
- **`OnboardingView.swift`** — the 28-step onboarding flow and its step subviews (~2300 lines). On completion it seeds the local cache **and** calls the backend signup.
- **`SignInView.swift`** — signing in to an existing account. Two entry points: the "Sign in" link in the top bar on step 0, and step 27 when `check-email` says the address is taken.
- **`ContentView.swift`** — the 5-tab shell plus Home, Calendar, Coach, Settings, and their sheets (~2500 lines).
- **`AnalyticsView.swift`** — the Analytics tab: trend chart, headline insight, insight grid, plateau card, photo timeline, milestone log. Split out of `ContentView.swift` when it outgrew it.
- **`Insights.swift`** — the computation engine (trend, rate, projection, pace-vs-plan, consistency, streaks, plateau, BMI). Pure; every value is optional and states its minimum data.
- **`Transformation.swift`** — the before/after surface: `TransformationCard`, `BeforeAfterSlider`, `NumbersComparison`, and the `ImageRenderer` share card.
- **`WeightFormat.swift`** — the single kg→display converter (plus `HeightFormat`). **All display formatting goes through here.**
- **`WeightHistory.swift`** — the one `weightHistoryCSV` parser, plus streak maths.
- **`WeightLogger.swift`** — the one write path for a weigh-in.
- **`ProgressPhotos.swift`** — photo enumeration and *downsampled* loading.
- **`ProfileCache.swift`** — locally cached `/me` fields (height, birth date, goal date, created_at) plus `BMI`.
- **`APIClient.swift`** — the networking + sync layer: `LightAPI` (all endpoints), `AuthToken` (JWT store), and `SyncManager` (bridges server ⇄ local cache). **The backend base URL is defined once here** (`Backend.baseURL`).
- **`DemoData.swift`** — Debug-only sample data for Xcode runs (see "Debug builds skip the paywall" below).
- **`Referrals.swift`** — referral wire types plus `ReferralStore`, the queue for a code typed before the account exists.
- **`ReferralView.swift`** — the Invite Friends screen (Settings → Invite Friends).
- **`NetworkMonitor.swift`** — connectivity (`NWPathMonitor`) plus the offline UI (`NoInternetView`, `OfflineBanner`).
- **`WeightCelebration.swift`** — the milestone engine (`MilestoneKind`/`Milestones`), the celebration screen, tiered confetti, the inline toast, and the throttled StoreKit review request.
- **`Theme.swift`** — the four adaptive colour roles (`appInk`, `appOnInk`, `appSurface`, `appCard`) that make the app work in dark mode.
- **`DesignSystem.swift`** — the token layer: `Spacing`, `Radius`, `Motion`, `Color.appAccent`/`appPositive`/`appNeutral`, `.cardStyle()`, and `Haptics`.
- **`Localization.swift`** — the `L`/`LFormat` runtime lookup helpers plus the shared locale-aware `Greeting`, `LocalizedCalendar`, `LocalizedDuration`, and number/percent formatters.
- **`Localizable.xcstrings`** — the String Catalog: every user-visible string in **en, de, fr, ja, ko**.
- **`PrivacyInfo.xcprivacy`** — App Store privacy manifest (declares data types + the UserDefaults required-reason API).

## Architecture you can't see from one file

### The local cache is the source of truth for the UI; the server is synced to/from it
The app stays instant and offline-capable because every view reads `@AppStorage`, not the network. The important keys:

- `weightHistoryCSV` — `"yyyy-MM-dd:<kg>,..."`. Drives the chart, calendar, and per-day views. Append-only; **the same date can appear multiple times**, so readers de-dupe by keeping the *last* entry per date. **Use `WeightHistory.parse(_:)`** — do not write a fifth copy of that loop (there used to be five, agreeing only by luck).
- `weightLogDatesCSV` — comma-separated `yyyy-MM-dd` set of logged days (streaks, ✓/✗ markers).
- `currentWeightKg` / `startWeightKg` / `previousWeightKg` / `goalWeightKg` — scalar doubles (`@AppStorage` defaults are `0` so nothing fabricated is ever shown; onboarding seeds the real values).
- `userName`, `userEmail`, `authToken`, `hasCompletedOnboarding`, `hasSeenWelcome`.

`SyncManager` (in `APIClient.swift`) is the bridge:
- **Write path** — logging weight updates the cache immediately, then `pushWeight` enqueues it (`pendingWeightPushesCSV`) and uploads to `POST /weight`. Failed uploads stay queued and are retried on app foreground and when connectivity returns. `pushWeight` queues **regardless of whether the app is authenticated** — the account may not exist yet (see below); `flushPending` is the step that waits for a token.
- **Deferred signup** — onboarding can finish offline, in which case `POST /auth/signup` fails and there is no token. Since every sync path is gated on having one, this used to strand the account permanently. `completeOnboarding` now writes the credentials to the **Keychain** (`PendingSignup` — a password, so never UserDefaults) *before* attempting signup, and `syncPending` retries via `attemptPendingSignup()` before anything else. Credentials are cleared only on a terminal outcome: success, a 409 resolved by logging in, a 409 whose login returns 401 (the email belongs to someone else — retrying can't help), or a 400/422 (the body itself was rejected). **Everything else keeps them queued**, including 404 and 429 — a 404 here usually means a stale deploy rather than a bad request, so treating it as permanent would strand the account. Note the trigger is not only being offline: a 500, or a cold start that outlasts `send()`'s two 502/503/504 retries, strands signup just as effectively while the user is online and sees no error. `resetApp()` and `deleteAccount()` clear them explicitly, because the Keychain is outside the UserDefaults domain and survives app deletion.
- **Read path** — `refresh()` calls `refreshProfile()` (caching `/me`'s height, birth date, goal date and created_at into `ProfileCache`), then pulls `GET /weight` and *rebuilds* the cache from the server (converting each server UTC timestamp to a local `yyyy-MM-dd` key via `parseServerDate`/`localDateKey`), and downloads any missing progress photos. Note `identifyIfNeeded()` is **not** the place to add profile reads — it's gated on `AuthUserID.value == nil` and so fires at most once ever.

### Insights: smooth before you judge, and never fabricate
`Insights.swift` computes everything the app claims about progress. Two rules run through it:

- **The trend line is the primary series.** Daily weight swings 2–4 lb on water and food; plotting raw readings on a padded axis turns ordinary noise into what looks like failure, which is the most common reason people abandon a weight app. Rate, projection, plateau, and best-week are all derived from the **EWMA trend** (α ≈ 0.25), never from raw readings. The chart draws raw weigh-ins as faint dots *next to* the trend so the user can see the scatter is noise.
- **Every value is optional and declares its minimum data.** The chart used to invent two points from `startWeightKg` whenever it had fewer than two real ones. Locked tiles that say what would unlock them beat confident wrong numbers. Note `totalChangeKg` is signed and does not hide a gain, but the Analytics tile suppresses a flat `0.0` on day one.

`Insights.current()` builds from the live cache; construct an `InsightInput` directly for previews.

**Pace-vs-plan is the highest-value line in the app.** Onboarding collects a goal date at step 9 and shows a month-by-month plan at step 11, then never referenced it again. `daysAheadOfPlan` reconnects that commitment, and needs `ProfileCache.goalDate`.

### Weight is always stored in kilograms; `WeightFormat` owns every conversion
Every stored/bound weight value is **kg** (app cache *and* server). **Never inline `2.20462`** — call `WeightFormat.display/string/number/deltaString/rateString`, and `WeightFormat.toKg` on input. Height is stored in cm and goes through `HeightFormat`.

Display units are **imperial by default** (lb, ft + in). The preference lives in `weightUnit`/`heightUnit` and is **written at the end of onboarding** from the unit toggles on the height and weight steps — those toggles are bound to `OnboardingView`'s `weightUnitIndex`/`heightUnitIndex`, not local `@State`, so the two weight steps agree and the choice survives. Unset keys fall back to imperial.

(Both halves of this used to be broken: `2.20462` was inlined ~15 times, and `weightUnit` was read only inside `SettingsView`, so switching to kg changed exactly one row while every other screen kept saying "lbs". Onboarding asked for the unit and then discarded the answer.)

### Progress photos: local files + server GridFS
Saved to the app's Documents directory as `progress-<yyyy-MM-dd>.jpg` (fast local display) **and** uploaded to the backend (stored in MongoDB GridFS). `SyncManager` re-downloads any photo it doesn't have locally during `refresh()`.

### Networking, offline, and retry
`LightAPI.send()` retries transient failures (timeouts, dropped connections, HTTP 502/503/504) with backoff, and fails fast when genuinely offline. `NetworkMonitor.shared.isConnected` drives a global `OfflineBanner` in the tab shell and full `NoInternetView` screens for network-only surfaces (the Coach tab and the paywall gate). All auth is a JWT bearer token from signup/login, held in `AuthToken` (UserDefaults).

### Referrals: the reward is granted by RevenueCat, not by a counter in Mongo
`REFERRALS.md` at the repo root is the full reference (schema, endpoints, RevenueCat setup, env vars, deployment). The parts you can't infer from one file:

- **The RevenueCat customer used to be anonymous.** `Purchases.configure` was called with no app user id, so every customer was `$RCAnonymousID:…` and no server-side event could be traced to an account. `RevenueCatIdentity.identify(as:)` now calls `Purchases.logIn(<backend user id>)` and reports the resolved id to `POST /revenuecat/link`. **Check RevenueCat's Transfer Behavior setting before shipping** — `logIn` moves an anonymous customer's purchases onto the identified id.
- **`POST /webhooks/revenuecat` is the only thing that grants a reward.** Never the client: the app can be force-quit the instant a purchase completes. Qualifying events are `INITIAL_PURCHASE`/`NON_RENEWING_PURCHASE`, which is also what structurally prevents an existing subscriber paying out.
- **The benefits are asymmetric.** The *referred* user's benefit is being shown the `discounted` offering as their paywall — decided client-side from `ReferralStore.hasCodeApplied`, because the paywall is the very next screen after signup and `/referrals/apply` may still be in flight. The *referrer* gets the 7 days. `REFERRAL_REWARD_REFERRED_USER=true` restores two-sided days. A referred user gets no exit offer, since the discounted paywall is already what they're looking at.
- **Two reward mechanisms, chosen per user.** Preferred is a **subscription extension** (`POST /subscribers/{id}/subscriptions/{txn}/extend`), which moves Apple's real renewal date so the customer is billed later. Apple refuses it during a free trial, when expired, in billing retry, in a grace period, off the App Store, and past 2 per customer per year — every one of those falls back to a **promotional entitlement**, which grants access but never moves billing. `*_reward_mode` records which ran. Note trials are the *common* case for the referred user, since referrals qualify on trial by default.
- **The target expiry is computed once and persisted before any RevenueCat call**, as `(current entitlement expiry, or now if expired) + 7 days`. That absolute instant is the idempotency anchor. The promotional path re-sends it verbatim; the extension path is *relative* (`extend_by_days`), so `apply_reward` re-reads the live expiry, returns `already_applied` if it's already there, and otherwise extends by only the remaining gap — never a flat 7. Breaking either guard fails a test.
- **Each side is tracked independently** (`referrer_reward_granted_at` / `referred_reward_granted_at`) so a half-failed reward retries only the failed half. `QUALIFIED` is the retryable state; `REWARDED` means both extensions were verified by reading the entitlement back.
- **A code can also be entered after onboarding**, in the Friend code card on `ReferralView` (Settings → Invite Friends). Signed in, it calls `/referrals/apply` directly and maps each `ReferralApplyFailure` to its own message; signed out, it validates and queues into `ReferralStore.pendingCode` exactly like onboarding. The card hides once `/referrals/me` reports an `appliedCode`. In **Debug builds only** (`ReferralView.showsSampleCode`), a random sample code stands in for the user's own code when the real one can't load, so the screen can be demoed in the simulator; Release keeps the "couldn't load" card, because handing out a code that doesn't exist on the server would break real referrals.
- **The code is queued, not sent, during onboarding.** It's typed on the account-creation screen where there is no token yet — `ReferralStore` holds it and `SyncManager.postAuthSetup()` binds it after signup, identity first. Same terminal-vs-retryable split as `PendingSignup`.
- Run the backend tests with `pip install mongomock && python3 backend/test_referrals.py` (50 tests). They override every sensitive env var *before* importing `server`, so they can't touch the real Atlas cluster, Telegram or RevenueCat.

### Subscription gating happens in two places, with a review-account override
`RootGate` shows loading → `ContentView` if `isPro` → `NoInternetView` if offline → RevenueCat `PaywallView` otherwise. `HomeView` also re-checks on appear. The entitlement identifier is the hardcoded string `"Weight Loss App Pro"`. `SubscriptionManager.shared` is the single `@Observable` source of truth, and it force-sets `isPro = true` when the stored `userEmail` is the App Store **review account** (`review@example.com`) so reviewers get full access without a real purchase.

**Debug builds skip the paywall.** `isPro` is a computed property: `SubscriptionManager.skipsPaywall || entitled`, and `skipsPaywall` is `true` only under `#if DEBUG`. So anything run from Xcode or the simulator goes straight to `ContentView` and never shows the App Store purchase sheet (which asks for an Apple Account). Release builds — App Store and TestFlight — are unaffected. To test the paywall itself, run a Release build or temporarily set `skipsPaywall = false`.

**Xcode runs open on sample data.** The shared scheme passes `-DemoData YES`, and `DemoData.seedIfNeeded()` (called from the `App` init) writes ~70 sample weigh-ins (135 → 130 → 140 → 120 lb, dated back from today), a profile, and earned milestones — once per install, so weigh-ins added while demoing survive relaunches; delete the app to start over. While it's active, `SyncManager.syncPending`/`refresh`/`pushWeight` do nothing, so the server never replaces the sample history and sample weigh-ins never reach a real account. `isActive` is compiled to `false` outside `#if DEBUG`. To test onboarding or real sync from Xcode, untick the argument in Edit Scheme → Run → Arguments.

### The AI Coach is server-side (not on-device)
`CoachView` calls `POST /chat` and loads `GET /chat/history`; the **server** builds the personalized system prompt from the user's saved onboarding profile + recent weigh-ins and calls **Gemini (primary) → GPT (fallback)**. (An earlier version used Apple's on-device `FoundationModels`; that is gone — no `import FoundationModels` remains.) Replies render through the hand-rolled `MarkdownText` view. Offline, the Coach shows `NoInternetView`.

### Milestones, tiered celebrations, and the throttled review prompt
`Milestones.evaluate(newKg:)` runs **before the cache is mutated** (that ordering is what makes "new low" and "crossed 10 lb" detectable) and returns every milestone earned, ranked by `MilestoneKind.priority`. `WeightLogger.log` is the only caller.

- **Kinds**: `firstLog`, `newLow`, `poundsLost(n)`, `goalPercent(n)`, `streak(n)`, `goalReached`, `bmiCategoryImproved`, `monthAnniversary(n)`, `plateauBroken`.
- **De-dup**: `earnedMilestonesCSV` is an **insertion-ordered list**, not a sorted set — the milestone log renders it as history, and sorting ids alphabetically puts `poundsLost-10` before `poundsLost-5`. Only `newLow` and `plateauBroken` are `isRepeatable`; everything else fires once ever.
- **Tiers** (`CelebrationTier`): `subtle` → an inline `MilestoneToast` (a routine 0.2 lb new low should not take over the screen), `standard` → `MilestoneCelebrationView`, `major` → the same plus denser gold confetti.
- **Copy lives in the view layer** (`extension MilestoneEvent`), not the engine, so every English source string stays a compile-time literal the catalogue can extract.
- **The review ask rides a genuine peak** — `goalReached`, `goalPercent ≥ 50`, or `poundsLost ≥ 10` — not any new low. `ReviewRequest.isEligible`'s gates (≥3 logged days, ≥2 lbs lost, once per app version) still apply on top.

### Progress photos and the transformation surface
`ProgressPhotos` is the only way to read `Documents/progress-<date>.jpg`. **Always use `thumbnail(dateKey:maxPixel:)` in lists and scrollers** — it decodes via `CGImageSourceCreateThumbnailAtIndex` at the target size. `full(dateKey:)` is for full-screen viewing and share cards only.

`TransformationCard` appears on Home and Analytics and picks its own variant: a `BeforeAfterSlider` when `ProgressPhotos.pair` exists, otherwise `NumbersComparison`. The numbers variant is deliberately given equal weight — most users have no photos — and scales its bars against the *goal*, not zero, so early progress is visible. Home passes `showDelta: false` because its hero already owns that number.

The log sheet offers camera capture (`CameraPicker`, needs `INFOPLIST_KEY_NSCameraUsageDescription`, set in `project.pbxproj`) alongside the library, and shows the previous photo as a framing reference.

### Feedback (Report a Problem / Request a Feature)
Both are the same reusable `FeedbackSheet` (bottom sheet), parameterized by `FeedbackKind`. Submitting calls `LightAPI.submitFeedback` → `POST /feedback`. (These used to open `mailto:` links; that is gone.)

### Non-linear onboarding
`OnboardingView` is a manual `switch` on an integer `currentStep`, not a `NavigationStack`. `goForward()`/`goBack()` contain conditional skips (e.g. step 14→16), so indices are not contiguous. Steps 20–22 are dark-themed "fact" screens (`isDarkStep`). On completion, `goForward()` seeds all cache keys and calls `SyncManager.completeOnboarding` (which signs up, or logs in on a 409).

### Sign-up vs. sign-in: onboarding branches on whether the account exists
Onboarding used to end at "create a password" unconditionally. A returning user therefore invented a *second* password, signup 409'd behind the scenes, `attemptPendingSignup` tried to log in with that made-up password, got a 401, and discarded the credentials — leaving a device that looked signed up but held no token and no history.

Two things fix it, and `SignInView.swift` serves both:

- **Step 26 asks first.** `EmailStepView.checkThenAdvance()` calls `POST /auth/check-email`, stores the result in `OnboardingView.existingAccount`, and step 27 branches: `SignInView` (one password field, email locked) when the address is taken, `CreatePasswordStepView` (password + confirm) when it isn't.
- **A "Sign in" link sits in the top bar on step 0 only**, so someone reinstalling doesn't have to re-answer 25 questions to reach the email step at all.

Two rules hold here:

- **The lookup is never blocking.** If `check-email` fails — offline, or a deploy that predates the route — `existingAccount` stays `nil` and the flow falls through to the create-account path, which behaves exactly as it did before. Nobody is stopped at the door by a failed lookup. **This is also what happens in production until the backend is redeployed** (see the deployment caveat below).
- **Signing in means the server wins.** `SyncManager.signIn` clears any `PendingSignup`, stores the token, seeds name/start/goal from the response, caches the profile, and calls `refresh()` — the onboarding answers typed on the way to that screen are deliberately discarded. It throws so `SignInView` can show a 401 ("that password doesn't match") differently from a network failure.

### Localization: English source strings are the keys, and English is also the wire format
The app ships **English, German, French, Japanese and Korean** (`knownRegions` in the project file + `Localizable.xcstrings`). iOS matches the device language against the bundle's localizations on its own and falls back to the development region (English) for anything else — there is no in-app language picker and no launch-time language check to write.

Two rules keep it consistent:

- **The English source text is the key.** So `Text("Weight Goal")`, `Button("Cancel")`, `.navigationTitle("Settings")` and friends localize for free — SwiftUI treats a literal as a `LocalizedStringKey`. `Text(someStringVariable)` does **not** localize (that's the `StringProtocol` overload), which is exactly what you want for user data (names, chat text) — use `Text(verbatim:)` to make that explicit for interpolated numbers and symbols.
- **Strings that are also data stay English**, and are translated only at the moment they're drawn, via `L(_:)`. Onboarding answers are the big case: option lists, `Gender.rawValue`, and the selections bound to them are persisted, posted to `/auth/signup`, and used to build the AI coach's system prompt, so they must not change with the device language. Control flow depends on it too (`quitBefore != "Yes"`). The same applies to labels threaded through shared row builders (`infoRow`, `trendCard`, `miniStatCard`, `unitRow`).

Practical notes:

- **`LFormat(_:_:)` for anything with a placeholder.** It's `L` + `String(format:locale:)`, so `%.1f` picks up the locale's decimal comma and `%lld` resolves plural variations from the catalog. Never build a localized sentence with Swift interpolation — `Text("Lost \(x) lbs")` produces the useless key `"Lost %@ lbs"`.
- **Never `String(format:)` without a locale** for displayed numbers; use `LFormat`, `decimalString(_:fractionDigits:)`, or `percentString(_:)`.
- **Never a hardcoded `DateFormatter.dateFormat`** for displayed dates, and no hardcoded weekday/month letter arrays — use `LocalizedCalendar` (it wraps `veryShortWeekdaySymbols`, `shortMonthSymbols` and `Date.formatted(...)`).
- **Lost vs. gained are separate keys** (`"%.1f lbs lost"` / `"%.1f lbs gained"`), not one format with a `%@` verb — word order differs per language.
- `DarkFactStepView` takes one `title` with the accented span wrapped in `**…**`, so each translation can place the emphasis where its own word order needs it.
- `STRING_CATALOG_GENERATE_SYMBOLS = NO` — we don't use the generated symbols, and they collide on keys that differ only in case ("Current weight" vs "Current Weight").
- Requests send `Accept-Language`, and `POST /chat` honours it — see the backend section below. Note this needs the redeploy caveat at the end of that section to take effect in production.

### Third-party config lives in `AppDelegate`
RevenueCat and PostHog are configured (API keys inline) in `application(_:didFinishLaunchingWithOptions:)`. PostHog session replay is enabled with **text inputs and images masked** (health data / photos are not captured).

## Backend (`backend/server.py`)

A single-file Flask app over MongoDB (Atlas). Config comes from `backend/.env` (local) or the host's environment (deployment): `MONGODB_URI`, `MONGODB_DB`, `JWT_SECRET`, `JWT_EXP_HOURS`, `GEMINI_API_KEY`/`GEMINI_MODEL`, `OPENAI_API_KEY`/`OPENAI_MODEL`, `PORT`.

- **Auth** — JWT bearer tokens (`require_auth` decorator). `POST /auth/signup` (called at end of onboarding with the whole profile), `POST /auth/login`, `POST /auth/check-email`, `POST /auth/delete` (soft delete — flips `is_deleted`, never removes data), `GET /me`.
  - **Signup records an approximate location** from the request IP, once, onto the user doc: `signup_ip` plus `signup_location` (`source`, `city`, `region`, `country`, `country_code`, `latitude`, `longitude`, `timezone`). Neither is in `public_user()` — it's operator-facing, and the app never sees it. Two sources in order: **Vercel's `x-vercel-ip-*` edge headers** (the normal path — parsed inline, costs nothing, adds no third party since the edge already terminates the connection; note city/region are percent-encoded, so `São Paulo` needs unquoting), then **`_geo_from_lookup`**, which only runs when `GEOIP_LOOKUP_URL` is set and is deliberately unset because it would send the IP somewhere new. The lookup never runs inline — `attach_location_later` patches it on from a daemon thread, same shape as `notify()`, so signup never waits on a geo service. The Telegram signup alert prints it via `location_line()`. IP geolocation is city-level *at best* and a VPN defeats it — treat it as "roughly where the connection came from". This is personal data attached to a record holding health conditions; see `PRIVACY-DISCLOSURE.md` §5 before extending it.
  - **`/auth/check-email`** returns `{exists, deleted}` and takes no auth. Onboarding calls it at the email step to decide which screen comes next. It deliberately reports soft-deleted accounts as `exists: true, deleted: true`, because those can neither sign up (409, unique index) nor log in (401) — the app needs to say so rather than loop the user. It does confirm whether an address has an account; there's no throttling in this app yet, so that's where to start if abuse matters.
- **Weight** — `POST /weight` (JSON or multipart with an `image`; photos go to GridFS), `GET /weight`, `GET /weight/image/<id>` (owner-only).
- **AI coach** — `POST /chat` (builds the prompt from Mongo, Gemini→GPT, persists both messages), `GET /chat/history`.
  - **Reply language follows `Accept-Language`.** `request_language()` maps the header to one of `SUPPORTED_LANGUAGES` (en/de/fr/ja/ko, matching the app's localizations), collapsing regional variants (`de-AT` → `de`) and falling back to English. `build_system_prompt(..., language)` then tells the model which language to write in, and the choice is saved on the coach message and echoed in the response as `language`.
  - Three things in that `LANGUAGE` block are load-bearing, all learned the hard way: **the app language beats the message language** (an earlier "answer in whatever language the user writes in" clause made a German user get English replies whenever they typed an English question); the **profile values stay English** in Mongo, so the prompt has to say "express these in X, don't quote the English labels back"; and the prompt **repeats the language instruction as its last line**, because everything above it is English and the models otherwise drift into matching that.
  - Gemini 503s (`This model is currently experiencing high demand`) are common enough to see in normal testing — that's what the GPT fallback is for, so don't read one as a broken config.
- **Feedback** — `POST /feedback` with `{ "type": "problem" | "feature", "message", "app_version" }`.
- **Referrals** — `GET /referrals/me`, `POST /referrals/apply`, `POST /referrals/validate` (no auth), `POST /revenuecat/link`, `POST /webhooks/revenuecat` (shared-secret, **fails closed** — 503 until `REVENUECAT_WEBHOOK_AUTH` is set). Collections `referrals` + `revenuecat_events`; `users` gains sparse-unique `referral_code` and sparse `rc_app_user_id`. Referral rejections carry a machine-readable `reason` next to `error`, which is what the app branches on — a translated message can't be matched. See `REFERRALS.md`.
- **Operator alerts (Telegram)** — `notify()` pushes a message to a private chat on every signup (full onboarding profile) and every `/chat` question (user + question text). It is **fire-and-forget on a daemon thread and swallows all errors**: a signup must never fail or slow down because Telegram is unreachable. It no-ops unless both `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID` are set, so local runs are unaffected. Run `python telegram_setup.py` once to discover and store the chat id — a bot cannot message you first, so the id only exists after you message it. All interpolated user text goes through `esc()`; an unescaped `<` in a name makes Telegram reject the whole message. Note this puts health data in front of a third party — see `PRIVACY-DISCLOSURE.md`.
- **Health** — `GET /health` → `{status, db, time}`.
- **Collections** — `users`, `weight_logs`, `chat_messages`, `feedback`, plus GridFS `fs.files`/`fs.chunks`. Indexes are created on startup by `ensure_indexes()` (tolerant of an unreachable DB).

Invariants that mirror the app: **weights are kg**, **all timestamps are timezone-aware UTC** (`utcnow()`), and `public_user()` never leaks the password.

### What leaves the device, and where
`PRIVACY-DISCLOSURE.md` at the repo root is the source of truth for every off-device data flow — what the AI coach sends to Gemini/OpenAI, what the app sends to PostHog, and drafted privacy-policy wording that matches. **Update it whenever you change `build_system_prompt`, the `/chat` payload, or the PostHog calls.** Two things to keep in mind while working in this area:

- The coach prompt carries **self-reported health conditions**, which are special-category data under GDPR Art. 9. Email, password, account id and progress photos are deliberately excluded from it — keep it that way.
- The prompt sends a derived **age**, not the stored `birth_date` (`age_from_birth_date`). Name + gender + exact DOB + health conditions is far more identifying than the coaching needs.

### Known gotchas / non-obvious decisions
- **Passwords are stored in plaintext** (field `password`), by request — not hashed. This is intentional in this codebase; don't "fix" it without asking. It also contradicts the privacy-policy wording, which is a known open item.
- **Deleted accounts + unique email**: `/auth/delete` is a soft delete, and `email` has a unique index, so re-signing-up with the same email 409s and login rejects deleted accounts — a re-registration lockout to be aware of. `/auth/check-email`'s `deleted` flag exists so onboarding can *explain* this instead of dead-ending; the lockout itself is still there.
- **AI coach needs a key**: with `GEMINI_API_KEY`/`OPENAI_API_KEY` unset, `POST /chat` returns 502 ("No AI provider configured") and the app shows a friendly retry.
- **Deployment source is not in this repo**: there is no `vercel.json`/Procfile here, yet the app is deployed on Vercel. The live deployment is built from a separate source, so backend changes here must be propagated to that source and redeployed (e.g. a stale deploy will 404 on newer routes like `/feedback`).

### Dark mode: four roles in `Theme.swift`, and one trap

The app follows the system appearance (nothing sets `preferredColorScheme` or `UIUserInterfaceStyle`). It was originally written light-only with `Color.black` for filled controls and `Color.white` for the surface behind them — literals, so they didn't move in dark mode while `Text` with no explicit colour followed `.primary` and flipped to white. **That mismatch is what made onboarding unreadable: white text on a still-white background.**

Use these instead of the literals:

| Role | Use for | Light → Dark |
| --- | --- | --- |
| `Color.appInk` | filled buttons, selected rows, focus rings, canvas strokes | black → white |
| `Color.appOnInk` | anything drawn **on** `appInk` (button labels, the ✓ inside a selected checkbox, today's weekday letter) | white → black |
| `Color.appSurface` | a plain full-page background | white → black |
| `Color.appCard` | a raised card on a grouped background | white → lifted grey |

**The trap is `appOnInk`.** Any `.foregroundColor(.white)` sitting on a black fill has to become `appOnInk`, or it turns white-on-white in dark. A literal `.white` is only correct on a fill that is itself a fixed colour — a green ✓ circle, the grey offline banner, an always-dark screen. Both dark-mode bugs found after the first pass were this: today's weekday letter, and `TabView.tint(.black)`.

`appCard` is **not** `systemBackground`: in dark that's the same near-black as the page and the card's black drop shadow is invisible too, so the card would vanish entirely.

Screens that are meant to be dark in *both* appearances keep their literals and are deliberately outside this system — the new-low celebration, `WelcomeView`, the three onboarding fact steps (`isDarkStep`), and the launch splash. Add new always-dark screens the same way.

## Conventions

- Styling is inline and literal apart from colour: fixed `.system(size:weight:)` fonts. (Fixed point sizes mean the app does **not** currently scale with Dynamic Type.) For colour use the `Theme.swift` roles, never `Color.black`/`Color.white`; for **progress green use `Color.appAccent`**, not `.green`/`Color(.systemGreen)`, and `Color.appNeutral` for a gain — deliberately not red or grey, because a day-to-day gain is usually water, not failure.
- Prefer the token layer in `DesignSystem.swift`: `.cardStyle()` instead of hand-rolling the rounded-rect-plus-shadow block, `Spacing`/`Radius`/`Motion` instead of bare numbers, and `Haptics` on anything the user caused. (The app shipped with zero haptics; they're the cheapest large gain in perceived quality here.)
- **Never punish absence.** A missed day is an empty ring, not a ✗; the streak counts through *yesterday* so it never reads `0` to someone who just opened the app before weighing in.
- Reusable building blocks already exist — prefer them: `UnitToggle`, `WeightRulerView`, `DateWheelPicker`, `FeedbackSheet`, `InsightTile`, `TransformationCard`, `MilestoneToast`, and the `*StepView` components in `OnboardingView`.
- Icon-only buttons and the custom drag-ruler controls carry `.accessibilityLabel` / adjustable actions — keep that up when adding controls.
