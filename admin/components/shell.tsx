import Link from "next/link";
import { Activity, Database, LayoutDashboard, Users } from "lucide-react";
import { GAPS } from "@/lib/schema";

const NAV = [
  { href: "/", label: "Overview", icon: LayoutDashboard },
  { href: "/users", label: "Users", icon: Users },
  { href: "/schema", label: "Data gaps", icon: Database },
];

export function Shell({ children }: { children: React.ReactNode }) {
  const blocked = GAPS.length;

  return (
    <div className="mx-auto flex min-h-screen w-full max-w-[1400px] flex-col">
      <header className="flex flex-wrap items-center gap-x-6 gap-y-3 border-b px-6 py-4">
        <Link href="/" className="flex items-center gap-2">
          <Activity className="size-5" />
          <span className="font-semibold tracking-tight">Light Admin</span>
        </Link>
        <nav className="flex items-center gap-1">
          {NAV.map(({ href, label, icon: Icon }) => (
            <Link
              key={href}
              href={href}
              className="text-muted-foreground hover:text-foreground hover:bg-muted inline-flex items-center gap-1.5 rounded-md px-2.5 py-1.5 text-sm transition-colors"
            >
              <Icon className="size-4" aria-hidden />
              {label}
              {href === "/schema" && blocked ? (
                <span className="bg-muted text-muted-foreground ml-1 rounded px-1.5 text-xs tabular-nums">
                  {blocked}
                </span>
              ) : null}
            </Link>
          ))}
        </nav>
      </header>
      <main className="flex-1 px-6 py-6">{children}</main>
    </div>
  );
}

export function PageHeading({
  title,
  description,
  right,
}: {
  title: string;
  description?: string;
  right?: React.ReactNode;
}) {
  return (
    <div className="mb-6 flex flex-wrap items-end justify-between gap-3">
      <div>
        <h1 className="text-xl font-semibold tracking-tight">{title}</h1>
        {description ? (
          <p className="text-muted-foreground mt-1 max-w-2xl text-sm">{description}</p>
        ) : null}
      </div>
      {right}
    </div>
  );
}

export function SectionHeading({
  title,
  note,
}: {
  title: string;
  note?: React.ReactNode;
}) {
  return (
    <div className="mt-8 mb-3 first:mt-0">
      <h2 className="text-sm font-semibold tracking-tight">{title}</h2>
      {note ? <p className="text-muted-foreground mt-0.5 text-xs">{note}</p> : null}
    </div>
  );
}
