# Referrals — "Give 7 days, get 7 days"

A referral system with **asymmetric benefits**:

| Side | Benefit | When |
| --- | --- | --- |
| **Referred user** (enters the code) | Sees the **discounted offering** as their paywall | Immediately, before they buy |
| **Referrer** (owns the code) | **7 extra days** — billed 7 days later where Apple permits, otherwise 7 days of access | After the referred user subscribes |

Set `REFERRAL_REWARD_REFERRED_USER=true` to grant days to both sides instead.

This document is the operator's reference: what changed, what has to be
configured, how the reward actually works, and how to verify it.

---

## 1. The one-paragraph version

Every account gets a permanent 6-character code (`K7RM2Q`). A new user types it
on the account-creation screen; the app validates it, queues it, and binds it
server-side the moment the account exists. Nothing is rewarded yet. When that
user subscribes, RevenueCat sends an `INITIAL_PURCHASE` webhook; the backend maps
the RevenueCat customer to our user, finds their pending referral, reads each
side's *current entitlement expiry* from RevenueCat, and pushes each out by 7
days — **moving Apple's real renewal date** where Apple allows it, falling back to
a promotional entitlement (access only) where it doesn't. It verifies the new
expiry by reading it back, and only then records the reward. Every step is
idempotent.

---

## 2. What the spec assumed that wasn't there

Two premises in the original brief did not hold in this codebase, and both
required building rather than extending:

| Assumed | Actually |
| --- | --- |
| "Update the *existing* RevenueCat webhook handler" | There was no RevenueCat code in `server.py` at all. `POST /webhooks/revenuecat` is the first one. |
| "Use the existing RevenueCat identity/mapping logic" | The app called `Purchases.configure(withAPIKey:)` with **no app user ID**, so every customer was anonymous (`$RCAnonymousID:…`). A webhook could never be traced to an account. `RevenueCatIdentity` (`Weight_Loss_appApp.swift`) now calls `Purchases.logIn(<backend user id>)`. |

The second is the more consequential one — see §7.

---

## 3. How the 7-day reward actually works

There are **two mechanisms**, and the difference is the whole point of the
feature. The reward engine picks per user, per grant.

### A. Subscription extension — preferred, moves the real billing date

```
POST /v1/subscribers/{app_user_id}/subscriptions/{transaction_id}/extend
{ "extend_by_days": 7, "extend_reason_code": 1 }
```

This calls through to Apple's *Extend a Subscription Renewal Date* API. The
customer's renewal genuinely moves: billed 6 Aug → billed 13 Aug. This is what a
user means by "7 free days".

**Apple's constraints, all of which we handle:**

| Constraint | Handling |
| --- | --- |
| 1–90 days per extension | Clamped |
| **2 extensions per customer per year** | Counted ourselves in `users.rc_extensions` (rolling 365 days); the 3rd falls back to B |
| Not allowed during a **free trial / intro offer** | Detected up front → B |
| Not allowed when expired, in billing retry, or in a grace period past expiry | Detected up front → B |
| App Store only | Non-Apple stores → B |
| Needs a transaction id | Harvested from webhooks into `users.rc_transaction_id`; absent → B |

Apple emails the customer about the extension automatically.

> ⚠️ The trial case is **not** an edge case. `REFERRAL_QUALIFY_ON_TRIAL` defaults
> to `true`, so a referred user typically qualifies *while still in their free
> trial* — where Apple refuses extension. Referred users therefore commonly get
> mechanism B, while their referrer (mid-subscription) gets A.

### B. Promotional entitlement — fallback, access only

```
POST /v1/subscribers/{app_user_id}/entitlements/{entitlement_id}/promotional
{ "end_time_ms": 1789948800000 }
```

Grants entitlement access alongside the store subscription. RevenueCat is
explicit that this "does not extend subscription status and works independently
of App Store or Play Store billing and will never charge a user". **The billing
date does not move.** For a continuously-renewing subscriber the extra days are
effectively invisible — their subscription renews on schedule and covers the
window anyway. The days only materialise if they cancel or lapse.

It is still the right fallback: it always works, on any subscription state, with
no cap.

### The target expiry, shared by both

Computed once, as:

```
target = (current entitlement expiry, or now if expired/absent) + 7 days
```

Reading the *entitlement* expiry rather than a product's is what makes this
uniform across monthly, annual, trial, intro and cancelled-but-still-active —
RevenueCat has already collapsed all of them into one date.

