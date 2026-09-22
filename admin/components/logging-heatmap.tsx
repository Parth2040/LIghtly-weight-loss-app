import { cn } from "@/lib/utils";

/**
 * One cell per day since signup. The point isn't *that* someone stopped logging
 * — the table already tells you that — it's *when* the gaps started, which is
 * usually the week the product lost them.
 *
 * Binary state, so this is one hue at two steps rather than a categorical
 * palette: filled = logged, recessive surface = didn't.
 */
export function LoggingHeatmap({
  days,
}: {
  days: { date: string; logged: boolean }[];
}) {
  if (!days.length) return null;

  // Columns are weeks, rows are weekdays — the familiar contribution-graph
  // layout, so gaps read as vertical bands.
  const first = new Date(`${days[0].date}T00:00:00Z`);
  const lead = first.getUTCDay();
  const cells: ({ date: string; logged: boolean } | null)[] = [
    ...Array<null>(lead).fill(null),
    ...days,
  ];
  const weeks: (typeof cells)[] = [];
  for (let i = 0; i < cells.length; i += 7) weeks.push(cells.slice(i, i + 7));

  const total = days.filter((d) => d.logged).length;

  return (
    <div className="space-y-2">
      <div className="flex gap-[3px] overflow-x-auto pb-1">
        {weeks.map((week, wi) => (
          <div key={wi} className="flex flex-col gap-[3px]">
            {Array.from({ length: 7 }).map((_, di) => {
              const cell = week[di];
              if (!cell) return <div key={di} className="size-3" />;
              return (
                <div
                  key={di}
                  title={`${cell.date} — ${cell.logged ? "logged" : "no log"}`}
                  className={cn(
                    "size-3 rounded-[3px]",
                    cell.logged ? "bg-emerald-600 dark:bg-emerald-500" : "bg-muted",
                  )}
                />
              );
            })}
          </div>
        ))}
      </div>
      <p className="text-muted-foreground text-xs">
        {total} of {days.length} days logged since signup. Each column is a week; rows are
        Sunday → Saturday.
      </p>
    </div>
  );
}
