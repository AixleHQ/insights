# frozen_string_literal: true

# Hard ceiling on rows in a single events export (AIX-847). Defaults to 25,000, which
# measured at ~12 s / +75 MB on staging-class hardware; override per environment with
# EXPORT_MAX_ROWS (e.g. raise it on a larger production host without a release).
module ExportRowLimit
  DEFAULT = 25_000

  # Blank, non-numeric or non-positive values fall back to DEFAULT so a bad env value can
  # never disable the cap.
  def self.max_rows(raw = ENV["EXPORT_MAX_ROWS"])
    value = Integer(raw.to_s.strip, exception: false)
    value&.positive? ? value : DEFAULT
  end
end
