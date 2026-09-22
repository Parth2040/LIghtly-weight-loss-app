/**
 * What the app actually writes to Mongo, and what that lets us measure.
 *
 * Verified against the live database, not against the backend source — the
 * deployed backend is built from a different repo, so `server.py` here is not
 * authoritative. Re-verify with `npm run schema:check` after any backend change.
 *
 * Everything a metric needs must exist here. When a metric is impossible, it is
 * listed in GAPS with the exact field that would unblock it, and the dashboard
 * renders it as blocked rather than silently showing a zero — a zero and a
 * "we never wrote this field" look identical on a chart, and only one of them
 * means something.
 */

import { ObjectId } from "mongodb";

// ── Documents as they exist today ────────────────────────────────────────────

export interface UserDoc {
  _id: ObjectId;
  email: string;
  /** Stored in plaintext by the backend. Never selected by this dashboard. */
  password?: string;
  name?: string;
  gender?: string;
  birth_date?: string; // "YYYY-MM-DD"
  height_cm?: number;
  diet?: string;
  weigh_frequency?: string;
  exercise_frequency?: string;
  start_weight_kg?: number;
  current_weight_kg?: number;
  previous_weight_kg?: number;
  goal_weight_kg?: number;
  goal_date?: string; // "YYYY-MM-DD"
  weight_barriers?: string[];
  accomplishments?: string[];
  nothing_changes_feeling?: string[];
  health_problems?: string[];
  quit_before?: string;
  quit_count?: string;
  unhappy_with_weight?: string;
  unhappy_duration?: string;
  wants_to_lose_weight?: string;
  onboarding_completed: boolean;
  is_deleted: boolean;
  deleted_at?: Date | null;
  created_at: Date;
  /** Last write to the doc — signup, a weigh-in, or deletion. NOT app opens. */
  updated_at?: Date;
}

export interface WeightLogDoc {
  _id: ObjectId;
  user_id: ObjectId;
  weight_kg: number;
  image_id?: ObjectId | null;
  logged_at: Date;
  created_at: Date;
}

export interface ChatMessageDoc {
  _id: ObjectId;
  user_id: ObjectId;
  role: "user" | "coach";
  text: string;
  model?: string;
  language?: string;
  created_at: Date;
}

export interface FeedbackDoc {
  _id: ObjectId;
  user_id: ObjectId;
  email: string;
  type: "problem" | "feature";
  message: string;
  app_version?: string | null;
  created_at: Date;
}

export const COLLECTIONS = {
  users: "users",
  weightLogs: "weight_logs",
  chatMessages: "chat_messages",
  feedback: "feedback",
  photos: "fs.files",
} as const;

// ── What we cannot measure, and why ──────────────────────────────────────────

export interface Gap {
  /** The metric(s) this blocks, as you would name them. */
  blocks: string[];
  /** The field that would unblock it. */
  field: string;
  /** Where it would have to be written. */
  owner: "iOS app + backend" | "backend";
  detail: string;
}

export const GAPS: Gap[] = [
  {
    blocks: ["DAU / WAU / MAU", "DAU÷MAU stickiness", "Silent churn by app opens"],
    field: "users.last_active_at",
    owner: "iOS app + backend",
    detail:
      "Nothing records an app open. `updated_at` only moves on signup, a weigh-in, " +
      "or deletion, so it is a write timestamp, not an activity one — using it as " +
      "DAU would just be a slower copy of the logging metrics. Needs a lightweight " +
      "POST on foreground, then `$set: { last_active_at: now }`.",
  },
  {
    blocks: ["Time from signup to activation"],
    field: "users.onboarding_completed_at",
    owner: "backend",
    detail:
      "`onboarding_completed` is a bool with no timestamp. The activation *rate* " +
      "works without it; the time-to-activate distribution does not. In practice " +
      "signup and onboarding completion are the same request, so `created_at` is " +
      "a close stand-in — but that will stop being true if signup ever moves earlier.",
  },
];

/**
 * Revenue is deliberately out of scope. RevenueCat holds every subscription
 * fact and nothing pipes it into Mongo, so there is no trial→paid, MRR, churn,
 * or country here — and no half-built plumbing pretending otherwise. If that
 * changes, the shortest path is a RevenueCat webhook writing a `subscription`
 * sub-document onto the user, plus `Purchases.logIn(userID)` in the app so the
 * events can be matched to an account at all.
 */
export const REVENUE_OUT_OF_SCOPE = true;

/**
 * Activity for this app means "logged a weigh-in", not "opened the app".
 *
 * That is forced by the missing `last_active_at`, but it is also the better
 * definition: an open with no log is not progress, and weekly logging rate is
 * the number the whole product is downstream of. Worth keeping even after
 * `last_active_at` lands — then you can compare the two and see how many opens
 * are people looking at their chart without stepping on the scale.
 */
export const ACTIVITY_DEFINITION =
  "A user is active on a day if they logged a weigh-in that day.";
