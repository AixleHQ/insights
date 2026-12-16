require "rails_helper"

# The AI gateway was removed in v1; guard against it being re-mounted by accident.
RSpec.describe "Removed AI gateway routes", type: :routing do
  let(:base) { "/api/v1/ai/openrouter/organizations/1" }

  it "does not route gateway endpoints" do
    expect(post: "#{base}/completions").not_to be_routable
    expect(post: "#{base}/chat").not_to be_routable
    expect(get: "#{base}/models").not_to be_routable
  end
end
