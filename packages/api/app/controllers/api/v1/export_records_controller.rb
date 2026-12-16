# frozen_string_literal: true

module Api
  module V1
    class ExportRecordsController < BaseController
      before_action :require_organization!

      # GET /api/v1/organizations/:organization_id/export_records
      def index
        authorize! current_organization, to: :index?, with: ExportRecordPolicy
        records = current_organization.export_records
                                      .includes(:created_by, file_attachment: :blob)
                                      .recent_first
        render_collection(records, ExportRecordSerializer)
      end

      # POST /api/v1/organizations/:organization_id/export_records
      def create
        authorize! current_organization, to: :create?, with: ExportRecordPolicy

        date_range = params.dig(:export_record, :date_range).presence
        if date_range && !ExportRecord::DATE_RANGES.key?(date_range)
          render json: { error: "Unprocessable Entity",
                         errors: { date_range: [ "is not a valid range" ] } },
                 status: :unprocessable_content
          return
        end

        record = current_organization.export_records.new(
          export_params.merge(created_by: current_user)
        )

        unless record.valid?
          render json: { error: "Unprocessable Entity",
                         errors: format_validation_errors(record.errors) },
                 status: :unprocessable_content
          return
        end

        record.save!
        # date_range is not persisted; resolve it to a `from` timestamp handed to the job now.
        from = ExportRecord.date_range_from(date_range)&.iso8601
        GenerateExportJob.perform_async(record.id, from)

        render json: { data: ExportRecordSerializer.new(record).serializable_hash },
               status: :accepted
      end

      private

      def export_params
        params.require(:export_record).permit(:report_type, :format)
      end
    end
  end
end
