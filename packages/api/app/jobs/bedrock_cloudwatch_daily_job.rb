# frozen_string_literal: true

class BedrockCloudwatchDailyJob < ApplicationJob
  queue_as :connectors

  def perform
    BedrockCloudwatchSyncJob.enqueue_all
  end
end
