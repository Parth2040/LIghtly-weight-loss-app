import { Badge } from "@/components/ui/badge";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { PageHeading, Shell } from "@/components/shell";
import { ACTIVITY_DEFINITION, GAPS } from "@/lib/schema";

export default function SchemaPage() {
  return (
    <Shell>
      <PageHeading
        title="Data gaps"
        description="Metrics are only as good as the fields behind them. Each gap below names the exact field that would unblock it and who has to write it."
      />

      <Card className="mb-6">
        <CardHeader>
          <CardTitle className="text-sm">How “active” is defined here</CardTitle>
        </CardHeader>
        <CardContent className="text-muted-foreground space-y-2 text-sm">
          <p>{ACTIVITY_DEFINITION}</p>
          <p>
            That is forced by the missing <code>last_active_at</code>, but it is also the
            more honest definition for this product: an app open with no weigh-in is not
            progress. Once app-open tracking lands, keep both — the difference between
            them tells you how many people are looking at their chart while avoiding the
            scale, which is its own retention problem.
          </p>
        </CardContent>
      </Card>

      <Card className="mb-6">
        <CardHeader>
          <CardTitle className="text-sm">Revenue is out of scope</CardTitle>
        </CardHeader>
        <CardContent className="text-muted-foreground space-y-2 text-sm">
          <p>
            No subscription, trial, MRR, churn or country metrics. RevenueCat holds all
            of it and nothing pipes it into Mongo, so the dashboard doesn&apos;t pretend
            to measure it.
          </p>
          <p>
            Wiring it up later needs two pieces, not one: a webhook writing a{" "}
            <code>subscription</code> sub-document onto the user, <strong>and</strong>{" "}
            <code>Purchases.logIn(userID)</code> in the iOS app. Without the second,
            every subscriber is an anonymous <code>$RCAnonymousID:…</code> that can&apos;t
            be matched to an account.
          </p>
        </CardContent>
      </Card>

      <div className="space-y-3">
        {GAPS.map((gap) => (
          <Card key={gap.field}>
            <CardHeader>
              <div className="flex flex-wrap items-center gap-2">
                <CardTitle className="font-mono text-sm">{gap.field}</CardTitle>
                <Badge variant="outline">Blocked</Badge>
                <span className="text-muted-foreground text-xs">
                  written by {gap.owner}
                </span>
              </div>
            </CardHeader>
            <CardContent className="space-y-3">
              <div className="flex flex-wrap gap-1.5">
                {gap.blocks.map((b) => (
                  <Badge key={b} variant="outline" className="font-normal">
                    {b}
                  </Badge>
                ))}
              </div>
              <p className="text-muted-foreground text-sm">{gap.detail}</p>
            </CardContent>
          </Card>
        ))}
      </div>
    </Shell>
  );
}
