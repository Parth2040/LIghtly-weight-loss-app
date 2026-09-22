import { ObjectId } from "mongodb";
import { getDb } from "./mongo";
import { COLLECTIONS, UserDoc, WeightLogDoc } from "./schema";

export const KG_TO_LBS = 2.20462;
export const lbs = (kg: number) => kg * KG_TO_LBS;

const DAY = 86_400_000;

/** UTC midnight, matching how the backend stamps `logged_at` / `created_at`. */
export function startOfUTCDay(d: Date): Date {
  return new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()));
}
export const daysBetween = (a: Date, b: Date) =>
  Math.floor((startOfUTCDay(b).getTime() - startOfUTCDay(a).getTime()) / DAY);

export function median(values: number[]): number | null {
  if (!values.length) return null;
  const s = [...values].sort((a, b) => a - b);
  const mid = s.length >> 1;
  return s.length % 2 ? s[mid] : (s[mid - 1] + s[mid]) / 2;
}

/**
 * A metric that may be unavailable. Rendering `null` as "0" would be a lie — a
 * genuine zero and a field we never wrote look identical once they're on a card.
 */
export interface Metric {
  value: number | null;
  /** Percentage change vs the preceding window of equal length. */
  delta?: number | null;
  /** Set when the number cannot be computed; names the gap that blocks it. */
  blockedBy?: string;
}

const ok = (value: number | null, delta?: number | null): Metric => ({ value, delta });
const blocked = (blockedBy: string): Metric => ({ value: null, blockedBy });

function pctChange(current: number, prior: number): number | null {
  if (prior === 0) return current === 0 ? 0 : null; // null renders as "—", not "+∞"
  return ((current - prior) / prior) * 100;
}

// ── Shared load ──────────────────────────────────────────────────────────────

interface UserLogs {
  userId: string;
  logs: { at: Date; kg: number }[]; // ascending
  count: number;
  first: Date;
  last: Date;
}

async function loadAll() {
  const db = await getDb();

  const users = (await db
    .collection<UserDoc>(COLLECTIONS.users)
    // Explicit projection: the password field must never leave the database.
    .find(
      { is_deleted: { $ne: true } },
      {
        projection: {
          password: 0,
          nothing_changes_feeling: 0,
          accomplishments: 0,
          weight_barriers: 0,
          health_problems: 0,
        },
      },
    )
    .toArray()) as UserDoc[];

  const grouped = await db
    .collection<WeightLogDoc>(COLLECTIONS.weightLogs)
    .aggregate<{ _id: ObjectId; logs: { at: Date; kg: number }[]; count: number }>([
      { $sort: { logged_at: 1 } },
      {
        $group: {
          _id: "$user_id",
          logs: { $push: { at: "$logged_at", kg: "$weight_kg" } },
          count: { $sum: 1 },
        },
      },
    ])
    .toArray();

  const byUser = new Map<string, UserLogs>();
  for (const g of grouped) {
    if (!g.logs.length) continue;
    byUser.set(g._id.toString(), {
      userId: g._id.toString(),
      logs: g.logs,
      count: g.count,
      first: g.logs[0].at,
      last: g.logs[g.logs.length - 1].at,
    });
  }
  return { users, byUser };
}

// ── Overview ─────────────────────────────────────────────────────────────────

export interface Overview {
  growth: {
    totalUsers: Metric;
    signupsToday: Metric;
    signups7d: Metric;
    signups30d: Metric;
    activationRate: Metric;
  };
  engagement: {
    weeklyLoggingRate: Metric;
    activeThisWeek: Metric;
    dau: Metric;
    stickiness: Metric;
    retentionD1: Metric;
    retentionD7: Metric;
    retentionD30: Metric;
    silentChurn: Metric;
  };
  outcomes: {
    medianChangeD30: Metric;
    medianChangeD60: Metric;
    medianChangeD90: Metric;
    lostAnyByD30: Metric;
    reachedGoal: Metric;
    onPace: Metric;
    medianDaysToFirstLog: Metric;
  };
  charts: {
    signupsByDay: { date: string; signups: number }[];
    logsByDay: { date: string; logs: number; users: number }[];
    retentionCurve: { day: number; pct: number | null; cohort: number }[];
  };
  cohortSizes: { d1: number; d7: number; d30: number };
  generatedAt: string;
}

