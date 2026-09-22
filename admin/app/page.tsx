import Link from "next/link";
import { AlertTriangle } from "lucide-react";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { KpiCard } from "@/components/kpi-card";
import { LoggingChart, RetentionChart, SignupsChart } from "@/components/charts";
import { PageHeading, SectionHeading, Shell } from "@/components/shell";
import { getOverview } from "@/lib/metrics";
import { pingDb } from "@/lib/mongo";

export const dynamic = "force-dynamic";

export default async function OverviewPage() {
  const health = await pingDb();
  if (!health.ok) {
    return (
      <Shell>
        <Alert variant="destructive">
          <AlertTriangle />
          <AlertTitle>Can&apos;t reach MongoDB</AlertTitle>
          <AlertDescription>
            {health.error}
            <br />
            Check <code>MONGODB_URI</code> in <code>.env.local</code>, and that this
            machine&apos;s IP is on the Atlas access list.
          </AlertDescription>
        </Alert>
      </Shell>
    );
  }

  const o = await getOverview();
  const { growth, engagement, outcomes, charts, cohortSizes } = o;
  const smallSample = (growth.totalUsers.value ?? 0) < 30;

  return (
    <Shell>
      <PageHeading
        title="Overview"
        description="Live from MongoDB. Metrics the data can't support are marked rather than shown as zero."
        right={
          <span className="text-muted-foreground text-xs">
            {new Date(o.generatedAt).toLocaleString()}
          </span>
        }
      />

      {smallSample ? (
        <Alert className="mb-6">
          <AlertTriangle />
          <AlertTitle>
            {growth.totalUsers.value} users — too few for rates to mean anything yet
          </AlertTitle>
          <AlertDescription>
            Percentages and medians below are computed correctly but are dominated by
            single users; one person logging moves a rate by double digits. Treat this as
            plumbing that works, not as signal. Sample sizes show as <code>n=</code> on
            every rate.
          </AlertDescription>
        </Alert>
      ) : null}

      {/* ── Row 1 ─────────────────────────────────────────────────────────── */}
      <SectionHeading
        title="Growth"
        note="Signups compare against the immediately preceding window of the same length. Activation = finished onboarding and logged at least one weigh-in."
      />
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-5">
        <KpiCard label="Total users" metric={growth.totalUsers} />
        <KpiCard label="Signups today" metric={growth.signupsToday} />
        <KpiCard label="Signups · 7d" metric={growth.signups7d} />
        <KpiCard label="Signups · 30d" metric={growth.signups30d} />
        <KpiCard
          label="Activation rate"
          metric={growth.activationRate}
          format="pct"
          sample={growth.totalUsers.value ?? undefined}
        />
      </div>

      {/* ── Row 2 ─────────────────────────────────────────────────────────── */}
      <SectionHeading
        title="Engagement"
        note={
          <>
            Active means <strong>logged a weigh-in</strong>, not opened the app — nothing
            records app opens (see{" "}
            <Link href="/schema" className="underline underline-offset-2">
              data gaps
            </Link>
            ). For this product that is arguably the better definition anyway.
          </>
        }
      />
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <KpiCard
          label="Weekly logging rate"
          metric={engagement.weeklyLoggingRate}
          format="pct"
          hint="Of users who have existed ≥7 days"
        />
        <KpiCard label="Logged this week" metric={engagement.activeThisWeek} />
        <KpiCard
          label="Silent churn"
          metric={engagement.silentChurn}
          higherIsBetter={false}
          hint="Logged last week, absent this week"
        />
        <KpiCard
          label="D1 retention"
          metric={engagement.retentionD1}
          format="pct"
          sample={cohortSizes.d1}
        />
        <KpiCard
          label="D7 retention"
          metric={engagement.retentionD7}
          format="pct"
          sample={cohortSizes.d7}
        />
        <KpiCard
          label="D30 retention"
          metric={engagement.retentionD30}
          format="pct"
          sample={cohortSizes.d30}
        />
        <KpiCard label="DAU" metric={engagement.dau} />
        <KpiCard label="Stickiness" metric={engagement.stickiness} format="pct" />
      </div>

      {/* ── Row 3 ─────────────────────────────────────────────────────────── */}
      <SectionHeading
        title="Outcomes"
        note="Weight change vs each user's starting weight, using their log nearest the target day (±7 days); positive means lost. On pace = actual loss rate ≥ the rate needed to hit their goal date."
      />
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <KpiCard label="Median change · D30" metric={outcomes.medianChangeD30} format="lbs" />
        <KpiCard label="Median change · D60" metric={outcomes.medianChangeD60} format="lbs" />
        <KpiCard label="Median change · D90" metric={outcomes.medianChangeD90} format="lbs" />
        <KpiCard label="Lost any by D30" metric={outcomes.lostAnyByD30} format="pct" />
        <KpiCard label="Reached goal" metric={outcomes.reachedGoal} format="pct" />
        <KpiCard label="On pace for goal" metric={outcomes.onPace} format="pct" />
        <KpiCard
          label="Days to first log"
          metric={outcomes.medianDaysToFirstLog}
          format="days"
          higherIsBetter={false}
        />
      </div>

      <Alert className="mt-4">
        <AlertTriangle />
        <AlertTitle>Before these numbers leave this screen</AlertTitle>
        <AlertDescription>
          Outcome figures become weight-loss efficacy claims the moment they appear in an
          ad or on the App Store, and those are held to a strict standard. Keep public
          wording tied to exactly what is measured here — a median over a self-selected,
          self-reported cohort — and have it reviewed by a lawyer. I am not one.
        </AlertDescription>
      </Alert>

      {/* ── Charts ────────────────────────────────────────────────────────── */}
      <SectionHeading title="Trends" />
      <div className="grid gap-3 lg:grid-cols-2">
        <Card>
          <CardHeader>
            <CardTitle className="text-sm">Signups per day · 30d</CardTitle>
          </CardHeader>
          <CardContent>
            <SignupsChart data={charts.signupsByDay} />
          </CardContent>
        </Card>
        <Card>
          <CardHeader>
            <CardTitle className="text-sm">Weigh-ins per day · 30d</CardTitle>
          </CardHeader>
          <CardContent>
            <LoggingChart data={charts.logsByDay} />
          </CardContent>
        </Card>
        <Card className="lg:col-span-2">
          <CardHeader>
            <CardTitle className="text-sm">
              Retention curve — % of each cohort logging on day N
            </CardTitle>
          </CardHeader>
          <CardContent>
            <RetentionChart data={charts.retentionCurve} />
          </CardContent>
        </Card>
      </div>
    </Shell>
  );
}