| State | Behaviour |
| --- | --- |
| Active monthly/annual (App Store) | **Billing date moves** +7 days |
| Trial / intro | Access +7 days; billing unchanged (Apple refuses extension) |
| Cancelled, still active | Billing date moves +7 (access continues 7 days later) |
| Expired / never subscribed | Access for 7 days from now |
| Lifetime | Nothing to extend; recorded as done |
| Account deleted | Skipped; the *other* side still pays out |

`*_reward_mode` on the referral records which path ran: `extend`, `promo`,
`already_applied`, `lifetime`, `skipped_deleted`, or `discounted_paywall` (the referred user, whose benefit was the paywall they saw).

> **Apple's intended use.** RevenueCat's own docs note it is "unclear whether
> using subscription extensions for promotional offers aligns with Apple's
> intended use" — the API was built for outages and goodwill. Set
> `REFERRAL_USE_SUBSCRIPTION_EXTENSION=false` to disable mechanism A entirely and
> fall back to access-only rewards if this ever becomes a review concern.

## 4. Idempotency: why a retried webhook can't give 14 days

Four independent layers, because this is the one thing that must never break:

1. **An absolute target anchors every retry.** The target expiry is persisted
   to the referral *before* RevenueCat is called, and never recomputed. The
   promotional path re-sends that same `end_time_ms`, so replays are inert.

   The extension path needs more care, because `extend_by_days` is **relative** —
   calling it twice would add fourteen days to a real billing date. Two guards:
   `apply_reward` re-reads the live expiry and returns `already_applied` without
   calling if it already reaches the target; and when it does call, it extends by
   the *remaining gap to the target*, never a flat 7. No sequence of retries can
   push the expiry past the instant computed once, up front.
2. **Per-side guards.** `referrer_reward_granted_at` / `referred_reward_granted_at`
   are checked first and short-circuit. A half-failed reward retries only the
   half that failed.
3. **Event-level dedup.** The RevenueCat event id is the `_id` of the
   `revenuecat_events` collection. A redelivery of an already-settled event
   returns early. Events whose reward *failed* are deliberately allowed to
   reprocess — that is how a transient failure heals.
4. **Database constraints.** `referrals.referred_user_id` is uniquely indexed, so
   a concurrent double-apply loses to a `DuplicateKeyError` rather than creating
   two referral rows. That single index enforces "one code per account" and "one
   reward per referrer/referred pair".

Verified by `test_duplicate_webhook_delivery_grants_once`,
`test_distinct_events_for_same_user_grant_once`,
`test_partial_failure_then_retry_grants_only_missing_side`, and
`test_crash_between_grant_and_record_does_not_double_extend`,
`test_duplicate_webhook_does_not_double_extend_billing_date`,
`test_replayed_grant_after_lost_bookkeeping_does_not_double_extend` and
`test_partial_extension_is_topped_up_not_repeated`.

---

## 5. The `duration` fallback, and why it's narrow

If RevenueCat rejects `end_time_ms` with a 400, the code can fall back to
`duration: "weekly"` — but **only when the two are equivalent**, i.e. when the
user has no active entitlement so the target is already "now + 7 days".

For an active subscriber they are not equivalent: `weekly` means 7 days *from
now*, which for someone with 16 days remaining would grant them **less** time
than they already have, silently turning the reward into a no-op. In that case
the 400 is raised and the reward stays retryable instead.

This was caught by a test, not by review — `test_duration_fallback_used_only_where_it_is_equivalent`.

---

## 6. Qualification rules

A referral is only rewarded on a **first qualifying purchase**:

- Qualifying events: `INITIAL_PURCHASE`, `NON_RENEWING_PURCHASE`.
- With `REFERRAL_QUALIFY_ON_TRIAL=false`, a `TRIAL`-period purchase does not
  qualify; the first `RENEWAL` with `period_type=NORMAL` does instead.
- `RENEWAL` never qualifies under the default config — that's how an existing
  subscriber is structurally unable to trigger a payout.
- Sandbox events are accepted only while `REFERRAL_ALLOW_SANDBOX=true`.

Never rewarded for: entering a code, creating an account, opening the paywall, or
starting a purchase.

---

## 7. Identity mapping

```
iOS app  ──Purchases.logIn(<mongo _id>)──▶  RevenueCat customer
   │                                              │
   └──POST /revenuecat/link {app_user_id}──▶  users.rc_app_user_id
                                                  │
                    webhook event.app_user_id / original_app_user_id / aliases
                                                  ▼
                                    user_from_rc_ids() → our user
```

Lookup order: stored `rc_app_user_id`, then any identifier that parses as a Mongo
`ObjectId`. Aliases and `original_app_user_id` are both tried, which is what makes
pre-existing anonymous customers resolve after they log in.