export async function getOverview(): Promise<Overview> {
  const { users, byUser } = await loadAll();
  const now = new Date();
  const today = startOfUTCDay(now);

  const since = (days: number) => new Date(today.getTime() - days * DAY);
  const countSignups = (from: Date, to: Date) =>
    users.filter((u) => u.created_at >= from && u.created_at < to).length;

  const tomorrow = new Date(today.getTime() + DAY);
  const signupsToday = countSignups(today, tomorrow);
  const signups7d = countSignups(since(7), tomorrow);
  const signups30d = countSignups(since(30), tomorrow);

  // ── Row 1: growth
  const activated = users.filter(
    (u) => u.onboarding_completed && (byUser.get(u._id.toString())?.count ?? 0) > 0,
  ).length;

  // ── Row 2: engagement, defined by logging (see ACTIVITY_DEFINITION)
  const loggedIn = (fromDaysAgo: number, toDaysAgo = 0) => {
    const from = since(fromDaysAgo).getTime();
    const to = since(toDaysAgo).getTime() + DAY;
    return new Set(
      [...byUser.values()]
        .filter((l) => l.logs.some((p) => p.at.getTime() >= from && p.at.getTime() < to))
        .map((l) => l.userId),
    );
  };

  const activeThisWeek = loggedIn(7);
  const activeLastWeek = loggedIn(14, 7);
  const silentChurn = [...activeLastWeek].filter((id) => !activeThisWeek.has(id)).length;

  // Only users who existed for the whole window belong in the denominator —
  // someone who signed up yesterday cannot have "logged in the last 7 days"
  // in any meaningful sense, and including them drags the rate down.
  const eligibleForWeek = users.filter((u) => daysBetween(u.created_at, now) >= 7);
  const activeAmongEligible = eligibleForWeek.filter((u) =>
    activeThisWeek.has(u._id.toString()),
  ).length;

  const retention = (dayN: number): { metric: Metric; cohort: number } => {
    // Only users old enough to have had the chance.
    const cohort = users.filter((u) => daysBetween(u.created_at, now) >= dayN);
    if (!cohort.length) return { metric: ok(null), cohort: 0 };
    const retained = cohort.filter((u) => {
      const l = byUser.get(u._id.toString());
      if (!l) return false;
      return l.logs.some((p) => daysBetween(u.created_at, p.at) === dayN);
    }).length;
    return { metric: ok((retained / cohort.length) * 100), cohort: cohort.length };
  };

  const r1 = retention(1);
  const r7 = retention(7);
  const r30 = retention(30);

  // ── Row 3: outcomes
  /** Weight closest to day N after signup, within ±7 days of it. */
  const weightNear = (u: UserDoc, dayN: number): number | null => {
    const l = byUser.get(u._id.toString());
    if (!l) return null;
    let best: { d: number; kg: number } | null = null;
    for (const p of l.logs) {
      const d = Math.abs(daysBetween(u.created_at, p.at) - dayN);
      if (d <= 7 && (!best || d < best.d)) best = { d, kg: p.kg };
    }
    return best?.kg ?? null;
  };

  const changeAt = (dayN: number): Metric => {
    const deltas: number[] = [];
    for (const u of users) {
      if (daysBetween(u.created_at, now) < dayN) continue; // not old enough yet
      if (typeof u.start_weight_kg !== "number") continue;
      const kg = weightNear(u, dayN);
      if (kg == null) continue;
      deltas.push(lbs(u.start_weight_kg - kg)); // positive = lost
    }
    return deltas.length ? ok(median(deltas)) : ok(null);
  };

  const d30Cohort = users.filter(
    (u) => daysBetween(u.created_at, now) >= 30 && typeof u.start_weight_kg === "number",
  );
  const lostAnyByD30 = d30Cohort.filter((u) => {
    const kg = weightNear(u, 30);
    return kg != null && u.start_weight_kg! - kg > 0;
  }).length;

  const withGoal = users.filter(
    (u) =>
      typeof u.start_weight_kg === "number" &&
      typeof u.current_weight_kg === "number" &&
      typeof u.goal_weight_kg === "number" &&
      u.start_weight_kg > u.goal_weight_kg,
  );
  const reachedGoal = withGoal.filter((u) => u.current_weight_kg! <= u.goal_weight_kg!).length;
  const onPace = withGoal.filter((u) => {
    if (u.current_weight_kg! <= u.goal_weight_kg!) return true;
    if (!u.goal_date) return false;
    const goalDate = new Date(`${u.goal_date}T00:00:00Z`);
    const totalDays = daysBetween(u.created_at, goalDate);
    const elapsed = daysBetween(u.created_at, now);
    if (totalDays <= 0 || elapsed <= 0) return false;
    const required = (u.start_weight_kg! - u.goal_weight_kg!) / totalDays;
    const actual = (u.start_weight_kg! - u.current_weight_kg!) / elapsed;
    return actual >= required;
  }).length;

  const daysToFirstLog = users
    .map((u) => {
      const l = byUser.get(u._id.toString());
      return l ? daysBetween(u.created_at, l.first) : null;
    })
    .filter((d): d is number => d != null && d >= 0);

  // ── Charts
  const signupsByDay: { date: string; signups: number }[] = [];
  const logsByDay: { date: string; logs: number; users: number }[] = [];
  for (let i = 29; i >= 0; i--) {
    const from = new Date(today.getTime() - i * DAY);
    const to = new Date(from.getTime() + DAY);
    const date = from.toISOString().slice(0, 10);
    signupsByDay.push({ date, signups: countSignups(from, to) });

    let logs = 0;
    const uniq = new Set<string>();
    for (const l of byUser.values()) {
      for (const p of l.logs) {
        if (p.at >= from && p.at < to) {
          logs++;
          uniq.add(l.userId);
        }
      }
    }
    logsByDay.push({ date, logs, users: uniq.size });
  }

  const retentionCurve = [0, 1, 3, 7, 14, 30].map((day) => {
    const r = retention(day);
    return { day, pct: r.metric.value, cohort: r.cohort };
  });

  const pct = (n: number, d: number): number | null => (d ? (n / d) * 100 : null);

  return {
    growth: {
      totalUsers: ok(users.length),
      signupsToday: ok(signupsToday, pctChange(signupsToday, countSignups(since(1), today))),
      signups7d: ok(signups7d, pctChange(signups7d, countSignups(since(14), since(7)))),
      signups30d: ok(signups30d, pctChange(signups30d, countSignups(since(60), since(30)))),
      activationRate: ok(pct(activated, users.length)),
    },
    engagement: {
      weeklyLoggingRate: ok(pct(activeAmongEligible, eligibleForWeek.length)),
      activeThisWeek: ok(activeThisWeek.size),
      dau: blocked("users.last_active_at"),
      stickiness: blocked("users.last_active_at"),
      retentionD1: r1.metric,
      retentionD7: r7.metric,
      retentionD30: r30.metric,
      silentChurn: ok(silentChurn),
    },
    outcomes: {
      medianChangeD30: changeAt(30),
      medianChangeD60: changeAt(60),
      medianChangeD90: changeAt(90),
      lostAnyByD30: ok(pct(lostAnyByD30, d30Cohort.length)),
      reachedGoal: ok(pct(reachedGoal, withGoal.length)),
      onPace: ok(pct(onPace, withGoal.length)),
      medianDaysToFirstLog: ok(median(daysToFirstLog)),
    },
    charts: { signupsByDay, logsByDay, retentionCurve },
    cohortSizes: { d1: r1.cohort, d7: r7.cohort, d30: r30.cohort },
    generatedAt: now.toISOString(),
  };
}

