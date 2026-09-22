#!/usr/bin/env node
/**
 * Guards against backend schema drift.
 *
 * The dashboard reads fields the iOS app and Flask backend write, and neither
 * knows this project exists — a rename there turns a metric here into a silent
 * zero, which is worse than an error. Run this after any backend change:
 *
 *     npm run schema:check
 *
 * Exits non-zero if a field the metrics depend on has gone missing.
 */
import { MongoClient } from "mongodb";
import { readFileSync } from "node:fs";

const env = Object.fromEntries(
  readFileSync(new URL("../.env.local", import.meta.url), "utf8")
    .split("\n")
    .filter((l) => l.includes("=") && !l.trim().startsWith("#"))
    .map((l) => [l.slice(0, l.indexOf("=")).trim(), l.slice(l.indexOf("=") + 1).trim()]),
);

// field -> whether every document must have it
const EXPECTED = {
  users: {
    required: ["email", "created_at", "onboarding_completed", "is_deleted"],
    optional: ["name", "start_weight_kg", "current_weight_kg", "goal_weight_kg", "goal_date"],
  },
  weight_logs: { required: ["user_id", "weight_kg", "logged_at"], optional: ["image_id"] },
  chat_messages: { required: ["user_id", "role", "created_at"], optional: [] },
  feedback: { required: ["user_id", "type", "created_at"], optional: [] },
};

const client = await new MongoClient(env.MONGODB_URI, {
  serverSelectionTimeoutMS: 8000,
}).connect();
const db = client.db(env.MONGODB_DB || "db");

let failed = false;
for (const [name, { required, optional }] of Object.entries(EXPECTED)) {
  const total = await db.collection(name).countDocuments();
  if (total === 0) {
    console.log(`~ ${name}: empty, skipped`);
    continue;
  }
  for (const field of required) {
    const n = await db.collection(name).countDocuments({ [field]: { $exists: true } });
    if (n < total) {
      console.error(`✗ ${name}.${field}: present on ${n}/${total} docs (required)`);
      failed = true;
    } else {
      console.log(`✓ ${name}.${field}`);
    }
  }
  for (const field of optional) {
    const n = await db.collection(name).countDocuments({ [field]: { $exists: true } });
    if (n === 0) {
      console.warn(`! ${name}.${field}: absent everywhere — metrics using it will be empty`);
    }
  }
}

// Report on the gap too, so "did anyone add this yet?" is one command.
for (const [label, filter] of [
  ["users.last_active_at", { last_active_at: { $exists: true } }],
]) {
  const n = await db.collection("users").countDocuments(filter);
  console.log(`${n > 0 ? "✓" : "·"} ${label}: ${n} users`);
}

await client.close();
process.exit(failed ? 1 : 0);
