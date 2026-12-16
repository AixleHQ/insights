# frozen_string_literal: true

# Owner-only gate for reading captured prompt/assistant text (event_texts).
#
# The record is the parent ToolEvent — an EventText carries no organization of its
# own; the org is resolved via the event (mirrors ToolEventPolicy#record_organization).
# Post-AIX-201 there is no admin org role, so "admins and owners" collapses to
# owners only. Project owners (PO) may read text for events of owned projects, and project viewers (V)
# for events of the projects they view (PRD US 10 [AMENDED 2026-11-09]); other members are denied
# (the serializer omits the eventText field for them).
class EventTextPolicy < ApplicationPolicy
  def show?
    return true if global_admin? || org_owner?(record_organization)

    # PO/V: prompt text for events of projects the user owns or views. PM own events and
    # events without a project stay hidden (PRD US 10).
    record.is_a?(ToolEvent) && record.project.present? &&
      (project_owner?(record.project) || project_viewer?(record.project))
  end

  private

  def record_organization
    @record_organization ||= if record.is_a?(ToolEvent)
                               record.organization
    else
                               organization
    end
  end
end