// ── Users table ──────────────────────────────────────────────────────────────

export interface UserRow {
  id: string;
  name: string | null;
  email: string;
  createdAt: string;
  onboardingCompleted: boolean;
  /** Last weigh-in — the closest thing to "last active" that this data supports. */
  lastLogAt: string | null;
  totalLogs: number;
  logs7d: number;
  photos: number;
  startLbs: number | null;
  currentLbs: number | null;
  goalLbs: number | null;
  changeLbs: number | null;
}

export async function getUserRows(): Promise<UserRow[]> {
  const db = await getDb();
  const { users, byUser } = await loadAll();
  const weekAgo = new Date(startOfUTCDay(new Date()).getTime() - 7 * DAY);

  const photoCounts = new Map<string, number>();
  const photos = await db
    .collection(COLLECTIONS.photos)
    .aggregate<{ _id: ObjectId | string; n: number }>([
      // `fs.put(..., user_id=…)` in server.py puts user_id at the TOP level of
      // fs.files, not under `metadata` — grouping on metadata silently returns
      // a single null bucket and every photo count reads 0.
      { $group: { _id: "$user_id", n: { $sum: 1 } } },
    ])
    .toArray();
  for (const p of photos) if (p._id) photoCounts.set(String(p._id), p.n);

  return users
    .map((u) => {
      const l = byUser.get(u._id.toString());
      const start = u.start_weight_kg;
      const current = u.current_weight_kg;
      return {
        id: u._id.toString(),
        name: u.name ?? null,
        email: u.email,
        createdAt: u.created_at.toISOString(),
        onboardingCompleted: !!u.onboarding_completed,
        lastLogAt: l?.last.toISOString() ?? null,
        totalLogs: l?.count ?? 0,
        logs7d: l?.logs.filter((p) => p.at >= weekAgo).length ?? 0,
        photos: photoCounts.get(u._id.toString()) ?? 0,
        startLbs: typeof start === "number" ? lbs(start) : null,
        currentLbs: typeof current === "number" ? lbs(current) : null,
        goalLbs: typeof u.goal_weight_kg === "number" ? lbs(u.goal_weight_kg) : null,
        changeLbs:
          typeof start === "number" && typeof current === "number"
            ? lbs(start - current)
            : null,
      };
    })
    .sort((a, b) => (a.createdAt < b.createdAt ? 1 : -1));
}

