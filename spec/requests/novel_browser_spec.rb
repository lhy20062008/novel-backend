require "rails_helper"
require "tmpdir"

RSpec.describe "Local novel browser" do
  let(:book_name) { "最后一个筑基修士 1.0" }
  let(:book_path) { novel_browser_book_path(book_name) }

  around do |example|
    Dir.mktmpdir do |directory|
      @workspace = Pathname.new(directory)
      example.run
    end
  end

  before do
    root = @workspace.join("novels")
    @drafts = root.join(book_name, "drafts")
    @drafts.mkpath
    @drafts.join("0001_summary.txt").write("status: draft\nupdated: 2026-12-04T17:22:20+08:00\n\n第一章　少一声\n\n<script>example</script>")
    @drafts.join("0003.txt").write("详细正文")
    @drafts.join("0003_short.txt").write("精简文本")
    root.join(book_name, "story-bible.md").write("# 私人设定")
    allow(NovelBrowser::Library).to receive(:new).and_wrap_original { |original| original.call(root: root) }
    allow(Rails.env).to receive(:development?).and_return(true)
  end

  it "lists a Chinese book and sorts the union of the chapter files" do
    get novel_browser_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(book_name)

    get book_path
    expect(response).to have_http_status(:ok)
    expect(response.body.scan(/<span class="chapter-number">([0-9]+)<\/span>/).flatten).to eq(%w[0001 0003])
    expect(response.body).to include("少一声")
  end

  it "defaults to drafts and only treats a chapter as approved when its full text is approved" do
    header = "status: approved\nupdated: 2026-12-04T18:30:00+08:00\n\n"
    @drafts.join("0001_summary.txt").write(header + "第一章　少一声")
    @drafts.join("0003.txt").write(header + "详细正文")

    get book_path
    expect(Nokogiri::HTML(response.body).at_css('nav[aria-label="章节状态"] a[aria-current="page"]').text).to eq("草稿 (1)")
    expect(response.body).to include('class="chapter-number">0001')
    expect(response.body).not_to include('class="chapter-number">0003')

    get book_path, params: { status: "approved" }
    expect(Nokogiri::HTML(response.body).at_css('nav[aria-label="章节状态"] a[aria-current="page"]').text).to eq("已通过审核 (1)")
    expect(response.body).to include('class="chapter-number">0003')
    expect(response.body).not_to include('class="chapter-number">0001')
  end

  it "paginates matching chapters in groups of twenty" do
    header = "status: approved\nupdated: 2026-12-04T18:30:00+08:00\n\n"
    (4..24).each { |number| @drafts.join(format("%04d.txt", number)).write(header + "详细正文") }
    chapter_numbers = -> { response.body.scan(/<span class="chapter-number">([0-9]+)<\/span>/).flatten }

    get book_path, params: { status: "approved" }
    expect(chapter_numbers.call).to eq((4..23).map { |number| format("%04d", number) })
    expect(response.body).to include('rel="next"', "第 1 / 2 页")

    get book_path, params: { status: "approved", page: 2 }
    expect(chapter_numbers.call).to eq(%w[0024])
    expect(response.body).to include('rel="prev"', "第 2 / 2 页")
    expect(response.body).not_to include('rel="next"')

    get novel_browser_chapter_path(book_name, "0024")
    expect(response.body).to include("status=approved", "page=2")
  end

  it "defaults to the summary, escapes manuscript text, and navigates across gaps" do
    get novel_browser_chapter_path(book_name, "0001")
    expect(response).to have_http_status(:ok)
    expect(response.headers.fetch("Cache-Control")).to include("no-store")
    expect(response.body).to include("&lt;script&gt;example&lt;/script&gt;")
    expect(response.body).not_to include("<script>example</script>")
    expect(response.body).to include(novel_browser_chapter_path(book_name, "0003", version: "summary"))
  end

  it "reads each version at request time and shows a missing version without failing" do
    chapter_path = novel_browser_chapter_path(book_name, "0003")
    get chapter_path
    expect(response.body).to include("文件尚未生成")

    get chapter_path, params: { version: "content" }
    expect(response.body).to include("详细正文")
    @drafts.join("0003_short.txt").write("刚刚更新的精简正文")
    get chapter_path, params: { version: "short" }
    expect(response.body).to include("刚刚更新的精简正文")
  end

  it "displays the selected file's status and timestamp outside the manuscript text" do
    chapter_path = novel_browser_chapter_path(book_name, "0001")
    @drafts.join("0001_summary.txt").write("status: draft\nupdated: 2026-12-04T17:22:20+08:00\n\n第一章　少一声\n\n开门。\n　等一等。")
    @drafts.join("0001.txt").write("status: approved\r\nupdated: 2026-12-04T18:30:00+08:00\r\n\r\n已确认的正文")

    get chapter_path
    expect(response.body).to include("草稿", 'datetime="2026-12-04T17:22:20+08:00">2026-12-04 17:22:20</time>', "7 字")
    expect(response.body).not_to include("status: draft", "updated:")

    get chapter_path, params: { version: "content" }
    expect(response.body).to include("已通过审核", 'datetime="2026-12-04T18:30:00+08:00">2026-12-04 18:30:00</time>', "已确认的正文", "6 字")
    expect(response.body).not_to include("status: approved", "updated:")
  end

  it "reads recognized documents and rejects unrecognized names and symlinks" do
    get novel_browser_document_path(book_name, "bible")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("私人设定")

    outside = @workspace.join("outside.txt")
    outside.write("不应展示的内容")
    @drafts.join("0002.txt").make_symlink(outside)
    get novel_browser_chapter_path(book_name, "0002")
    expect(response).to have_http_status(:not_found)
    get novel_browser_document_path(book_name, "outside")
    expect(response).to have_http_status(:not_found)
    get novel_browser_book_path("outside")
    expect(response).to have_http_status(:not_found)
  end

  it "only accepts local development requests" do
    get novel_browser_path, env: { "REMOTE_ADDR" => "192.0.2.9" }
    expect(response).to have_http_status(:not_found)

    allow(Rails.env).to receive(:development?).and_call_original
    get novel_browser_path
    expect(response).to have_http_status(:not_found)
  end
end
