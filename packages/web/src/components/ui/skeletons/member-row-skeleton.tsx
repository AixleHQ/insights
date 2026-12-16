import { Skeleton } from "@/components/ui/skeleton";
import { TableCell, TableRow } from "@/components/ui/table";

export function MemberRowSkeleton() {
  return (
    <TableRow className="skeleton-block">
      <TableCell className="p-4">
        <div className="flex items-center gap-3">
          <Skeleton className="size-8 rounded-full" />
          <Skeleton className="h-4 w-28" />
        </div>
      </TableCell>
      <TableCell className="hidden md:table-cell p-4">
        <Skeleton className="h-4 w-40" />
      </TableCell>
      <TableCell className="p-4"><Skeleton className="h-5 w-16" /></TableCell>
      <TableCell className="hidden sm:table-cell p-4"><Skeleton className="h-5 w-20" /></TableCell>
      <TableCell className="hidden md:table-cell p-4"><Skeleton className="h-4 w-20" /></TableCell>
      <TableCell className="hidden sm:table-cell p-4"><Skeleton className="h-4 w-12" /></TableCell>
      <TableCell className="hidden sm:table-cell p-4"><Skeleton className="h-4 w-16" /></TableCell>
      <TableCell className="p-4" />
    </TableRow>
  );
}

export function InvitationRowSkeleton() {
  return (
    <TableRow className="skeleton-block">
      <TableCell className="px-4 py-6"><Skeleton className="h-4 w-64" /></TableCell>
      <TableCell className="px-4 py-6"><Skeleton className="h-5 w-20" /></TableCell>
      <TableCell className="px-4 py-6"><Skeleton className="h-4 w-24" /></TableCell>
      <TableCell className="px-4 py-6" />
    </TableRow>
  );
}