// ── User detail ──────────────────────────────────────────────────────────────

export interface UserDetail {
  id: string;
  name: string | null;
  email: string;
  createdAt: string;
  onboardingCompleted: boolean;
  profile: { label: string; value: string }[];
  timeline: { date: string; lbs: number }[];
  goalLbs: number | null;
  startLbs: number | null;
  /** One entry per day since signup — drives the logging heatmap. */
  heatmap: { date: string; logged: boolean }[];
  photos: { id: string; date: string }[];
  chatCount: number;
  feedback: { type: string; message: string; createdAt: string }[];
  firstLogAt: string | null;
  lastLogAt: string | null;
}

export async function getUserDetail(id: string): Promise<UserDetail | null> {
  if (!ObjectId.isValid(id)) return null;
  const db = await getDb();
  const oid = new ObjectId(id);

  const user = await db
    .collection<UserDoc>(COLLECTIONS.users)
    .findOne({ _id: oid }, { projection: { password: 0 } });
  if (!user) return null;

  const logs = await db
    .collection<WeightLogDoc>(COLLECTIONS.weightLogs)
    .find({ user_id: oid })
    .sort({ logged_at: 1 })
    .toArray();

  const photoFiles = await db
    .collection(COLLECTIONS.photos)
    .find({ user_id: oid })
    .sort({ uploadDate: 1 })
    .toArray();

  const chatCount = await db
    .collection(COLLECTIONS.chatMessages)
    .countDocuments({ user_id: oid });

  const feedback = await db
    .collection(COLLECTIONS.feedback)
    .find({ user_id: oid })
    .sort({ created_at: -1 })
    .toArray();

  const list = (v?: string[]) => (v?.length ? v.join(", ") : null);
  const profile = (
    [
      ["Gender", user.gender],
      ["Birth date", user.birth_date],
      ["Height", user.height_cm ? `${user.height_cm} cm` : null],
      ["Diet", user.diet],
      ["Weighs in", user.weigh_frequency],
      ["Exercises", user.exercise_frequency],
      ["Goal date", user.goal_date],
      ["Wants to lose weight", user.wants_to_lose_weight],
      ["Quit before", user.quit_before],
      ["Times quit", user.quit_count],
      ["Unhappy with weight", user.unhappy_with_weight],
      ["Unhappy for", user.unhappy_duration],
      ["Wants to accomplish", list(user.accomplishments)],
      ["Barriers", list(user.weight_barriers)],
      ["Health problems", list(user.health_problems)],
      ["If nothing changes", list(user.nothing_changes_feeling)],
    ] as [string, string | null | undefined][]
  )
    .filter(([, v]) => v)
    .map(([label, value]) => ({ label, value: value as string }));

  const loggedDays = new Set(logs.map((l) => l.logged_at.toISOString().slice(0, 10)));
  const heatmap: { date: string; logged: boolean }[] = [];
  const from = startOfUTCDay(user.created_at);
  const days = Math.min(daysBetween(user.created_at, new Date()) + 1, 365);
  for (let i = 0; i < days; i++) {
    const date = new Date(from.getTime() + i * DAY).toISOString().slice(0, 10);
    heatmap.push({ date, logged: loggedDays.has(date) });
  }

  return {
    id,
    name: user.name ?? null,
    email: user.email,
    createdAt: user.created_at.toISOString(),
    onboardingCompleted: !!user.onboarding_completed,
    profile,
    timeline: logs.map((l) => ({
      date: l.logged_at.toISOString().slice(0, 10),
      lbs: lbs(l.weight_kg),
    })),
    goalLbs: typeof user.goal_weight_kg === "number" ? lbs(user.goal_weight_kg) : null,
    startLbs: typeof user.start_weight_kg === "number" ? lbs(user.start_weight_kg) : null,
    heatmap,
    photos: photoFiles.map((f) => ({
      id: String(f._id),
      date: (f.uploadDate as Date)?.toISOString().slice(0, 10) ?? "",
    })),
    chatCount,
    feedback: feedback.map((f) => ({
      type: String(f.type),
      message: String(f.message),
      createdAt: (f.created_at as Date).toISOString(),
    })),
    firstLogAt: logs[0]?.logged_at.toISOString() ?? null,
    lastLogAt: logs[logs.length - 1]?.logged_at.toISOString() ?? null,
  };
}
