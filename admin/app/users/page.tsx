import { PageHeading, Shell } from "@/components/shell";
import { UsersTable } from "@/components/users-table";
import { getUserRows } from "@/lib/metrics";

export const dynamic = "force-dynamic";

export default async function UsersPage() {
  const rows = await getUserRows();
  return (
    <Shell>
      <PageHeading
        title="Users"
        description="Sort by last log or logs in the last 7 days to find who's worth talking to — the people who just went quiet, and the people who are actually succeeding."
        right={<span className="text-muted-foreground text-xs">{rows.length} users</span>}
      />
      <UsersTable rows={rows} />
    </Shell>
  );
}
