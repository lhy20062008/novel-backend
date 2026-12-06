require "rails_helper"
require "tmpdir"

RSpec.describe Novels::ScheduledWritingJob do
  include ActiveJob::TestHelper

  let(:author) { Author.create!(name: "作者") }

  before do
    allow(ENV).to receive(:fetch).and_call_original
  end

  def configure(*ids)
    allow(ENV).to receive(:fetch).with("NOVEL_SCHEDULED_WRITING_BOOK_IDS", "").and_return(ids.join(","))
  end

  it "continues past busy and missing novels and starts two chapters for each idle novel" do
    pending = Novel.create!(title: "等待中的小说", author: author)
    running = Novel.create!(title: "写作中的小说", author: author)
    pending.novel_writing_tasks.create!(chapter_count: 1, start_position: 1)
    running.novel_writing_tasks.create!(chapter_count: 1, start_position: 1, status: :inprogress)
    idle = Novel.create!(title: "待续小说", author: author)
    finished = Novel.create!(title: "上一批已完成", author: author)
    finished.novel_writing_tasks.create!(chapter_count: 1, start_position: 1, status: :finished)
    missing_outline = Novel.create!(title: "未建大纲", author: author)
    missing_id = Novel.maximum(:id) + 1
    configure("bad", pending.id, " #{idle.id} ", running.id, idle.id, missing_id, missing_outline.id, finished.id)

    Dir.mktmpdir do |directory|
      root = Pathname.new(directory)
      [ idle, finished ].each do |novel|
        book = root.join(novel.title)
        book.mkpath
        book.join("outine.md").write("继续写故事。")
      end
      allow(Novels::Library).to receive(:new).and_wrap_original { |original| original.call(root: root) }

      expect { described_class.perform_now }.to have_enqueued_job(Novels::WritingJob).exactly(2).times
    end

    [ idle, finished ].each do |novel|
      task = novel.novel_writing_tasks.active.sole
      expect(task).to have_attributes(chapter_count: 2, target_positions: [ 1, 2 ])
      expect(Novels::WritingJob).to have_been_enqueued.with(task.id)
    end
    expect(pending.novel_writing_tasks.count).to eq(1)
    expect(running.novel_writing_tasks.count).to eq(1)
    expect(missing_outline.novel_writing_tasks).to be_empty
  end

  it "does not submit tasks when no novel IDs are configured" do
    configure(" ", "")

    expect(NovelWritingTask).not_to receive(:start!)
    expect { described_class.perform_now }.not_to have_enqueued_job(Novels::WritingJob)
  end

  it "is registered with Sidekiq Cron at the start and midpoint of each hour" do
    expect(Sidekiq::Cron::Job).to receive(:load_from_hash!).with(anything, source: "schedule") do |schedule, **|
      entry = schedule.fetch("novel_scheduled_writing")
      expect(entry).to include("class" => described_class.name, "active_job" => true, "queue" => "default")
      cron = Fugit::Cron.parse(entry.fetch("cron"))
      start = Time.utc(2026, 12, 6, 12, 0)
      midpoint = cron.next_time(start)
      expect(midpoint.to_t).to eq(start + 30.minutes)
      expect(cron.next_time(midpoint).to_t).to eq(start + 1.hour)
    end

    Sidekiq::Cron::ScheduleLoader.new.load_schedule
  end

  it "exposes the Cron tab in Sidekiq Web" do
    Rails.application.routes.recognize_path("/up", method: :get)
    expect(Sidekiq::Web.tabs).to include("Cron" => "cron")
  end
end
