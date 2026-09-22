import { NextResponse } from "next/server";
import { GridFSBucket, ObjectId } from "mongodb";
import { getDb } from "@/lib/mongo";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/**
 * Streams a progress photo out of GridFS.
 *
 * These are pictures of people's bodies, so: this route is NOT in the proxy's
 * public list — a valid admin session is required — and the response is marked
 * private/no-store so it never lands in a shared cache.
 */
export async function GET(_req: Request, { params }: RouteContext<"/api/photo/[id]">) {
  const { id } = await params;
  if (!ObjectId.isValid(id)) {
    return NextResponse.json({ error: "bad id" }, { status: 400 });
  }

  const db = await getDb();
  const bucket = new GridFSBucket(db);
  const oid = new ObjectId(id);

  const file = await db.collection("fs.files").findOne({ _id: oid });
  if (!file) return NextResponse.json({ error: "not found" }, { status: 404 });

  const stream = bucket.openDownloadStream(oid) as unknown as AsyncIterable<Uint8Array>;
  const body = new ReadableStream<Uint8Array>({
    async start(controller) {
      try {
        for await (const chunk of stream) controller.enqueue(chunk);
        controller.close();
      } catch (e) {
        controller.error(e);
      }
    },
  });

  return new NextResponse(body, {
    headers: {
      "Content-Type": (file.contentType as string) || "image/jpeg",
      "Cache-Control": "private, no-store",
    },
  });
}
