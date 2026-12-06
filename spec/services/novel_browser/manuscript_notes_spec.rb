require "rails_helper"

RSpec.describe NovelBrowser::ManuscriptNotes do
  let(:story) { "第一章　井口\n\n他听见井底传来一声回响。" }

  it "removes detached English or Chinese notes and Markdown-formatted word counts from the end" do
    text = "#{story}\n\n**Final note**: The ending was revised.\n\n**（全文约 1,980 字）**"
    expect(described_class.clean(text)).to eq(story)
    expect(described_class.clean("#{story}\n\n### 修改说明：解释了结尾。")).to eq(story)
  end

  it "rejects a marked note in the middle without discarding the text that follows" do
    text = "#{story}\n\n### 修改说明\n\n补上了动作。\n\n他走了出去。"

    expect { described_class.clean(text) }.to raise_error(described_class::Contaminated)
  end

  it "preserves ordinary English dialogue and original newlines" do
    text = "#{story}\r\n\r\n“Final note: open the gate at dawn,” he read.\r\n"

    expect(described_class.clean(text)).to eq(text)
  end
end
