require "rails_helper"

RSpec.describe "Admin novels" do
  before { allow(Rails.env).to receive(:development?).and_return(true) }

  it "opens the novels list from the admin entry and highlights its menu" do
    get "/admin"
    expect(response).to redirect_to(admin_novels_path)

    follow_redirect!
    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    expect(html.at_css(".admin-menu details[open] > summary").text).to eq("小说管理")
    expect(html.at_css('.admin-menu a[aria-current="page"]').text).to eq("小说列表")
    expect(html.at_css(".admin-empty").text).to eq("数据库中暂无小说。")
  end

  it "shows database novels by most recently updated with Chinese statuses and 20 novels per page" do
    author = Author.create!(name: "佚名")
    oldest = 5.days.ago
    21.times do |index|
      author.novels.create!(title: "小说 #{index + 1}", updated_at: oldest + index.hours,
        serialization_status: :completed, publication_status: :published)
    end

    get admin_novels_path
    html = Nokogiri::HTML(response.body)
    rows = html.css(".admin-table tbody tr")
    expect(rows.map { |row| row.at_css("th").text }).to eq(21.downto(2).map { |number| "小说 #{number}" })
    expect(html.at_css(".admin-table thead th:first-child").text).to eq("ID")
    expect(rows.first.at_css("td.admin-record-id").text).to eq(author.novels.find_by!(title: "小说 21").id.to_s)
    expect(rows.first.css("td:not(.admin-record-id)").first(3).map(&:text)).to eq(%w[佚名 已完结 已发布])
    expect(rows.first.at_css("time")["datetime"]).to be_present

    get html.at_css('.admin-pagination a[rel="next"]')["href"]
    html = Nokogiri::HTML(response.body)
    expect(html.css(".admin-table tbody th").map(&:text)).to eq([ "小说 1" ])
    expect(html.at_css('.admin-menu a[aria-current="page"]').text).to eq("小说列表")
    expect(html.at_css('.admin-pagination a[rel="prev"]')["href"]).to eq(admin_novels_path(page: 1))
  end

  it "keeps the admin routes local" do
    get admin_novels_path, env: { "REMOTE_ADDR" => "192.0.2.2" }

    expect(response).to have_http_status(:not_found)
  end

  it "opens the selected novel's chapters by default and paginates by descending chapter number" do
    author = Author.create!(name: "佚名")
    novel = author.novels.create!(title: "目标小说")
    other = author.novels.create!(title: "其他小说")
    other.chapters.create!(position: 22, title: "其他小说的章节")
    20.times { |index| novel.chapters.create!(position: index + 1, title: "第 #{index + 1} 章") }
    newest = novel.chapters.create!(position: 21, display_number: "第二十一章", title: "最新章", status: :published,
      content: "正文", published_at: Time.current, score: 7.4)

    get admin_novels_path
    html = Nokogiri::HTML(response.body)
    expect(html.css(".admin-table a.admin-action-button").map(&:text)).to eq(%w[小说资料 小说资料])
    entry = html.at_css('a[aria-label="小说资料（目标小说）"]')
    expect(entry["href"]).to eq(admin_novel_chapters_path(novel))
    get entry["href"]

    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    expect(html.at_css('.admin-novel-tabs a[aria-current="page"]').text).to eq("章节")
    expect(html.at_css(".admin-breadcrumb").text).to include("目标小说")
    expect(html.at_css('.admin-breadcrumb li[aria-current="page"] h1').text).to eq("章节列表")
    expect(html.at_css(".admin-menu details[open] a.is-active").text).to eq("小说列表")
    rows = html.css(".admin-table tbody tr")
    expect(rows.map { |row| row.at_css("th").text }).to eq([ "最新章" ] + 20.downto(2).map { |number| "第 #{number} 章" })
    expect(html.at_css(".admin-table thead th:first-child").text).to eq("ID")
    expect(rows.first.at_css("td.admin-record-id").text).to eq(newest.id.to_s)
    expect(rows.first.at_css(".admin-chapter-score").text).to eq("7.4")
    expect(rows.last.at_css(".admin-chapter-score").text).to eq("—")
    expect(rows.first.css("td:not(.admin-record-id)").first(2).map(&:text)).to eq(%w[0021 已发布])
    expect(rows.last.css("td:not(.admin-record-id)").first(2).map(&:text)).to eq(%w[0002 未发布])

    get html.at_css('.admin-pagination a[rel="next"]')["href"]
    expect(Nokogiri::HTML(response.body).css(".admin-table tbody th").map(&:text)).to eq([ "第 1 章" ])
  end

  it "shows a useful empty state for a novel that has no chapters" do
    author = Author.create!(name: "佚名")
    novel = author.novels.create!(title: "空小说")

    get admin_novel_chapters_path(novel)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("这本小说暂无已入库章节。")
  end

  it "opens chapter details and copies the selected version from each tab" do
    author = Author.create!(name: "佚名")
    novel = author.novels.create!(title: "目标小说")
    chapter = novel.chapters.create!(position: 1, display_number: "第一章", title: "井口", content: "**第一章　井口**\n\n正文第一行\n正文第二行",
      summary: "摘要　正文", content_short: "精简")

    get admin_novel_chapters_path(novel)
    row = Nokogiri::HTML(response.body).at_css(".admin-table tbody tr")
    expect(row.at_css("th a")).to be_nil
    link = row.at_css("td:last-child a")
    expect(link.text).to eq("详情")
    path = admin_novel_chapter_path(novel, chapter)
    expect(link["href"]).to eq(path)

    get path
    html = Nokogiri::HTML(response.body)
    expect(html.at_css('.admin-breadcrumb li[aria-current="page"] h1').text).to eq("井口")
    expect(html.at_css(".admin-chapter-number").text).to eq("第 0001 章")
    expect(html.css(".admin-breadcrumb a").map(&:text)).to eq(%w[小说列表 章节列表])
    expect(html.at_css(".admin-novel-tabs")).to be_nil
    tabs = html.css('nav[aria-label="章节版本"] a')
    expect(tabs.map(&:text)).to eq(%w[正文 摘要 精简正文])
    expect(tabs.first["aria-current"]).to eq("page")

    tabs.zip([ chapter.content, chapter.summary, chapter.content_short ], %w[10 4 2]).each do |tab, expected, count|
      get tab["href"]
      html = Nokogiri::HTML(response.body)
      expect(html.at_css('nav[aria-label="章节版本"] a[aria-current="page"]').text).to eq(tab.text)
      expect(html.at_css(".admin-word-count").text).to eq("#{count} 字")
      button = html.at_css("[data-copy-target]")
      expect(button.text).to eq("复制#{tab.text}")
      expect(html.at_css("##{button['data-copy-target']}").text).to eq(expected)
      expect(html.at_css('script[src="/novel-browser-copy.js"]')).to be_present
    end
  end

  it "shows an empty version and keeps chapters scoped to their novel" do
    author = Author.create!(name: "佚名")
    novel = author.novels.create!(title: "目标小说")
    other = author.novels.create!(title: "其他小说")
    chapter = novel.chapters.create!(position: 1, title: "井口", content: "正文")

    get admin_novel_chapter_path(novel, chapter, version: "short")
    expect(response.body).to include("暂无精简正文。")
    expect(Nokogiri::HTML(response.body).at_css(".admin-word-count").text).to eq("0 字")
    expect(Nokogiri::HTML(response.body).at_css("[data-copy-target]")).to be_nil

    get admin_novel_chapter_path(other, chapter)
    expect(response).to have_http_status(:not_found)
  end

  it "publishes a chapter from its row and keeps its first publication time" do
    author = Author.create!(name: "佚名")
    novel = author.novels.create!(title: "目标小说")
    chapter = novel.chapters.create!(position: 1, title: "井口", content: "正文")

    get admin_novel_chapters_path(novel)
    html = Nokogiri::HTML(response.body)
    expect(html.css(".admin-table thead th").map(&:text)).to include("发布时间")
    expect(html.at_css(".admin-table tbody td:nth-child(5)").text.strip).to eq("—")
    actions = html.at_css(".admin-row-actions")
    expect(actions.css(".admin-action-button").map(&:text)).to eq(%w[详情 发布])
    form = actions.at_css("form")
    path = publish_admin_novel_chapter_path(novel, chapter)
    expect(form["action"]).to eq(path)
    expect(form["method"]).to eq("post")
    expect(form.at_css('input[name="_method"]')).to be_nil
    expect(form.at_css("button").text).to eq("发布")
    token = form.at_css('input[name="authenticity_token"]')["value"]

    post form["action"], params: { authenticity_token: token }
    expect(response).to have_http_status(:see_other)
    expect(chapter.reload).to be_published
    published_at = chapter.published_at
    expect(published_at).to be_present

    follow_redirect!
    html = Nokogiri::HTML(response.body)
    expect(html.at_css(".admin-status").text).to eq("已发布")
    expect(html.at_css(".admin-table tbody td:nth-child(5) time").text).to eq(published_at.to_time.getlocal.strftime("%Y-%m-%d %H:%M:%S"))
    expect(html.at_css("button.admin-action-button")).to be_nil

    post path, params: { authenticity_token: token }
    expect(response).to have_http_status(:see_other)
    expect(chapter.reload.published_at).to eq(published_at)
  end

  it "keeps a chapter unpublished when it has no body" do
    author = Author.create!(name: "佚名")
    novel = author.novels.create!(title: "目标小说")
    chapter = novel.chapters.create!(position: 1, title: "井口")
    get admin_novel_chapters_path(novel)
    token = Nokogiri::HTML(response.body).at_css('.admin-row-actions input[name="authenticity_token"]')["value"]

    post publish_admin_novel_chapter_path(novel, chapter), params: { authenticity_token: token }

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include("《井口》暂无正文，无法发布。")
    expect(chapter.reload).to be_unpublished
    expect(chapter.published_at).to be_nil
  end
end
