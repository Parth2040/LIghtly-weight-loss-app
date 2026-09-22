import Link from "next/link";
import { ArrowDown, ArrowUp, Lock, Minus } from "lucide-react";
import { Card, CardContent } from "@/components/ui/card";
import { cn } from "@/lib/utils";
import type { Metric } from "@/lib/metrics";

export type Format = "int" | "pct" | "lbs" | "days";

function formatValue(value: number, format: Format): string {
  switch (format) {
    case "pct":
      return `${value.toFixed(value < 10 ? 1 : 0)}%`;
    case "lbs":
      return `${value > 0 ? "" : value < 0 ? "+" : ""}${Math.abs(value).toFixed(1)} lbs`;
    case "days":
      return value === 1 ? "1 day" : `${value % 1 ? value.toFixed(1) : value} days`;
    default:
      return value.toLocaleString();
  }
}

/**
 * Three fixed rows: label, value, one line of context.
 *
 * The context row is always rendered, even when empty, so every card in a row
 * is exactly the same height without `h-full` stretching them to match whichever
 * one happens to carry the longest hint. That was the old behaviour and it left
 * most cards two-thirds empty.
 *
 * The hint is one truncated line with the full text on hover — a wrapping
 * explanation inside a metric tile is what inflated the row in the first place.
 */
export function KpiCard({
  label,
  metric,
  format = "int",
  hint,
  /** Denominator behind a percentage — a rate over 3 users is not a rate. */
  sample,
  higherIsBetter = true,
}: {
  label: string;
  metric: Metric;
  format?: Format;
  hint?: string;
  sample?: number;
  higherIsBetter?: boolean;
}) {
  const blocked = !!metric.blockedBy;
  const empty = metric.value === null && !blocked;

  return (
    <Card
      // A blocked metric should recede, not shout. The dashed ring read as a
      // highlight and pulled the eye straight to the cards that don't work.
      className={cn("min-w-0 gap-0 py-3", blocked && "bg-card/40 ring-foreground/5")}
      title={hint}
    >
      <CardContent className="min-w-0 px-3">
        <div className="text-muted-foreground truncate text-xs font-medium">
          {blocked ? (
            <span className="inline-flex items-center gap-1">
              <Lock className="size-3 shrink-0" aria-hidden />
              {label}
            </span>
          ) : (
            label
          )}
        </div>

        <div
          className={cn(
            "mt-0.5 truncate text-2xl leading-8 font-semibold tabular-nums",
            (blocked || empty) && "text-muted-foreground/60",
          )}
        >
          {blocked || empty ? "—" : formatValue(metric.value as number, format)}
        </div>

        {/* Always present, fixed height: keeps every card the same size. */}
        <div className="text-muted-foreground flex h-4 min-w-0 items-center gap-2 text-xs">
          {blocked ? (
            <Link
              href="/schema"
              className="hover:text-foreground truncate underline underline-offset-2"
            >
              needs {metric.blockedBy}
            </Link>
          ) : (
            <>
              {metric.delta !== undefined && metric.delta !== null ? (
                <Delta value={metric.delta} higherIsBetter={higherIsBetter} />
              ) : null}
              {sample !== undefined ? (
                <span className="shrink-0 tabular-nums">n={sample}</span>
              ) : null}
              {hint && metric.delta == null && sample === undefined ? (
                <span className="truncate">{hint}</span>
              ) : null}
            </>
          )}
        </div>
      </CardContent>
    </Card>
  );
}

function Delta({ value, higherIsBetter }: { value: number; higherIsBetter: boolean }) {
  const flat = Math.abs(value) < 0.5;
  const good = higherIsBetter ? value > 0 : value < 0;
  const Icon = flat ? Minus : value > 0 ? ArrowUp : ArrowDown;
  return (
    <span
      className={cn(
        "inline-flex shrink-0 items-center gap-0.5 font-medium tabular-nums",
        flat
          ? "text-muted-foreground"
          : good
            ? "text-emerald-700 dark:text-emerald-400"
            : "text-amber-700 dark:text-amber-400",
      )}
    >
      <Icon className="size-3" aria-hidden />
      {Math.abs(value).toFixed(0)}%
    </span>
  );
}
