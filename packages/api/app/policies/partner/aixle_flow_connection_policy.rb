# frozen_string_literal: true

module Partner
  class AixleFlowConnectionPolicy < ApplicationPolicy
    def rotate?
      live_connection?
    end

    def destroy?
      live_connection?
    end

    def projects?
      live_connection?
    end

    def ingest?
      live_connection?
    end

    private

    def live_connection?
      record.aixle_flow? && record.is_active? && record.status != "disconnected"
    end
  end
end
