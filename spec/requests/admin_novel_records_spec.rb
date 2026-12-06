require "rails_helper"

RSpec.describe "Admin novel records" do
  before { allow(Rails.env).to receive(:development?).and_return(true) }

  let(:author) { Author.create!(name: "佚名") }
  let(:novel) { author.novels.create!(title: "目标小说") }
  let(:other) { author.novels.create!(title: "其他小说") }
  let(:chapter) { novel.chapters.create!(position: 2, title: "井口", display_number: "第二章") }

  it "links to the novel's tabs and limits name searches and detail pages to that novel" do
    character = novel.characters.create!(name: "张三", description: "井边守夜人", first_appearance_chapter: chapter)
    other_character = other.characters.create!(name: "张三", description: "另一本书的人物")
    novel.characters.create!(name: "李四")

    get admin_novels_path
    link = Nokogiri::HTML(response.body).at_css('a[aria-label="小说资料（目标小说）"]')
    get link["href"]
    tabs = Nokogiri::HTML(response.body).css(".admin-novel-tabs a")
    expect(tabs.map(&:text)).to eq(%w[章节 人物 元素 线索])
    expect(tabs.first["aria-current"]).to eq("page")

    get tabs.find { |tab| tab.text == "人物" }["href"], params: { q: "张" }
    html = Nokogiri::HTML(response.body)
    expect(html.css(".admin-novel-tabs a").map(&:text)).to eq(%w[章节 人物 元素 线索])
    expect(html.at_css('.admin-novel-tabs a[aria-current="page"]').text).to eq("人物")
    expect(html.at_css("form.admin-filters label")).to be_nil
    expect(html.at_css('form.admin-filters input[type="search"]')["placeholder"]).to eq("姓名")
    expect(html.at_css('link[rel="stylesheet"]')["href"]).to match(%r{\A/admin\.css\?v=[0-9a-f]{12}\z})
    expect(html.css(".admin-table tbody .admin-record-id").map(&:text)).to eq([ character.id.to_s ])
    get html.at_css(".admin-table .admin-action-button")["href"]
    expect(response.body).to include("井边守夜人", admin_novel_chapter_path(novel, chapter))
    expect(Nokogiri::HTML(response.body).at_css(".admin-novel-tabs")).to be_nil

    get admin_novel_character_path(novel, other_character)
    expect(response).to have_http_status(:not_found)
  end

  it "filters elements by name and type and clues by type and status" do
    element = novel.novel_elements.create!(name: "青灯", kind: "item", properties: { "材质" => "青铜" })
    novel.novel_elements.create!(name: "青山", kind: "location")
    novel.novel_elements.create!(name: "古镜", kind: "item")
    clue = novel.clues.create!(kind: :event, status: :confirmed, title: "青灯点亮", predicate: "点亮")
    novel.clues.create!(kind: :event, status: :unverified, title: "另一事件", predicate: "发生")
    novel.clues.create!(kind: :character_relationship, status: :confirmed, title: "结识", predicate: "结识")

    get admin_novel_elements_path(novel), params: { q: "青", kind: "item" }
    html = Nokogiri::HTML(response.body)
    expect(html.at_css("form.admin-filters label")).to be_nil
    expect(html.at_css('form.admin-filters input[type="search"]')["placeholder"]).to eq("名称")
    expect(html.at_css('select[name="kind"] option[value=""]').text).to eq("全部类型")
    expect(html.css(".admin-table tbody th").map(&:text)).to eq([ "青灯" ])
    expect(html.at_css(".admin-table .admin-action-button")["href"]).to eq(admin_novel_element_path(novel, element))
    get admin_novel_element_path(novel, element)
    expect(response.body).to include("扩展属性", "青铜")
    expect(Nokogiri::HTML(response.body).at_css(".admin-novel-tabs")).to be_nil

    get admin_novel_clues_path(novel), params: { kind: "event", status: "confirmed" }
    html = Nokogiri::HTML(response.body)
    expect(html.at_css("form.admin-filters label")).to be_nil
    expect(html.css('form.admin-filters option[value=""]').map(&:text)).to eq(%w[全部类型 全部状态])
    expect(html.css(".admin-table tbody .admin-record-id").map(&:text)).to eq([ clue.id.to_s ])
    expect(html.at_css(".admin-table .admin-status").text).to eq("已确认")
  end

  it "links a clue's participants and sources to the correct character, element and chapter" do
    character = novel.characters.create!(name: "张三")
    element = novel.novel_elements.create!(name: "青灯", kind: "item")
    clue = novel.clues.create!(kind: :character_element_relationship, status: :confirmed, title: "张三获得青灯",
      predicate: "获得", story_time_label: "十六岁", description: "井边拾得。")
    person = clue.clue_participants.create!(character: character, role: "获得者", age_at_event: 16)
    item = clue.clue_participants.create!(novel_element: element, role: "获得物")
    source = clue.clue_sources.create!(chapter: chapter, kind: :confirmation, locator: "第三段", excerpt: "灯在井边。")

    get admin_novel_clue_path(novel, clue)
    html = Nokogiri::HTML(response.body)
    expect(html.at_css(".admin-novel-tabs")).to be_nil
    expect(html.css(".admin-record-section .admin-record-id").map(&:text)).to eq([ "ID", person.id.to_s, item.id.to_s, "ID", source.id.to_s ])
    expect(html.css(".admin-record-section a").map { |link| link["href"] }).to eq([
      admin_novel_character_path(novel, character), admin_novel_element_path(novel, element), admin_novel_chapter_path(novel, chapter)
    ])
    expect(response.body).to include("获得者", "16 岁", "证实", "第三段", "灯在井边。")

    get admin_novel_character_path(novel, character)
    expect(response.body).to include(admin_novel_clue_path(novel, clue))
    get admin_novel_element_path(novel, element)
    expect(response.body).to include(admin_novel_clue_path(novel, clue))
  end
end
