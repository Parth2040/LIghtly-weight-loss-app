import { MongoClient, Db } from "mongodb";

// The dashboard reads the same Atlas database the iOS app writes to. It is
// deliberately read-only everywhere except the RevenueCat webhook, which owns
// the `subscription` sub-document on users — nothing here ever touches a field
// the app owns.
//
// The client is cached on globalThis because Next dev reloads this module on
// every edit, and a fresh MongoClient per reload leaks connections until Atlas
// starts refusing them.

const uri = process.env.MONGODB_URI;
if (!uri) throw new Error("MONGODB_URI is not set — copy .env.example to .env.local");

const dbName = process.env.MONGODB_DB || "db";

declare global {
  var __lightMongo: Promise<MongoClient> | undefined;
}

function connect(): Promise<MongoClient> {
  return new MongoClient(uri!, {
    maxPoolSize: 10,
    serverSelectionTimeoutMS: 8000,
  }).connect();
}

const clientPromise: Promise<MongoClient> =
  process.env.NODE_ENV === "development"
    ? (global.__lightMongo ??= connect())
    : connect();

export async function getDb(): Promise<Db> {
  return (await clientPromise).db(dbName);
}

/** True when the database is reachable — used to render a real error instead of a stack trace. */
export async function pingDb(): Promise<{ ok: boolean; error?: string }> {
  try {
    const db = await getDb();
    await db.command({ ping: 1 });
    return { ok: true };
  } catch (e) {
    return { ok: false, error: e instanceof Error ? e.message : String(e) };
  }
}
