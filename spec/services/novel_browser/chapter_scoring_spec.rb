require "rails_helper"

RSpec.describe NovelBrowser::ChapterScoring do
  let(:author) { Author.create!(name: "测试作者") }
  let(:novel) { Novel.create!(title: "测试小说", author: author) }
  let(:codex) { instance_double(NovelBrowser::LocalCodex) }
  let(:dimensions) { { "plot" => 9, "character" => 8, "prose" => 7 } }
  let(:body) { "他循着井绳爬上石阶，推开半掩的门，听见城里的钟声。" }

  before do
    allow(NovelBrowser::LocalCodex).to receive(:new).and_return(codex)
  end

  it "uses the five nearest earlier chapters in chronological order and records a match outside that window" do
    novel.chapters.create!(position: 1, title: "旧井", summary: "最早的摘要", content: "第一章　旧井\n\n#{body}")
    [ 3, 4, 6, 7, 9 ].each do |position|
      novel.chapters.create!(position: position, title: "前情", summary: ("前情 #{position}" unless position == 6))
    end
    chapter = novel.chapters.create!(position: 10, title: "钟声", summary: "本章摘要内容", content: "第十章　钟声\n\n#{body}")
    novel.chapters.create!(position: 11, title: "后续", summary: "后续摘要内容")
    Novel.create!(title: "其他小说", author: author).chapters.create!(position: 8, title: "其他", summary: "其他小说摘要")

    expect(codex).to receive(:score_chapter).with(number: 10, content: chapter.content, context: anything) do |context:, **|
      expect(context.scan(/第 (\d+) 章摘要/).flatten).to eq(%w[3 4 6 7 9])
      expect(context).to include("第 6 章摘要\n暂无摘要")
      expect(context).not_to include("最早的摘要", "后续摘要内容", "其他小说摘要", "本章摘要内容")
      dimensions
    end

    expect(described_class.call(chapter_id: chapter.id)).to eq(3.0)
    expect(chapter.reload.score).to eq(3.0)
    expect(JSON.parse(chapter.score_result)).to eq(
      "dimensions" => dimensions, "base_score" => 8.1,
      "overlap" => { "chapter_position" => 1, "ratio" => 1.0, "exact" => true },
      "deduction" => 5.1, "final_score" => 3.0
    )
  end

  it "discards the score if the manuscript changes during inference" do
    chapter = novel.chapters.create!(position: 1, title: "钟声", content: body, score: 7.0, score_result: '{"final_score":7.0}')
    expect(codex).to receive(:score_chapter) do
      Chapter.find(chapter.id).update!(content: "他沿另一条路回了城。", score: nil, score_result: nil)
      dimensions
    end

    expect { described_class.call(chapter_id: chapter.id) }.to raise_error(NovelBrowser::LocalCodex::Error, /稿|改动/)
    expect(chapter.reload).to have_attributes(score: nil, score_result: nil)
  end
end
