"use client";

import {
  Bar,
  BarChart,
  CartesianGrid,
  Line,
  LineChart,
  ReferenceLine,
  XAxis,
  YAxis,
} from "recharts";
import {
  ChartConfig,
  ChartContainer,
  ChartLegend,
  ChartLegendContent,
  ChartTooltip,
  ChartTooltipContent,
} from "@/components/ui/chart";

// Categorical slots 1 and 2 from the validated palette (blue, orange). Both
// modes pass the lightness, chroma, CVD-separation, normal-vision and contrast
// checks — do not substitute hues without re-running the validator.
const SERIES_1 = { light: "#2a78d6", dark: "#3987e5" };
const SERIES_2 = { light: "#eb6834", dark: "#d95926" };

const axis = {
  tickLine: false,
  axisLine: false,
  tick: { fontSize: 11 },
  className: "fill-muted-foreground",
} as const;

const shortDate = (d: string) =>
  new Date(`${d}T00:00:00Z`).toLocaleDateString(undefined, {
    month: "short",
    day: "numeric",
    timeZone: "UTC",
  });

/** Single series → no legend; the card title names it. */
export function SignupsChart({ data }: { data: { date: string; signups: number }[] }) {
  const config = {
    signups: { label: "Signups", theme: SERIES_1 },
  } satisfies ChartConfig;

  return (
    <ChartContainer config={config} className="h-[200px] w-full">
      <BarChart data={data} margin={{ left: -20, right: 4, top: 4 }}>
        <CartesianGrid vertical={false} className="stroke-border/60" />
        <XAxis dataKey="date" tickFormatter={shortDate} minTickGap={24} {...axis} />
        <YAxis allowDecimals={false} width={40} {...axis} />
        <ChartTooltip
          content={<ChartTooltipContent labelFormatter={(v) => shortDate(String(v))} />}
        />
        <Bar dataKey="signups" fill="var(--color-signups)" radius={[4, 4, 0, 0]} />
      </BarChart>
    </ChartContainer>
  );
}

/** Two series, same unit (counts) — one axis, legend required. */
export function LoggingChart({
  data,
}: {
  data: { date: string; logs: number; users: number }[];
}) {
  const config = {
    logs: { label: "Weigh-ins", theme: SERIES_1 },
    users: { label: "Distinct users", theme: SERIES_2 },
  } satisfies ChartConfig;

  return (
    <ChartContainer config={config} className="h-[200px] w-full">
      <LineChart data={data} margin={{ left: -20, right: 8, top: 4 }}>
        <CartesianGrid vertical={false} className="stroke-border/60" />
        <XAxis dataKey="date" tickFormatter={shortDate} minTickGap={24} {...axis} />
        <YAxis allowDecimals={false} width={40} {...axis} />
        <ChartTooltip
          content={<ChartTooltipContent labelFormatter={(v) => shortDate(String(v))} />}
        />
        <ChartLegend content={<ChartLegendContent />} />
        <Line
          dataKey="logs"
          stroke="var(--color-logs)"
          strokeWidth={2}
          dot={false}
          activeDot={{ r: 4 }}
        />
        <Line
          dataKey="users"
          stroke="var(--color-users)"
          strokeWidth={2}
          dot={false}
          activeDot={{ r: 4 }}
        />
      </LineChart>
    </ChartContainer>
  );
}

export function RetentionChart({
  data,
}: {
  data: { day: number; pct: number | null; cohort: number }[];
}) {
  const config = { pct: { label: "Still logging", theme: SERIES_1 } } satisfies ChartConfig;

  return (
    <ChartContainer config={config} className="h-[200px] w-full">
      <LineChart data={data} margin={{ left: -20, right: 12, top: 4 }}>
        <CartesianGrid vertical={false} className="stroke-border/60" />
        <XAxis
          dataKey="day"
          tickFormatter={(d) => `D${d}`}
          type="number"
          domain={[0, 30]}
          ticks={[0, 1, 3, 7, 14, 30]}
          {...axis}
        />
        <YAxis
          width={44}
          domain={[0, 100]}
          tickFormatter={(v) => `${v}%`}
          {...axis}
        />
        <ChartTooltip
          content={
            <ChartTooltipContent
              labelFormatter={(_, p) => {
                const row = p?.[0]?.payload as { day: number; cohort: number } | undefined;
                return row ? `Day ${row.day} · cohort of ${row.cohort}` : "";
              }}
              formatter={(v) => `${Number(v).toFixed(0)}% still logging`}
            />
          }
        />
        <Line
          dataKey="pct"
          stroke="var(--color-pct)"
          strokeWidth={2}
          dot={{ r: 4 }}
          activeDot={{ r: 6 }}
          connectNulls
        />
      </LineChart>
    </ChartContainer>
  );
}

/** One user's weigh-ins, with the goal as a labelled threshold (not a series). */
export function WeightTimelineChart({
  data,
  goalLbs,
  startLbs,
}: {
  data: { date: string; lbs: number }[];
  goalLbs: number | null;
  startLbs: number | null;
}) {
  const config = { lbs: { label: "Weight", theme: SERIES_1 } } satisfies ChartConfig;
  const values = [
    ...data.map((d) => d.lbs),
    ...(goalLbs ? [goalLbs] : []),
    ...(startLbs ? [startLbs] : []),
  ];
  const lo = Math.floor(Math.min(...values) - 4);
  const hi = Math.ceil(Math.max(...values) + 4);

  return (
    <ChartContainer config={config} className="h-[240px] w-full">
      <LineChart data={data} margin={{ left: -12, right: 44, top: 8 }}>
        <CartesianGrid vertical={false} className="stroke-border/60" />
        <XAxis dataKey="date" tickFormatter={shortDate} minTickGap={28} {...axis} />
        <YAxis
          width={48}
          domain={[lo, hi]}
          tickFormatter={(v) => `${Math.round(v)}`}
          {...axis}
        />
        <ChartTooltip
          content={
            <ChartTooltipContent
              labelFormatter={(v) => shortDate(String(v))}
              formatter={(v) => `${Number(v).toFixed(1)} lbs`}
            />
          }
        />
        {goalLbs ? (
          <ReferenceLine
            y={goalLbs}
            strokeDasharray="4 4"
            className="stroke-muted-foreground"
            label={{
              value: `Goal ${goalLbs.toFixed(0)}`,
              position: "right",
              fontSize: 11,
              className: "fill-muted-foreground",
            }}
          />
        ) : null}
        <Line
          dataKey="lbs"
          stroke="var(--color-lbs)"
          strokeWidth={2}
          dot={{ r: 3 }}
          activeDot={{ r: 6 }}
        />
      </LineChart>
    </ChartContainer>
  );
}