### ⚠️ Before shipping: check Transfer Behavior

`Purchases.logIn` moves an anonymous customer's purchases onto the identified id.
Confirm **RevenueCat → Project Settings → Transfer Behavior** is set to transfer
(rather than block) so existing subscribers keep their entitlement when they first
open the updated app. Verify with one existing subscriber in TestFlight before a
full release.

---

## 8. Database changes

No migration required — every field is additive and lazily populated.

### `users` (new fields)

| Field | Notes |
| --- | --- |
| `rc_extensions` | Timestamps of renewal-date extensions we granted, for the yearly cap. |
| `rc_transaction_id` | Store transaction id, harvested from webhooks; needed to address the extend endpoint. |
| `referral_code` | Unique, **sparse** index. Sparse because accounts created before this feature have no such field, and a plain unique index would collide them all on null. |
| `rc_app_user_id` | Sparse index. The RevenueCat customer id. |

### `referrals` (new collection)

```
_id, referrer_user_id, referred_user_id, referral_code, status,
created_at, updated_at, qualified_at, rewarded_at, qualifying_event_id,
referrer_reward_granted_at,  referred_reward_granted_at,
referrer_target_expires_at,  referred_target_expires_at,     ← idempotency anchors
referrer_reward_mode,        referred_reward_mode,           ← extend|fresh|lifetime|skipped_deleted
referrer_reward_error,       referred_reward_error,
reward_attempts
```

Statuses: `PENDING` → `QUALIFIED` → `REWARDED`, plus `INVALID`.
`QUALIFIED` is the retryable state: the purchase is confirmed but at least one
extension is not. Recovery is RevenueCat's webhook redelivery — the handler
returns 500 while a side is outstanding, which is what asks for another
delivery.

Indexes: `referred_user_id` **unique**, `(referrer_user_id, created_at)`, `status`.

### `revenuecat_events` (new collection)

`_id` is the RevenueCat event id. Holds `type`, `app_user_id`, `environment`,
`period_type`, `received_at`, `processed_at`, `result`, `user_id`, `referral_id`.

---

## 9. API changes

| Endpoint | Auth | Purpose |
| --- | --- | --- |
| `GET /referrals/me` | Bearer | Code (generated lazily), totals, history |
| `POST /referrals/apply` | Bearer | Bind a code to this account |
| `POST /referrals/validate` | none | Does this code exist? Returns `{valid}` only |
| `POST /revenuecat/link` | Bearer | Record the RevenueCat app user id |
| `POST /webhooks/revenuecat` | shared secret | The only reward trigger |

`public_user()` (and therefore `/me`) now also returns `referral_code`.

**Error shape.** Referral rejections carry a machine-readable `reason` alongside
the human `error`, because "already used" and "invalid" need different UI *and*
different retry behaviour, and matching on a translated message would break:

```json
{ "error": "Invalid referral code.", "reason": "invalid" }
```

Reasons: `invalid`, `already_used`, `self`, `already_subscribed`.

---

## 10. Environment variables

| Variable | Required | Default | Notes |
| --- | --- | --- | --- |
| `REVENUECAT_SECRET_KEY` | **yes** | — | v1 **secret** key (`sk_…`). Not the app's `appl_…` key. Without it, referrals record but rewards stay pending. |
| `REVENUECAT_WEBHOOK_AUTH` | **yes** | — | Shared secret. **The webhook rejects everything until this is set** (fails closed). |
| `REVENUECAT_ENTITLEMENT_ID` | no | `Weight Loss App Pro` | Must match the app. |
| `REVENUECAT_API_BASE` | no | `https://api.revenuecat.com/v1` | |
| `REFERRAL_REWARD_DAYS` | no | `7` | |
| `REFERRAL_QUALIFY_ON_TRIAL` | no | `true` | |
| `REFERRAL_ALLOW_SANDBOX` | no | `true` | **Set `false` in production** once verified. |
| `REFERRAL_USE_SUBSCRIPTION_EXTENSION` | no | `true` | `false` = access-only rewards, billing date never moves. |
| `REVENUECAT_EXTEND_REASON_CODE` | no | `1` | Apple reason code: 0 Undeclared, 1 Customer Satisfaction, 2 Other, 3 Service Issue. |
| `REFERRAL_MAX_EXTENSIONS_PER_YEAR` | no | `2` | Apple's cap. We stop before hitting it and fall back. |
| `REFERRAL_REWARD_REFERRED_USER` | no | `false` | `true` grants days to the referred user too. Default: their benefit is the discounted paywall. |

