require "rails_helper"

RSpec.describe "Health check" do
  it "returns OK when Rails boots" do
    get "/up"

    expect(response).to have_http_status(:ok)
  end
end
