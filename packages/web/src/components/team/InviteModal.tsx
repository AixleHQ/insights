import { useState } from "react";
import { CircleUser, Link, Plus, X } from "lucide-react";
import { toast } from "sonner";
import { useCreateInvitation } from "@/hooks/useApi";
import { getApiErrorMessage } from "@/lib/api";
import type { MemberRole } from "@/contexts/OrgContext";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogDescription,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";

interface InviteEntry {
  email: string;
  role: MemberRole | "";
}

export interface InviteModalProps {
  orgId: string;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

const ROLE_OPTIONS: { value: MemberRole; label: string; description: string }[] = [
  {
    value: "owner",
    label: "Owner",
    description: "Full control over organization settings and member management",
  },
  {
    value: "member",
    label: "Member",
    description: "View dashboards and contribute to projects",
  },
  {
    value: "viewer",
    label: "Viewer",
    description: "Read-only access to events and dashboards",
  },
];

const EMPTY_ENTRY: InviteEntry = { email: "", role: "" };

function isValidEmail(email: string): boolean {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email);
}

export function InviteModal({ orgId, open, onOpenChange }: InviteModalProps) {
  const [entries, setEntries] = useState<InviteEntry[]>([{ ...EMPTY_ENTRY }]);
  const createInvitation = useCreateInvitation();

  const updateEntry = (index: number, field: keyof InviteEntry, value: string) => {
    setEntries((prev) =>
      prev.map((e, i) => (i === index ? { ...e, [field]: value } : e))
    );
  };

  const addEntry = () =>
    setEntries((prev) => [...prev, { ...EMPTY_ENTRY }]);

  const removeEntry = (index: number) =>
    setEntries((prev) => prev.filter((_, i) => i !== index));

  const resetAndClose = () => {
    setEntries([{ ...EMPTY_ENTRY }]);
    onOpenChange(false);
  };

  const handleOpenChange = (nextOpen: boolean) => {
    if (!nextOpen) resetAndClose();
  };

  const validEntries = entries.filter((e) => isValidEmail(e.email.trim()) && e.role);
  const canSubmit = validEntries.length > 0 && !createInvitation.isPending;

  const handleSubmit = async () => {
    const results = await Promise.allSettled(
      validEntries.map((e) =>
        createInvitation.mutateAsync({
          orgId,
          email: e.email.trim(),
          role: e.role as MemberRole,
        })
      )
    );

    const succeeded: InviteEntry[] = [];
    const failed: { entry: InviteEntry; error: string }[] = [];
    results.forEach((result, i) => {
      if (result.status === "fulfilled") {
        succeeded.push(validEntries[i]);
      } else {
        failed.push({
          entry: validEntries[i],
          error: getApiErrorMessage(result.reason, "Failed to send invite. Please try again."),
        });
      }
    });

    if (succeeded.length === 1) {
      toast.success("Invitation sent", {
        description: `An invite has been sent to ${succeeded[0].email.trim()}.`,
      });
    } else if (succeeded.length > 1) {
      toast.success("Invitations sent", {
        description: `${succeeded.length} invites have been sent.`,
      });
    }
    if (failed.length === 1) {
      toast.error("Invite failed", {
        description: failed[0].error,
      });
    } else if (failed.length > 1) {
      toast.error("Invite failed", {
        description: `${failed.length} invitations failed to send`,
      });
    }

    if (failed.length === 0 && succeeded.length > 0) {
      resetAndClose();
      return;
    }

    if (succeeded.length > 0) {
      const succeededEmails = new Set(
        succeeded.map((e) => e.email.trim().toLowerCase())
      );
      setEntries((prev) => {
        const remaining = prev.filter(
          (e) => !succeededEmails.has(e.email.trim().toLowerCase())
        );
        return remaining.length > 0 ? remaining : [{ ...EMPTY_ENTRY }];
      });
    }
  };

  return (
    <Dialog open={open} onOpenChange={handleOpenChange}>
      <DialogContent className="sm:max-w-[480px]" showCloseButton={false}>
        <div className="flex items-center gap-2 border-b -mx-6 px-6 pb-4">
          <DialogTitle className="flex-1 text-2xl font-bold">Invite Team Members</DialogTitle>
          <Button
            variant="outline"
            size="sm"
            disabled
            className="gap-1.5 shrink-0 opacity-50 cursor-not-allowed"
            title="Coming soon"
          >
            <Link className="size-3.5" />
            Invite Link
          </Button>
          <DialogClose asChild>
            <Button variant="ghost" size="icon" className="size-6 shrink-0 rounded-sm opacity-70 hover:opacity-100">
              <X className="size-4" />
              <span className="sr-only">Close</span>
            </Button>
          </DialogClose>
        </div>

        <DialogDescription>
          Send invitations to join your organization
        </DialogDescription>

        <div className="space-y-4 py-1">
          {entries.map((entry, index) => (
            <div key={index} className="space-y-3">
              {index > 0 && <div className="border-t pt-3" />}
              <div className="space-y-1.5">
                <Label htmlFor={`invite-email-${index}`}>Email Address</Label>
                <div className="relative">
                  <CircleUser className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
                  <Input
                    id={`invite-email-${index}`}
                    type="email"
                    placeholder="colleague@company.com"
                    value={entry.email}
                    onChange={(e) => updateEntry(index, "email", e.target.value)}
                    className="pl-9"
                  />
                </div>
              </div>
              <div className="space-y-1.5">
                <Label htmlFor={`invite-role-${index}`}>Role</Label>
                <Select
                  value={entry.role}
                  onValueChange={(v) => updateEntry(index, "role", v)}
                >
                  <SelectTrigger id={`invite-role-${index}`} className="w-full">
                    <SelectValue placeholder="Select role">
                      {ROLE_OPTIONS.find((o) => o.value === entry.role)?.label}
                    </SelectValue>
                  </SelectTrigger>
                  <SelectContent>
                    {ROLE_OPTIONS.map((opt) => (
                      <SelectItem key={opt.value} value={opt.value} textValue={opt.label}>
                        <div className="flex flex-col">
                          <span className="font-medium">{opt.label}</span>
                          <span className="text-xs text-muted-foreground">
                            {opt.description}
                          </span>
                        </div>
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
              {entries.length > 1 && (
                <Button
                  variant="ghost"
                  size="sm"
                  className="h-auto px-0 text-xs text-muted-foreground hover:text-foreground"
                  onClick={() => removeEntry(index)}
                >
                  <X className="mr-1 size-3" />
                  Remove
                </Button>
              )}
            </div>
          ))}

          <Button
            variant="ghost"
            size="sm"
            className="h-auto px-0 text-sm text-muted-foreground hover:text-foreground"
            onClick={addEntry}
          >
            <Plus className="mr-1 size-4" />
            Add another person
          </Button>
        </div>

        <div className="flex justify-end gap-2 border-t -mx-6 -mb-6 px-6 pt-4 pb-6 bg-muted/40 rounded-b-lg">
          <Button variant="secondary" onClick={resetAndClose}>
            Cancel
          </Button>
          <Button variant="ghost" onClick={handleSubmit} disabled={!canSubmit}>
            {createInvitation.isPending ? "Sending..." : "Send Invite"}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}