⚠️ **`backend/.env` is tracked in git** (a pre-existing problem — the root
`.gitignore` documents it and the fix). The new keys are committed **blank** on
purpose. Put the real secret key in the Vercel project's environment variables,
and locally in `.env.local` or your shell — never in `.env`.

---

## 11. RevenueCat dashboard configuration

1. **Project Settings → API keys** → copy the **Secret** key (`sk_…`) →
   `REVENUECAT_SECRET_KEY`.
2. **Integrations → Webhooks → Add**
   - URL: `https://weight-loss-app-backend.vercel.app/webhooks/revenuecat`
   - Authorization header value: a long random string → `REVENUECAT_WEBHOOK_AUTH`
   - Environment: send both Sandbox and Production while testing.
   - Events: `INITIAL_PURCHASE` and `NON_RENEWING_PURCHASE` at minimum. Add
     `RENEWAL` only if you set `REFERRAL_QUALIFY_ON_TRIAL=false`.
3. **Project Settings → Transfer Behavior** — see §7.
4. Confirm the entitlement identifier is exactly `Weight Loss App Pro`.

---

## 12. Logging

Structured, prefixed `referral.<event>`, **ids only** — no email, no name, because
these lines land in a hosting provider's log drain and a referral debug trail is
not a reason to put personal data there.

```
referral.code_created        referral.applied            referral.applied_after_purchase
referral.apply_rejected      referral.webhook_received   referral.purchase_detected
referral.qualification_started
referral.extension_started   referral.extension_succeeded  referral.extension_failed
referral.extension_skipped_lifetime  referral.reward_skipped_deleted
referral.rewarded            referral.reward_failed
referral.webhook_duplicate_ignored   referral.webhook_unauthorized
referral.rc_linked
```

A rewarded referral also fires a Telegram operator alert, consistent with signup
and coach alerts.

---

## 13. Testing

### Automated

```bash
cd backend
pip install mongomock          # test-only; deliberately not in requirements.txt
python3 test_referrals.py
```

**50 tests, all passing.** MongoDB is mongomock and RevenueCat is a fake that
models entitlement expiry as `max(store, promotional)` — faithfully enough that a
double-extension bug shows up as a 14-day expiry.

The suite overrides every sensitive environment variable *before* importing
`server`, and asserts on the result, so it cannot touch the real Atlas cluster,
Telegram, or RevenueCat.

Covered: normal flow · invalid code · self-referral · duplicate code · duplicate
webhook · distinct-event replay · partial failure + retry · crash between grant
and record · naive datetimes from real Mongo · expired · annual · monthly ·
cancelled-but-active · lifetime · trial (both configs) · renewal · sandbox gating
· unmapped customer · anonymous-alias mapping · existing-subscriber rejection ·
RevenueCat outage · duration fallback · apply-after-purchase race · deleted
referrer · webhook auth · backward compatibility of every existing
endpoint.

Extension-specific: billing date actually moves · duplicate webhook does not
double-extend · partial extension tops up to the target rather than repeating ·
free trial falls back · yearly cap falls back · year-old stamps don't count ·
billing-retry / grace-period / non-App-Store / missing-transaction-id all fall
back · Apple rejection falls back · transaction id harvested from webhooks ·
extension disabled by config.

### Manual — required before release

The automated suite cannot exercise real RevenueCat. These must be done in
sandbox with `REFERRAL_ALLOW_SANDBOX=true`:

1. **End-to-end.** Account A → note code. Account B (fresh sandbox Apple ID) →
   onboarding → enter A's code → subscribe. Then check **RevenueCat → Customers**
   for both: the `Weight Loss App Pro` entitlement expiry should be 7 days past
   what the store subscription alone would give, and a promotional entitlement
   should be listed. Confirm `referrals` shows `REWARDED` with both
   `*_reward_granted_at` set.
2. **App killed after purchase.** Force-quit during the purchase confirmation.
   The reward must still land — it is webhook-driven, never client-driven.
3. **Duplicate delivery.** RevenueCat → Webhooks → the event → *Resend*. Expiry
   must not move.
4. **Existing subscriber upgrade path.** Install the update on a device with a
   live subscription; confirm the entitlement survives `logIn` (§7).
5. **Monthly vs annual.** Verify +7 on each.

---

## 14. Deployment steps

1. ⚠️ **The live backend is built from a different repository** (see root
   `CLAUDE.md`). Copy `backend/server.py` to that source and deploy it, or the
   app's new endpoints 404 in production. Everything backend-side is in that one
   file specifically to make this a single-file copy.
