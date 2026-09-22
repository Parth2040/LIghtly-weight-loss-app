# Privacy disclosure — source of truth

What Light actually sends off-device, derived from the code rather than from
memory. Two audiences:

1. **You**, when you need to answer "where does my users' health data go?"
2. **The published privacy policy** (the Notion page linked from Settings →
   Privacy Policy), which has to match this. A draft of that wording is at the
   bottom — it is written to be *accurate*, not to be legal advice. Have it
   reviewed before publishing.

Regenerate the facts below by re-reading `backend/server.py`
(`build_system_prompt`, `/chat`) and `app/Weight Loss app/OnboardingView.swift`
(the PostHog calls) — this file is a snapshot and will drift.

---

## 1. AI coach → Google Gemini (primary) / OpenAI (fallback)

Sent on **every** `/chat` message, assembled by `build_system_prompt()`:

| Group | Fields |
| --- | --- |
| Identity | first name, gender, **age** (derived — the date of birth is *not* sent), height |
| Weight | starting / current / goal weight, remaining, lost so far, target date |
| Habits | diet, exercise frequency, weigh-in frequency |
| **Health** | self-reported conditions (high blood pressure, type 2 diabetes / prediabetes, joint or knee pain, back pain, sleep apnea, low energy, high cholesterol) |
| Motivation | goals, barriers, "how you'd feel if nothing changes" |
| History | the **10 most recent weigh-ins** with timestamps |
| Conversation | the **20 most recent chat messages**, plus the message being sent |

**Never sent to a provider:** email address, password, account/user id, and
progress photos. The provider call is exactly `system_prompt + history +
message` — there is no image path into `_gemini_reply` / `_openai_reply`.

The self-reported health conditions are the most sensitive item here and are
**special-category data under GDPR Art. 9**, which needs an explicit lawful
basis (in practice, explicit consent). The published policy must name this
transfer plainly rather than rely on a general "we may use third-party
services" clause.

Open question, tracked separately: whether the Gemini key is on the free tier,
where Google may use API prompts for product improvement. The paid tier and the
OpenAI API do not train on submitted data by default.

## 2. Analytics → PostHog

**Identifier.** The distinct id is the **backend account id** — an opaque Mongo
id, not the name or email. A distinct id propagates into every event, session
recording, cohort and export, so it must not itself be a personal identifier.
Set in `SyncManager.applyAuth`, once signup or login returns the id.

**Properties** sent alongside it: `name`, `email`, `gender`, `height_cm`,
`start_weight_kg`, `goal_weight_kg`. Plus `capture("onboarding_completed")` with
`start_weight_kg` and `goal_weight_kg`.

So weight and height — health data — reach the analytics vendor, not just the
AI provider. Session replay is configured with `maskAllTextInputs` and
`maskAllImages`, so typed values and progress photos are not captured in
replays, but these event properties are sent as structured data and are not
covered by that masking.

Name and email are properties rather than the key specifically so they can be
scrubbed on a deletion request — you can null a property, but you cannot null
the key every row is filed under.

## 3. Operator alerts → Telegram

The backend pushes two things to a private Telegram chat (`notify()` in
`server.py`), so this is a **third party receiving health data**, not just an
internal log:

- **On signup** — name, email, gender, age, height, start/goal weight and date,
  diet, exercise and weigh-in frequency, goals, barriers, **self-reported
  health conditions**, and the **approximate signup location** (city, region,
  country — see §5).
- **On every coach message** — the user's name, email, and the full text of
  their question, which is frequently about their body, weight or health.

Two consequences worth being deliberate about:

- Telegram is not a processor you have a data agreement with, and messages sit
  in that chat's history on Telegram's servers indefinitely. If the published
  policy lists sub-processors, this belongs on the list.
- Users have no idea their coach questions are mirrored to a human. That is a
  meaningfully different expectation from "an AI answers me", and it is the
  detail most likely to upset someone if they discover it later. Say it in the
  policy, or drop the message body from the alert and send only "user X asked a
  question" as a prompt to go read it in the admin dashboard.

Both alerts are best-effort and off the request path — Telegram being down
never fails a signup — and both are skipped entirely unless `TELEGRAM_BOT_TOKEN`
and `TELEGRAM_CHAT_ID` are set.

## 4. App → Light's own backend

The full onboarding profile, email, password, weigh-ins, and progress photos
(MongoDB Atlas + GridFS).

