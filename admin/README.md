# Light Admin

Growth, engagement and outcome metrics for **Light: Weight Loss Tracker**, read
straight from the app's MongoDB Atlas database.

Next.js 16 (App Router) · TypeScript · Tailwind 4 · shadcn/ui · MongoDB driver.

```bash
cd admin
cp .env.example .env.local      # fill in MONGODB_URI
npm install
npm run dev                     # http://127.0.0.1:3000
```

`npm run schema:check` verifies the live database still has every field the
metrics depend on. Run it after any backend change — the backend doesn't know
this project exists, and a renamed field turns a metric into a silent zero.

## Local-only, no sign-in

There is no login. That's deliberate — this is a tool you run on your own
machine, and a shared password would be security theatre.

The consequence: **`npm run dev` binds to `127.0.0.1`, not `0.0.0.0`.** Without
that, every device on the same wifi could open the dashboard and page through
users' weights, self-reported health conditions, and progress photos. Don't
change the host flag, and don't deploy this anywhere public without adding auth
first.

Use a **read-only** Atlas user for `MONGODB_URI`. The dashboard never writes.

## Why this is a separate app, not part of `backend/`

- The deployed Flask backend is built from a **different repository** (see the
  root `CLAUDE.md`), so admin routes added there wouldn't ship without
  propagating them to that source.
- Admin work runs heavy aggregations. Those must not be able to slow down
  `/chat` or `/weight` for real users.
- Read-only by design: nothing here can corrupt app data.

The cost of separating: this app duplicates knowledge of the collection shapes.
`lib/schema.ts` is the single place that knowledge lives, and `schema:check` is
what stops it drifting quietly.

## What the numbers mean

**Active means "logged a weigh-in", not "opened the app."** Nothing in the app
records an open — see `/schema` in the running dashboard for the gap list. That
constraint turns out to suit the product: an open with no weigh-in isn't
progress, and weekly logging rate is the metric everything else follows from.

Metrics the data cannot support render as **blocked**, naming the field that
would unblock them. They are never shown as `0` — a real zero and a field that
was never written look identical on a card, and only one means something.

Rates carry their denominator (`n=`). At a two-digit user count most of these
percentages move in double-digit jumps when a single person logs.

## Not covered: revenue

There are no subscription, trial, MRR, churn or country metrics. RevenueCat
holds all of that and nothing pipes it into Mongo, so rather than ship a
half-wired integration the dashboard simply doesn't claim to measure it.

If you ever want it, two things are needed — a RevenueCat webhook writing a
`subscription` sub-document onto the user, **and** `Purchases.logIn(userID)` in
the iOS app. Without the second one every subscriber is an anonymous
`$RCAnonymousID:…` that can't be matched to an account at all.

## Still missing from the data

| Metric | Needs | Where |
|---|---|---|
| DAU / WAU / stickiness | `users.last_active_at` | iOS app + backend: ping on foreground |
| Time to activation | `users.onboarding_completed_at` | backend |

## Publishing outcome numbers

Row 3 is genuinely valuable and almost nobody in this category measures it. It's
also the row that becomes a weight-loss efficacy claim the moment it appears in
an ad or a store listing, and those are held to a strict standard. Keep public
wording tied to exactly what is computed here — a median over a self-selected,
self-reported cohort — and have it reviewed by a lawyer.
