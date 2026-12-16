import { EmptyState } from "@/components/ui/empty-state";

// FLOW-60: viewers have no Personal tab and nothing tracked. Team-tab content for viewers
// is the US 10 card; until it lands this explicit empty state is shown instead.
export function ViewerDashboardEmptyState() {
  return (
    <div className="space-y-6">
      <h1 className="type-h2">Dashboard</h1>
      <EmptyState
        title="Nothing to show for a viewer yet"
        description="Viewers have no personal activity to display."
      />
    </div>
  );
}
