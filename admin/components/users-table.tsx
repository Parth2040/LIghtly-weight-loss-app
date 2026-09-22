"use client";

import { useMemo, useState } from "react";
import Link from "next/link";
import { ArrowDown, ArrowUp, ChevronsUpDown, Search } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Input } from "@/components/ui/input";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { cn } from "@/lib/utils";
import type { UserRow } from "@/lib/metrics";

type SortKey =
  | "name"
  | "createdAt"
  | "lastLogAt"
  | "totalLogs"
  | "logs7d"
  | "photos"
  | "changeLbs";

interface Column {
  label: string;
  sortKey?: SortKey;
  numeric?: boolean;
}

// "Last log" and "Logs 7d" are the two that matter for finding people worth
// talking to — whoever just went quiet, and whoever is actually succeeding.
const COLUMNS: Column[] = [
  { label: "User", sortKey: "name" },
  { label: "Signed up", sortKey: "createdAt" },
  { label: "Onboarding" },
  { label: "Last log", sortKey: "lastLogAt" },
  { label: "Logs 7d", sortKey: "logs7d", numeric: true },
  { label: "Logs total", sortKey: "totalLogs", numeric: true },
  { label: "Change", sortKey: "changeLbs", numeric: true },
  { label: "Photos", sortKey: "photos", numeric: true },
];

const relative = (iso: string | null): string => {
  if (!iso) return "never";
  const days = Math.floor((Date.now() - new Date(iso).getTime()) / 86_400_000);
  if (days <= 0) return "today";
  if (days === 1) return "yesterday";
  if (days < 30) return `${days}d ago`;
  if (days < 365) return `${Math.floor(days / 30)}mo ago`;
  return `${Math.floor(days / 365)}y ago`;
};

/** Module scope on purpose — a component created during render remounts the
 *  whole header on every pass and drops focus mid-interaction. */
function SortHeader({
  column,
  sort,
  asc,
  onSort,
}: {
  column: Column;
  sort: SortKey;
  asc: boolean;
  onSort: (key: SortKey) => void;
}) {
  const { label, sortKey, numeric } = column;
  const active = sortKey === sort;
  return (
    // aria-sort belongs on the columnheader, not the button inside it.
    <TableHead
      className={numeric ? "text-right" : undefined}
      aria-sort={sortKey && active ? (asc ? "ascending" : "descending") : undefined}
    >
      {sortKey ? (
        <button
          type="button"
          onClick={() => onSort(sortKey)}
          className="hover:text-foreground inline-flex items-center gap-1 transition-colors"
        >
          {label}
          {active ? (
            asc ? (
              <ArrowUp className="size-3" aria-hidden />
            ) : (
              <ArrowDown className="size-3" aria-hidden />
            )
          ) : (
            <ChevronsUpDown className="size-3 opacity-40" aria-hidden />
          )}
        </button>
      ) : (
        label
      )}
    </TableHead>
  );
}

export function UsersTable({ rows }: { rows: UserRow[] }) {
  const [sort, setSort] = useState<SortKey>("createdAt");
  const [asc, setAsc] = useState(false);
  const [query, setQuery] = useState("");

  const sorted = useMemo(() => {
    const q = query.trim().toLowerCase();
    const filtered = q
      ? rows.filter(
          (r) =>
            r.email.toLowerCase().includes(q) || (r.name ?? "").toLowerCase().includes(q),
        )
      : rows;

    // Nulls always sort last regardless of direction — "never logged" is not a
    // small number, and letting it win the top of an ascending sort would bury
    // the people you actually want to see.
    return [...filtered].sort((a, b) => {
      const x = a[sort];
      const y = b[sort];
      if (x == null && y == null) return 0;
      if (x == null) return 1;
      if (y == null) return -1;
      const cmp =
        typeof x === "string" ? x.localeCompare(y as string) : (x as number) - (y as number);
      return asc ? cmp : -cmp;
    });
  }, [rows, sort, asc, query]);

  function toggle(key: SortKey) {
    if (key === sort) {
      setAsc((v) => !v);
    } else {
      setSort(key);
      setAsc(false);
    }
  }

  return (
    <div className="space-y-3">
      <div className="relative max-w-xs">
        <Search
          className="text-muted-foreground pointer-events-none absolute top-1/2 left-2.5 size-4 -translate-y-1/2"
          aria-hidden
        />
        <Input
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          placeholder="Search name or email"
          className="pl-8"
          aria-label="Search users"
        />
      </div>

      <div className="overflow-x-auto rounded-lg border">
        <Table>
          <TableHeader>
            <TableRow>
              {COLUMNS.map((column) => (
                <SortHeader
                  key={column.label}
                  column={column}
                  sort={sort}
                  asc={asc}
                  onSort={toggle}
                />
              ))}
            </TableRow>
          </TableHeader>
          <TableBody>
            {sorted.map((r) => (
              <TableRow key={r.id}>
                <TableCell>
                  <Link href={`/users/${r.id}`} className="group block">
                    <span className="font-medium group-hover:underline">
                      {r.name || "—"}
                    </span>
                    <span className="text-muted-foreground block text-xs">{r.email}</span>
                  </Link>
                </TableCell>
                <TableCell className="text-muted-foreground text-xs whitespace-nowrap">
                  {new Date(r.createdAt).toLocaleDateString()}
                </TableCell>
                <TableCell>
                  {r.onboardingCompleted ? (
                    <Badge variant="secondary">Complete</Badge>
                  ) : (
                    <Badge variant="outline">Incomplete</Badge>
                  )}
                </TableCell>
                <TableCell
                  className={cn(
                    "text-xs whitespace-nowrap",
                    !r.lastLogAt && "text-muted-foreground",
                  )}
                >
                  {relative(r.lastLogAt)}
                </TableCell>
                <TableCell className="text-right tabular-nums">
                  {r.logs7d > 0 ? r.logs7d : <span className="text-muted-foreground">0</span>}
                </TableCell>
                <TableCell className="text-right tabular-nums">{r.totalLogs}</TableCell>
                <TableCell className="text-right tabular-nums">
                  {r.changeLbs == null ? (
                    <span className="text-muted-foreground">—</span>
                  ) : (
                    <span
                      className={cn(
                        r.changeLbs > 0.05 && "text-emerald-700 dark:text-emerald-400",
                        r.changeLbs < -0.05 && "text-amber-700 dark:text-amber-400",
                      )}
                    >
                      {r.changeLbs > 0 ? "−" : r.changeLbs < 0 ? "+" : ""}
                      {Math.abs(r.changeLbs).toFixed(1)}
                    </span>
                  )}
                </TableCell>
                <TableCell className="text-right tabular-nums">{r.photos}</TableCell>
              </TableRow>
            ))}
            {!sorted.length ? (
              <TableRow>
                <TableCell
                  colSpan={COLUMNS.length}
                  className="text-muted-foreground py-8 text-center"
                >
                  No users match “{query}”.
                </TableCell>
              </TableRow>
            ) : null}
          </TableBody>
        </Table>
      </div>
      <p className="text-muted-foreground text-xs">
        “Change” is start weight minus current weight — a green value means weight lost.
      </p>
    </div>
  );
}