2. Set `REVENUECAT_SECRET_KEY` and `REVENUECAT_WEBHOOK_AUTH` in the Vercel
   project's environment variables. Redeploy.
3. Configure the RevenueCat webhook (§11) pointing at the deployed URL.
4. Verify: `curl -s https://…/health` and an unauthenticated
   `POST /webhooks/revenuecat` returning **401** (not 503 — 503 means
   `REVENUECAT_WEBHOOK_AUTH` didn't reach the deploy).
5. Ship the app build. Indexes are created on startup by `ensure_indexes()`; no
   migration step.
6. Run the manual tests in §13.
7. Set `REFERRAL_ALLOW_SANDBOX=false` once verified in production.

### Rollout ordering

The backend must be deployed **before** the app build reaches users. Until it is,
`POST /referrals/validate` fails, and the app deliberately falls through: the code
is accepted, queued, and applied once the backend catches up. Nobody is blocked at
the door by a route that doesn't exist yet — the same principle
`/auth/check-email` already follows.

---

## 15. Backward compatibility

- Accounts created before this feature have no `referral_code`; one is generated
  on first `GET /referrals/me`. No migration, no re-registration.
- Both new `users` indexes are **sparse**, so existing documents are unaffected.
- The signup route now has two unique indexes that can reject an insert, so the
  error is attributed rather than assumed — a referral-code collision retries,
  and only a genuine email duplicate returns 409. (Getting that backwards would
  tell a brand-new user their email was taken.)
- `test_existing_endpoints_still_work` asserts `/health`, `/me`, `/weight` (both
  directions), `/auth/check-email`, `/auth/login`, `/feedback` and the signup-409
  path all behave as before.

---

## 16. Fraud prevention

| Rule | Enforced by |
| --- | --- |
| No self-referral | Explicit check in `/referrals/apply` |
| One code per account, ever | Unique index on `referrals.referred_user_id` |
| Code can't be changed once applied | `/referrals/apply` rejects with `already_used` |
| Only first-time subscribers pay out | `INITIAL_PURCHASE`-only gate + entitlement check at apply time |
| Existing subscribers can't farm | `already_subscribed` rejection (with a 1-hour grace window for the purchase-lands-first race, so a genuine new user isn't caught by it) |
| One reward per pair | Unique index + per-side granted timestamps |
| Duplicate webhooks | §4, all four layers |
| Codes are unguessable-ish | 31⁶ ≈ 887M; no ambiguous characters |

Deliberately **not** implemented: device fingerprinting. The app has no such
infrastructure and the brief said not to add it.

**Not yet rate-limited.** `/referrals/validate` and `/referrals/apply` are
unthrottled, as is the pre-existing `/auth/check-email`. If referral-code
enumeration ever matters, throttle all three together — `/referrals/validate`
returns only `{valid}` and no identifying information, which limits the payoff.

---

## 17. iOS changes

| File | Change |
| --- | --- |
| `Referrals.swift` | **new** — wire types, `ReferralStore` (queued code + cached state) |
| `ReferralView.swift` | **new** — the Invite Friends screen |
| `APIClient.swift` | 4 endpoints, `APIError.reason`, `applyPendingReferral()`, `syncRevenueCatIdentity()`, `postAuthSetup()` |
| `Weight_Loss_appApp.swift` | `RevenueCatIdentity`, `SubscriptionManager.adopt(_:)` |
| `OnboardingView.swift` | `ReferralCodeSection` on the account-creation step |
| `ContentView.swift` | Settings → Invite Friends |
| `Localizable.xcstrings` | 36 new keys × en/de/fr/ja/ko |

### Why the code is queued rather than sent immediately

The referral code is typed on the account-creation screen — the last screen
*before* the account exists. There is no auth token yet, and onboarding can finish
offline, in which case signup itself is deferred to the Keychain and may not
complete for hours.

So the code is validated for instant feedback (establishing nothing) and queued in
`ReferralStore`. `SyncManager.postAuthSetup()` binds it the moment a token exists —
identity first, then the code — which puts the referral on record before the
paywall can be reached. Terminal rejections clear the queue; transient failures
keep it, exactly like `PendingSignup` and `pendingWeightPushesCSV`.

### UI copy rule

Nothing claims days have been earned until the server says `REWARDED`. A referral
reads "applied" while `PENDING`, "adding your days…" while `QUALIFIED` (purchase
confirmed, RevenueCat not yet), and only then "you earned 7 extra days".

Note the share text says **Light**, the app's actual display name — the original
brief said "Lightly", which appears to have been a slip.
