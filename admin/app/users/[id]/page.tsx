import { notFound } from "next/navigation";
import Link from "next/link";
import Image from "next/image";
import { ArrowLeft } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Separator } from "@/components/ui/separator";
import { WeightTimelineChart } from "@/components/charts";
import { LoggingHeatmap } from "@/components/logging-heatmap";
import { Shell } from "@/components/shell";
import { getUserDetail } from "@/lib/metrics";

export const dynamic = "force-dynamic";

export default async function UserDetailPage({ params }: PageProps<"/users/[id]">) {
  const { id } = await params;
  const u = await getUserDetail(id);
  if (!u) notFound();

  const change =
    u.startLbs != null && u.timeline.length
      ? u.startLbs - u.timeline[u.timeline.length - 1].lbs
      : null;

  return (
    <Shell>
      <Link
        href="/users"
        className="text-muted-foreground hover:text-foreground mb-4 inline-flex items-center gap-1.5 text-sm"
      >
        <ArrowLeft className="size-4" aria-hidden />
        All users
      </Link>

      <div className="mb-6 flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 className="text-xl font-semibold tracking-tight">{u.name || "Unnamed"}</h1>
          <p className="text-muted-foreground text-sm">{u.email}</p>
          <div className="mt-2 flex flex-wrap items-center gap-2">
            <Badge variant={u.onboardingCompleted ? "secondary" : "outline"}>
              {u.onboardingCompleted ? "Onboarded" : "Onboarding incomplete"}
            </Badge>
          </div>
        </div>
        <dl className="text-sm">
          <Stat label="Signed up" value={new Date(u.createdAt).toLocaleDateString()} />
          <Stat
            label="First log"
            value={u.firstLogAt ? new Date(u.firstLogAt).toLocaleDateString() : "never"}
          />
          <Stat
            label="Last log"
            value={u.lastLogAt ? new Date(u.lastLogAt).toLocaleDateString() : "never"}
          />
          <Stat
            label="Change"
            value={
              change == null
                ? "—"
                : `${change > 0 ? "−" : "+"}${Math.abs(change).toFixed(1)} lbs`
            }
          />
        </dl>
      </div>

      <div className="grid gap-4 lg:grid-cols-3">
        <Card className="lg:col-span-2">
          <CardHeader>
            <CardTitle className="text-sm">Weight over time</CardTitle>
          </CardHeader>
          <CardContent>
            {u.timeline.length ? (
              <WeightTimelineChart
                data={u.timeline}
                goalLbs={u.goalLbs}
                startLbs={u.startLbs}
              />
            ) : (
              <p className="text-muted-foreground py-12 text-center text-sm">
                No weigh-ins recorded.
              </p>
            )}
          </CardContent>
        </Card>

        <Card>
          <CardHeader>
            <CardTitle className="text-sm">Onboarding answers</CardTitle>
          </CardHeader>
          <CardContent>
            {u.profile.length ? (
              <dl className="space-y-2 text-sm">
                {u.profile.map((p) => (
                  <div key={p.label}>
                    <dt className="text-muted-foreground text-xs">{p.label}</dt>
                    <dd>{p.value}</dd>
                  </div>
                ))}
              </dl>
            ) : (
              <p className="text-muted-foreground text-sm">No profile recorded.</p>
            )}
          </CardContent>
        </Card>

        <Card className="lg:col-span-3">
          <CardHeader>
            <CardTitle className="text-sm">Logging consistency</CardTitle>
          </CardHeader>
          <CardContent>
            <LoggingHeatmap days={u.heatmap} />
          </CardContent>
        </Card>

        <Card className="lg:col-span-2">
          <CardHeader>
            <CardTitle className="text-sm">
              Progress photos{u.photos.length ? ` · ${u.photos.length}` : ""}
            </CardTitle>
          </CardHeader>
          <CardContent>
            {u.photos.length ? (
              <div className="grid grid-cols-3 gap-3 sm:grid-cols-5">
                {u.photos.map((p) => (
                  <figure key={p.id} className="space-y-1">
                    <Image
                      src={`/api/photo/${p.id}`}
                      alt=""
                      width={160}
                      height={213}
                      unoptimized
                      className="bg-muted aspect-[3/4] w-full rounded-md object-cover"
                    />
                    <figcaption className="text-muted-foreground text-xs">
                      {p.date}
                    </figcaption>
                  </figure>
                ))}
              </div>
            ) : (
              <p className="text-muted-foreground text-sm">No progress photos.</p>
            )}
          </CardContent>
        </Card>

        <Card>
          <CardHeader>
            <CardTitle className="text-sm">Activity</CardTitle>
          </CardHeader>
          <CardContent className="space-y-3 text-sm">
            <div className="flex justify-between">
              <span className="text-muted-foreground">Coach messages</span>
              <span className="tabular-nums">{u.chatCount}</span>
            </div>
            <div className="flex justify-between">
              <span className="text-muted-foreground">Weigh-ins</span>
              <span className="tabular-nums">{u.timeline.length}</span>
            </div>
            {u.feedback.length ? (
              <>
                <Separator />
                <div className="space-y-2">
                  <div className="text-muted-foreground text-xs">Feedback</div>
                  {u.feedback.map((f, i) => (
                    <div key={i} className="text-xs">
                      <Badge variant="outline" className="mb-1 capitalize">
                        {f.type}
                      </Badge>
                      <p className="text-muted-foreground">{f.message}</p>
                    </div>
                  ))}
                </div>
              </>
            ) : null}
          </CardContent>
        </Card>
      </div>
    </Shell>
  );
}

function Stat({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex justify-between gap-6">
      <dt className="text-muted-foreground">{label}</dt>
      <dd className="tabular-nums">{value}</dd>
    </div>
  );
}
