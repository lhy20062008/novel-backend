require "rails_helper"

RSpec.describe NovelBrowser::LocalCodex do
  subject(:codex) { described_class.new }

  let(:options) { { stage: "整体审核", positions: [ 17, 18 ], material: "两章的摘要", summary_only: true } }
  let(:issue) { { "position" => 17, "target" => "both", "evidence" => "时间线冲突", "feedback" => "统一出发日期。" } }

  it "accepts an unambiguous chapter number string without an extra request" do
    response = { issues: [ issue.merge("position" => "0017", "target" => " both ") ] }
    expect(codex).to receive(:generate).with(a_string_including('"position":17'), label: "审核结果", timeout: 120)
      .once.and_return(response.to_json)

    expect(codex.review(**options)).to eq(17 => [ issue.except("position") ])
  end

  it "retries an incomplete overall review once with the missing field and the same material" do
    expect(codex).to receive(:generate).with(anything, label: "审核结果", timeout: 120)
      .ordered.and_return({ issues: [ issue.except("evidence") ] }.to_json)
    expect(codex).to receive(:generate).with(a_string_including("两章的摘要", "第 1 条审核意见的 evidence 必须是非空文本"),
      label: "审核结果", timeout: 120).ordered.and_return({ issues: [ issue ] }.to_json)

    expect(codex.review(**options)).to eq(17 => [ issue.except("position") ])
  end

  it "reports the specific error from the second response and rejects an out-of-scope chapter" do
    expect(codex).to receive(:generate).with(anything, label: "审核结果", timeout: 120).ordered.and_return("{")
    expect(codex).to receive(:generate).with(a_string_including("本机审核返回了无效的 JSON"), label: "审核结果", timeout: 120)
      .ordered.and_return({ issues: [ issue.merge("position" => "0016") ] }.to_json)

    expect { codex.review(**options) }.to raise_error(described_class::InvalidReview, "第 1 条审核意见的 position 必须是本次允许的整数章号。")
  end

  it "leaves individual chapter reviews at one attempt" do
    expect(codex).to receive(:generate).once.and_return("{")

    expect { codex.review(stage: "逐章正文审核", positions: [ 17 ], material: "本章摘要和正文") }
      .to raise_error(described_class::InvalidReview, "本机审核返回了无效的 JSON。")
  end

  it "rejects a model score with a missing or out-of-range dimension" do
    expect(codex).to receive(:generate).with(anything, label: "评分", timeout: 120)
      .and_return('{"plot":8,"character":11}')

    expect { codex.score_chapter(number: 17, content: "本章正文", context: "前情") }
      .to raise_error(described_class::InvalidOutput, "本地模型未返回有效的章节评分。")
  end
end