> **Passwords are stored in plaintext** (field `password`), which `CLAUDE.md`
> records as a deliberate decision. Whatever the published policy says about
> credential security has to match that, or the storage has to change. Do not
> publish a claim that passwords are hashed or encrypted while this is true.

## 5. Signup location, derived from the IP address

At account creation the backend records where the request came from, on the
user document: `signup_ip` (the raw address) and `signup_location`
(`{source, city, region, country, country_code, latitude, longitude,
timezone}`). Neither is returned by `public_user()`, so the app never sees
them — this is operator-facing data only. It is written **once**, at signup;
later requests are not tracked.

Where it comes from matters for disclosure:

- **Normally, from Vercel.** The edge already terminates the connection and
  injects `x-vercel-ip-*` headers. **No third party beyond the existing host
  receives anything**, so this adds no new recipient.
- **Only if `GEOIP_LOOKUP_URL` is set** does the IP go to an external lookup
  service. That is off by default and unset in production precisely because it
  *would* add a recipient. Turning it on means adding that provider to the
  sub-processor list.

Three things to be deliberate about:

- **An IP address is personal data under GDPR** on its own, and here it is
  attached to a record that also holds self-reported health conditions. It
  needs a lawful basis and a retention answer like any other field; `/auth/delete`
  is a soft delete, so today it is retained indefinitely.
- **This is not consented to and not visible in the app.** The user is never
  told their location is recorded, and there is no setting to decline. If the
  purpose is only "which countries are users signing up from", coarsening to
  country and dropping `signup_ip` and the lat/lon gives you that answer with
  far less exposure.
- **It is approximate.** City-level at best, frequently the ISP's regional hub,
  defeated entirely by a VPN. Do not describe it to users as their location, and
  do not use it for anything that has to be right.

## 6. Referrals → RevenueCat, and user-to-user name disclosure

Two flows, and only one of them adds a recipient.

**To RevenueCat.** The backend calls RevenueCat's REST API to read a customer's
entitlement expiry and grant the 7-day promotional entitlement. What travels is
the **RevenueCat app user id** (now the backend account id, via
`Purchases.logIn`) and the entitlement identifier — no weight, no health data, no
email. RevenueCat is already a processor for every subscriber, so this adds no new
recipient and no new category of data; it is the same customer record the app
already reads on launch.

One thing genuinely changed, though: **the RevenueCat customer is no longer
anonymous.** Customers used to be `$RCAnonymousID:…`, unlinkable to an account
without the device. They are now keyed on the backend account id, which means
RevenueCat's records can be joined to ours. That is required for a server-side
reward and is standard, but it is a real reduction in separation and belongs in
the sub-processor description rather than being left implicit.

**Between users.** `GET /referrals/me` shows each party the other's **first name
only** (`public_referral` splits on the first space). Deliberately not the full
name and not the email — but it is still one user seeing another user's data, and
the referred person never explicitly agreed to it. Two options if that matters:
drop the name entirely and show "A friend", or say so at the point the code is
applied. The current copy does not mention it.

Not disclosed to anyone: referral codes are stored on the user document and are
not personal data in any meaningful sense — they are made to be shared publicly.

---

## Draft wording for the privacy policy

> **AI coaching.** When you send a message to the AI Coach, we share the
> following with our AI providers (Google and OpenAI) so they can generate a
> reply for you: your first name, gender, age, height, your starting, current
> and goal weight and target date, your diet and exercise habits, the health
> conditions you told us about during setup, the goals and barriers you
> selected, your ten most recent weigh-ins, and your recent conversation with
> the coach. We do **not** share your email address, your password, or your
> progress photos with them.
>
> Some of this — in particular the health conditions you report — is sensitive
> personal data. We only process and share it to provide the coaching feature,
> and only with your explicit consent. You can stop this at any time by not
> using the AI Coach; deleting your account removes the underlying data from
> our systems.
>
> **Where you signed up.** When you create an account we record the IP address
> the request came from, and the approximate city, region and country it maps
> to, so we can understand where our users are. This is an estimate — it is
> often only accurate to the region, and reflects your internet connection
> rather than your device. We do not track your location at any other time, and
> the app does not use your device's location services.
>
> **Analytics.** We use PostHog to understand how the app is used. This
> includes your name, gender, height, and your starting and goal weight.
> Screen recordings have all typed text and all images masked, so your entries
> and progress photos are never captured in them.

Note the second paragraph promises *explicit consent*. The app does not
currently ask for it — the coach is available immediately after onboarding.
Either add a one-time consent step before first use of the Coach tab, or
reword this to match what the app actually does.
