require "rails_helper"

RSpec.describe "Admin jobs" do
  before { allow(Rails.env).to receive(:development?).and_return(true) }

  it "lists each application job with parameters and a description" do
    directory = Rails.root.join("app/jobs").to_s
    Rails.autoloaders.main.eager_load_dir(directory)
    app_jobs = ApplicationJob.descendants.filter_map do |job|
      source, = Object.const_source_location(job.name) if job.name
      job.name if source&.start_with?("#{directory}/")
    end

    get admin_jobs_path
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css(".admin-menu details[open] > summary").text).to eq("任务管理")
    expect(page.at_css('.admin-menu a[aria-current="page"]').text).to eq("Job 列表")
    expect(page.css(".admin-table thead th").map(&:text)).to eq(%w[名称 参数说明 功能说明])

    rows = page.css(".admin-table tbody tr")
    expect(rows.map { |row| row.at_css("th").text }).to match_array(app_jobs)
    expect(rows).to all(satisfy { |row| row.css("td").size == 2 && row.css("td").all? { |cell| cell.text.present? } })
    writing_job = rows.find { |row| row.at_css("th").text == "Novels::WritingJob" }
    expect(writing_job.css("td").first.text).to include("NovelWritingTask", "book_name", "默认 5 章", "最多 10 章", "prompt")
  end

  it "uses the existing local-only admin routes" do
    get admin_jobs_path, env: { "REMOTE_ADDR" => "192.0.2.2" }

    expect(response).to have_http_status(:not_found)
  end
end
