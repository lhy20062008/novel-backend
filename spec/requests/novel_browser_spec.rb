require "rails_helper"
require "tmpdir"

RSpec.describe "Local novel browser" do
  let(:book_name) { "最后一个筑基修士 1.0" }
  let(:book_path) { novel_browser_book_path(book_name) }
  let(:first_chapter_path) { novel_browser_chapter_path(book_name, "0001") }
  let(:summary_approval_path) { novel_browser_manuscript_approval_path(book_name, "0001", "summary") }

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

  describe "manuscript approval" do
    let(:summary) { @drafts.join("0001_summary.txt") }
    let(:approval_fields) { approval_fields_for(first_chapter_path) }

    def approval_fields_for(path)
      get path
      form = Nokogiri::HTML(response.body).at_css("form.manuscript-approval")
      expect(form["method"]).to eq("post")
      expect(form.at_css('input[name="_method"]')).to be_nil
      form.css("input[type=hidden][name]").to_h { |input| [ input["name"], input["value"] ] }
    end

    it "approves only the summary and keeps the exact content and line endings" do
      body = "\r\n第一章　少一声\r\n\r\n开门。\r\n"
      summary.binwrite("\uFEFFstatus: draft\r\nupdated: 2026-12-04T17:22:20+08:00\r\n#{body}")
      full_text = @drafts.join("0001.txt")
      full_text.write("status: draft\nupdated: 2026-12-04T17:22:20+08:00\n\n正文")
      fields = approval_fields

      post summary_approval_path, params: fields
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(first_chapter_path)
      approved = summary.read
      expect(approved).to match(/\A\uFEFFstatus: approved\r\nupdated: (?!2026-12-04T17:22:20)[^\r]+\+08:00\r\n/)
      expect(approved).to end_with(body)
      expect(full_text.read).to start_with("status: draft\n")

      post summary_approval_path, params: fields
      expect(response).to have_http_status(:see_other)
      expect(summary.read).to eq(approved)
      follow_redirect!
      expect(response.body).to include("已通过审核")
      expect(response.body).not_to include("manuscript-approval")
    end

    it "approves full text and short text separately and categorizes by full text" do
      header = "status: draft\nupdated: 2026-12-04T17:22:20+08:00\n\n"
      full_text = @drafts.join("0001.txt")
      short = @drafts.join("0001_short.txt")
      full_text.write(header + "详细正文。")
      short.write(header + "精简正文。")
      original_summary = summary.read

      short_path = novel_browser_chapter_path(book_name, "0001", version: "short")
      post novel_browser_manuscript_approval_path(book_name, "0001", "short"), params: approval_fields_for(short_path)
      expect(response).to redirect_to(short_path)
      expect(short.read).to start_with("status: approved\n").and end_with("精简正文。")
      expect(full_text.read).to eq(header + "详细正文。")
      approved_short = short.read
      get book_path, params: { status: "approved" }
      expect(response.body).not_to include('class="chapter-number">0001')

      content_path = novel_browser_chapter_path(book_name, "0001", version: "content")
      post novel_browser_manuscript_approval_path(book_name, "0001", "content"), params: approval_fields_for(content_path)
      expect(response).to redirect_to(content_path)
      expect(full_text.read).to start_with("status: approved\n").and end_with("详细正文。")
      expect(short.read).to eq(approved_short)
      expect(summary.read).to eq(original_summary)
      get book_path, params: { status: "approved" }
      expect(response.body).to include('class="chapter-number">0001')
    end

    it "does not approve a revision that changed after the page loaded" do
      fields = approval_fields
      newer = summary.read + "\n后来新增的一段。"
      summary.write(newer)

      post summary_approval_path, params: fields
      expect(response).to have_http_status(:conflict)
      expect(response.body).to include("摘要已被修改")
      expect(summary.read).to eq(newer)
    end

    it "rejects missing CSRF tokens, cross-origin submissions, and nonlocal requests" do
      fields = approval_fields
      original = summary.read

      post summary_approval_path, params: { revision: fields.fetch("revision") }
      expect(response).to have_http_status(:unprocessable_content)
      post summary_approval_path, params: fields, headers: { "Origin" => "https://example.org" }
      expect(response).to have_http_status(:unprocessable_content)
      post summary_approval_path, params: fields, env: { "REMOTE_ADDR" => "192.0.2.9" }
      expect(response).to have_http_status(:not_found)
      expect(summary.read).to eq(original)
    end
  end
end
