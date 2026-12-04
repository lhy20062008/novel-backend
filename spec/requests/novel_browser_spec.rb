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
    allow(NovelBrowser::SummaryRewrites).to receive(:new).and_wrap_original do |original|
      original.call(directory: @workspace.join("rewrites"))
    end
    allow(Rails.env).to receive(:development?).and_return(true)
  end

  it "lists a Chinese book and sorts its drafts from newest to oldest" do
    get novel_browser_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(book_name)

    @drafts.join("0003_summary.txt").write("另一章摘要。")
    get book_path
    expect(response).to have_http_status(:ok)
    expect(response.body.scan(/<span class="chapter-number">([0-9]+)<\/span>/).flatten).to eq(%w[0003 0001])
    expect(response.body).to include("少一声")
    expect(Nokogiri::HTML(response.body).css(".chapter-row .file-types").map(&:text)).to eq([ "摘要 · 正文 · 精简正文", "摘要" ])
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
    expect(Nokogiri::HTML(response.body).at_css('nav[aria-label="章节状态"] a[aria-current="page"]').text).to eq("已审核 (1)")
    expect(response.body).to include('class="chapter-number">0003')
    expect(response.body).not_to include('class="chapter-number">0001')
  end

  it "paginates matching chapters in groups of twenty" do
    header = "status: approved\nupdated: 2026-12-04T18:30:00+08:00\n\n"
    (4..24).each { |number| @drafts.join(format("%04d.txt", number)).write(header + "详细正文") }
    chapter_numbers = -> { response.body.scan(/<span class="chapter-number">([0-9]+)<\/span>/).flatten }

    get book_path, params: { status: "approved" }
    expect(chapter_numbers.call).to eq(24.downto(5).map { |number| format("%04d", number) })
    expect(response.body).to include('rel="next"', "第 1 / 2 页")

    get book_path, params: { status: "approved", page: 2 }
    expect(chapter_numbers.call).to eq(%w[0004])
    expect(response.body).to include('rel="prev"', "第 2 / 2 页")
    expect(response.body).not_to include('rel="next"')

    get novel_browser_chapter_path(book_name, "0004")
    expect(response.body).to include("status=approved", "page=2")
  end

  describe "imported chapters" do
    let(:author) { Author.create!(name: "测试作者") }
    let(:novel) { Novel.create!(title: book_name, author: author) }

    it "lists and reads database copies independently of local chapter files" do
      novel.chapters.create!(position: 1, title: "数据库章名", content: "数据库正文<script>example</script>", summary: "数据库摘要")
      novel.chapters.create!(position: 5, title: "只在数据库中", content: "本地无文件的正文", content_short: "数据库精简正文")
      another_novel = Novel.create!(title: "其他小说", author: author)
      another_novel.chapters.create!(position: 6, title: "其他小说的章节", content: "其他小说正文")
      @drafts.join("0001.txt").write("编辑器里的正文")

      get book_path, params: { status: "imported" }
      page = Nokogiri::HTML(response.body)
      tabs = page.css('nav[aria-label="章节状态"] a').map(&:text)
      expect(tabs).to eq([ "草稿 (1)", "已审核 (0)", "已入库 (2)" ])
      expect(page.at_css('a[aria-current="page"]').text).to eq("已入库 (2)")
      expect(page.css(".chapter-row strong").map(&:text)).to eq(%w[只在数据库中 数据库章名])
      expect(page.css(".chapter-row .chapter-number").map(&:text)).to eq(%w[0005 0001])

      get novel_browser_imported_chapter_path(book_name, 1)
      expect(response.body).to include("数据库正文&lt;script&gt;example&lt;/script&gt;", "发布状态：未发布")
      expect(response.body).not_to include("编辑器里的正文", "<script>example</script>")
      get novel_browser_imported_chapter_path(book_name, 1), params: { version: "summary" }
      expect(Nokogiri::HTML(response.body).at_css(".manuscript").text).to eq("数据库摘要")
      get novel_browser_imported_chapter_path(book_name, 1), params: { version: "short" }
      expect(response.body).to include("此版本暂无入库内容")
      get novel_browser_imported_chapter_path(book_name, 5), params: { version: "short" }
      expect(Nokogiri::HTML(response.body).at_css(".manuscript").text).to eq("数据库精简正文")
      get novel_browser_imported_chapter_path(book_name, 6)
      expect(response).to have_http_status(:not_found)
    end

    it "excludes imported positions from both local lists and their counts" do
      approved_header = "status: approved\nupdated: 2026-12-04T18:30:00+08:00\n\n"
      @drafts.join("0002_summary.txt").write("仅在本地的草稿。")
      @drafts.join("0003.txt").write(approved_header + "已入库的审核正文。")
      @drafts.join("0004.txt").write(approved_header + "尚未入库的审核正文。")
      novel.chapters.create!(position: 1, title: "已入库的草稿章")
      novel.chapters.create!(position: 3, title: "已入库的审核章")
      other_novel = Novel.create!(title: "另一部小说", author: author)
      other_novel.chapters.create!(position: 2, title: "相同章号的另一部小说")

      %w[draft approved imported].zip([ %w[0002], %w[0004], %w[0003 0001] ]).each do |status, numbers|
        get book_path, params: { status: status }
        page = Nokogiri::HTML(response.body)
        expect(page.css('.chapter-statuses a').map(&:text)).to eq([ "草稿 (1)", "已审核 (1)", "已入库 (2)" ])
        expect(page.css('.chapter-row .chapter-number').map(&:text)).to eq(numbers)
      end

      get novel_browser_chapter_path(book_name, "0003", version: "content")
      directory = Nokogiri::HTML(response.body).css(".chapter-navigation a").find { |link| link.text == "章节目录" }
      expect(directory["href"]).to eq(novel_browser_book_path(book_name, status: "imported", page: 1))
    end

    it "paginates the database list by chapter position and links back to the matching page" do
      novel.chapters.insert_all!((1..21).map { |position| { position: position, title: "入库章节 #{position}" } })
      get book_path, params: { status: "imported" }
      expect(Nokogiri::HTML(response.body).css(".chapter-row strong").map(&:text)).to eq(21.downto(2).map { |position| "入库章节 #{position}" })
      expect(response.body).to include("第 1 / 2 页")

      get book_path, params: { status: "imported", page: 2 }
      expect(Nokogiri::HTML(response.body).css(".chapter-row strong").map(&:text)).to eq([ "入库章节 1" ])
      expect(response.body).to include("第 2 / 2 页")

      get novel_browser_imported_chapter_path(book_name, 1)
      back_link = Nokogiri::HTML(response.body).css(".chapter-navigation a").find { |link| link.text == "已入库章节" }
      expect(back_link["href"]).to eq(novel_browser_book_path(book_name, status: "imported", page: 2))
    end
  end

  it "defaults to the summary, escapes manuscript text, and navigates across gaps" do
    get novel_browser_chapter_path(book_name, "0001")
    expect(response).to have_http_status(:ok)
    expect(response.headers.fetch("Cache-Control")).to include("no-store")
    expect(response.body).to include("&lt;script&gt;example&lt;/script&gt;")
    expect(response.body).not_to include("<script>example</script>")
    expect(response.body).to include(novel_browser_chapter_path(book_name, "0003", version: "summary"))
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('.manuscript-actions > button[aria-controls="manuscript-rewrite-dialog"] + form.manuscript-approval')).to be_present
    expect(page.at_css('.manuscript-actions > button[aria-controls="manuscript-rewrite-dialog"]').text).to eq("修改摘要")
    expect(page.css(".manuscript-actions button").all? { |button| button.matches?("button.rewrite-submit") }).to be(true)
    expect(page.at_css("dialog#manuscript-rewrite-dialog h2").text).to eq("修改摘要")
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
    expect(response.body).to include("已审核", 'datetime="2026-12-04T18:30:00+08:00">2026-12-04 18:30:00</time>', "已确认的正文", "6 字")
    expect(response.body).not_to include("status: approved", "updated:")
  end

  it "reads recognized documents and rejects unrecognized names and symlinks" do
    get novel_browser_document_path(book_name, "bible")
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css(".markdown-document h1").text).to eq("私人设定")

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

  it "renders the outline's Markdown structure and filters active content" do
    @drafts.dirname.join("outine.md").write(<<~MARKDOWN)
      ## 第一卷

      - [x] 完成**初稿**

      > 保留伏笔

      | 章节 | 进度 |
      | --- | --- |
      | 0001 | 草稿 |

      ```text
      钟响三次
      ```

      [返回小说](#{book_path}) [危险链接](javascript:alert%281%29)

      <script>alert(1)</script>

      ![远程图片](https://example.org/image.png)
    MARKDOWN

    get novel_browser_document_path(book_name, "outline")
    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body).at_css("article.markdown-document")
    expect(document.at_css("h2").text).to eq("第一卷")
    expect(document.at_css("li strong").text).to eq("初稿")
    expect(document.at_css("li input[checked][disabled]")).to be_present
    expect(document.at_css("blockquote").text.strip).to eq("保留伏笔")
    expect(document.css("table tbody td").map(&:text)).to eq(%w[0001 草稿])
    expect(document.at_css("pre code").text.strip).to eq("钟响三次")
    expect(document.css("a[href]").map { |link| link["href"] }).to include(book_path)
    expect(document.at_css('script, img, a[href^="javascript:"]')).to be_nil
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
      expect(response.body).to include("已审核")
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

  describe "summary rewrite" do
    include ActiveJob::TestHelper

    let(:summary) { @drafts.join("0001_summary.txt") }
    let(:candidate) { "第一章　少一声\n\n他在门前停步。" }
    let(:codex) { instance_double(NovelBrowser::LocalCodex) }

    before do
      allow(NovelBrowser::LocalCodex).to receive(:new).and_return(codex)
    end

    def submit_rewrite_form(selector, fields = {})
      form = Nokogiri::HTML(response.body).at_css(selector)
      hidden = form.css("input[type=hidden][name]").to_h { |input| [ input["name"], input["value"] ] }
      post form["action"], params: hidden.merge(fields)
    end

    def generate_candidate(path = first_chapter_path, instruction: "缩短摘要")
      get path
      perform_enqueued_jobs(only: NovelManuscriptRewriteJob) do
        submit_rewrite_form("#manuscript-rewrite-dialog form", rewrite_instruction: instruction)
      end
      expect(response).to have_http_status(:see_other)
      follow_redirect!
      expect(response).to have_http_status(:ok)
    end

    it "previews a candidate before explicitly saving it for review" do
      approved = summary.read.sub("status: draft", "status: approved")
      summary.write(approved)
      full_text = @drafts.join("0001.txt")
      full_text.write("已审核的正文。")
      expect(codex).to receive(:rewrite).with(version: "summary", instruction: "缩短摘要", context: "# 私人设定",
        text: a_string_including("少一声")).and_return(candidate)

      generate_candidate
      expect(response.body).to include("原摘要", "候选稿", "他在门前停步。", "本章已有正文")
      expect(summary.read).to eq(approved)
      preview = Nokogiri::HTML(response.body)
      expect(preview.at_css('link[rel="stylesheet"]')["href"]).to match(%r{\A/novel-browser\.css\?v=[\da-f]{12}\z})
      expect(preview.at_css("script[defer]")["src"]).to match(%r{\A/novel-browser-copy\.js\?v=[\da-f]{12}\z})
      expect(preview.at_css('form[action$="/discard"] button.rewrite-discard').text).to eq("丢弃候选稿")
      copy_buttons = preview.css("button[data-copy-target]")
      expect(copy_buttons.map { |button| button["aria-label"] }).to eq(%w[复制原摘要 复制候选稿])
      expect(copy_buttons.all? { |button| button.at_css('svg[aria-hidden="true"]') }).to be(true)
      expect(copy_buttons.map { |button| preview.at_css("##{button['data-copy-target']}").text }).to eq([
        approved.split("\n\n", 2).last, candidate
      ])

      submit_rewrite_form('form[action$="/apply"]')
      expect(response).to redirect_to(first_chapter_path)
      expect(summary.read).to match(/\Astatus: draft\nupdated: (?!2026-12-04T17:22:20)[^\n]+\n\n/)
      expect(summary.read).to include(candidate)
      expect(full_text.read).to eq("已审核的正文。")
    end

    it "keeps the candidate available when the original changed" do
      allow(codex).to receive(:rewrite).and_return(candidate)
      generate_candidate
      newer = summary.read + "\n作者已在编辑器修改。"
      summary.write(newer)

      submit_rewrite_form('form[action$="/apply"]')
      expect(response).to have_http_status(:conflict)
      expect(response.body).to include("原摘要已被修改", "他在门前停步。")
      expect(summary.read).to eq(newer)

      submit_rewrite_form('form[action$="/discard"]')
      expect(response).to redirect_to(first_chapter_path)
      expect(summary.read).to eq(newer)
    end

    it "shows local generation errors without editing the summary" do
      original = summary.read
      allow(codex).to receive(:rewrite).and_raise(NovelBrowser::LocalCodex::Error, "本地 Codex 生成超时。")

      generate_candidate
      expect(response.body).to include("本地 Codex 生成超时。")
      expect(summary.read).to eq(original)
    end

    it "previews a content rewrite and only updates the full-text draft when applied" do
      content_path = novel_browser_chapter_path(book_name, "0001", version: "content")
      full_text = @drafts.join("0001.txt")
      short = @drafts.join("0001_short.txt")
      original_summary = summary.read
      approved = "status: approved\r\nupdated: 2026-12-04T17:22:20+08:00\r\n\r\n第一章　少一声\r\n\r\n原正文。"
      full_text.binwrite(approved)
      short.write("已定稿的精简正文。")
      get content_path
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('button[aria-controls="manuscript-rewrite-dialog"]').text).to eq("修改正文")
      expect(page.at_css("dialog#manuscript-rewrite-dialog h2").text).to eq("修改正文")
      expect(codex).to receive(:rewrite).with(version: "content", instruction: "调整开头节奏",
        context: a_string_including("本章摘要", "# 私人设定"), text: a_string_including("原正文。")).and_return(candidate)

      generate_candidate(content_path, instruction: "调整开头节奏")
      expect(response.body).to include("正文改稿", "原正文", "复制原正文", "他在门前停步。")
      expect(full_text.read).to eq(approved)

      progress_path = request.path
      get progress_path.sub("/content/rewrites/", "/summary/rewrites/")
      expect(response).to have_http_status(:not_found)
      get progress_path
      submit_rewrite_form('form[action$="/apply"]')
      expect(response).to redirect_to(content_path)
      expect(full_text.read).to match(/\Astatus: draft\r\nupdated: (?!2026-12-04T17:22:20)[^\r]+\r\n/)
      expect(full_text.read).to end_with("他在门前停步。\r\n")
      expect(summary.read).to eq(original_summary)
      expect(short.read).to eq("已定稿的精简正文。")
    end

    it "allows legacy content and protects edits made during the preview" do
      content_path = novel_browser_chapter_path(book_name, "0003", version: "content")
      full_text = @drafts.join("0003.txt")
      allow(codex).to receive(:rewrite).and_return(candidate)

      generate_candidate(content_path, instruction: "润色正文")
      submit_rewrite_form('form[action$="/apply"]')
      expect(response).to redirect_to(content_path)
      expect(full_text.read).to start_with("status: draft\nupdated: ").and include(candidate)

      generate_candidate(content_path, instruction: "再润色正文")
      newer = full_text.read + "\n作者补写了一段。"
      full_text.write(newer)
      submit_rewrite_form('form[action$="/apply"]')
      expect(response).to have_http_status(:conflict)
      expect(response.body).to include("原正文已被修改", "他在门前停步。")
      expect(full_text.read).to eq(newer)
    end
  end

  describe "content generation" do
    include ActiveJob::TestHelper

    let(:summary) { @drafts.join("0001_summary.txt") }
    let(:content) { @drafts.join("0001.txt") }
    let(:generation_path) { novel_browser_content_generations_path(book_name, "0001") }
    let(:content_path) { novel_browser_chapter_path(book_name, "0001", version: "content") }
    let(:codex) { instance_double(NovelBrowser::LocalCodex) }

    before { allow(NovelBrowser::LocalCodex).to receive(:new).and_return(codex) }

    def chapter_actions
      get first_chapter_path
      Nokogiri::HTML(response.body).css(".manuscript-actions form button").map { |button| button.text.strip }
    end

    def generation_fields
      get first_chapter_path
      form = Nokogiri::HTML(response.body).at_css('form[action$="/content/generations"]')
      form.css("input[type=hidden][name]").to_h { |input| [ input["name"], input["value"] ] }
    end

    it "shows the action after approval and allows any summary status while the content is empty" do
      expect(chapter_actions).to eq(%w[审核通过 生成正文])
      header = "status: approved\nupdated: 2026-12-04T18:30:00+08:00\n\n"
      summary.write(header + "他看见井里的光。")
      content.write(header + "　\n")
      expect(chapter_actions).to eq(%w[生成正文])

      summary.write("没有文件头的旧摘要。")
      expect(chapter_actions).to eq(%w[生成正文])
      content.write("已有正文。")
      expect(chapter_actions).to be_empty
      content.write("")
      summary.write(header + "  \n")
      expect(chapter_actions).to be_empty
    end

    it "queues the job, fills a blank manuscript as a draft, and opens the content page" do
      content.binwrite("status: approved\r\nupdated: 2026-12-04T18:30:00+08:00\r\n\r\n")
      original_summary = summary.read
      fields = generation_fields
      expect(codex).to receive(:write_content).with(number: "0001", context: "设定集\n# 私人设定",
        summary: a_string_including("少一声")).and_return("第一章　少一声\n\n他推开门。")

      post generation_path, params: fields
      expect(response).to have_http_status(:see_other)
      expect(content.read).not_to include("他推开门。")
      follow_redirect!
      expect(response.body).to include("等待本机 Worker 领取任务")
      progress_path = request.path

      # Approving the summary changes its metadata while leaving the requested text intact.
      approved_summary = original_summary.sub("status: draft", "status: approved")
      summary.write(approved_summary)
      perform_enqueued_jobs(only: NovelContentGenerationJob)

      get progress_path
      expect(response).to redirect_to(content_path)
      expect(content.binread.force_encoding(Encoding::UTF_8)).to match(/\Astatus: draft\r\nupdated: [^\r]+\+08:00\r\n\r\n第一章　少一声\r\n\r\n他推开门。\r\n\z/)
      expect(summary.read).to eq(approved_summary)
      expect(chapter_actions).to be_empty
    end

    it "rejects an obsolete summary submission and preserves content written during generation" do
      fields = generation_fields
      summary.write(summary.read + "\n作者补充。")
      post generation_path, params: fields
      expect(response).to have_http_status(:conflict)

      allow(codex).to receive(:write_content) do
        content.write("作者先写入的正文。")
        "生成的正文。"
      end
      fields = generation_fields
      perform_enqueued_jobs(only: NovelContentGenerationJob) { post generation_path, params: fields }
      follow_redirect!
      expect(response.body).to include("正文已写入")
      expect(content.read).to eq("作者先写入的正文。")
    end
  end

  describe "summary batches" do
    include ActiveJob::TestHelper

    let(:batch_path) { novel_browser_summary_batches_path(book_name) }
    let(:codex) { instance_double(NovelBrowser::LocalCodex) }

    before do
      @drafts.dirname.join("outine.md").write("# 第一卷\n继续探索井下。")
      allow(NovelBrowser::LocalCodex).to receive(:new).and_return(codex)
    end

    def batch_fields(path = book_path)
      get path
      form = Nokogiri::HTML(response.body).at_css("dialog form")
      form.css("input[type=hidden][name]").to_h { |input| [ input["name"], input["value"] ] }
    end

    it "offers a dialog beside the outline and rejects requests above 20 chapters" do
      fields = batch_fields
      page = Nokogiri::HTML(response.body)
      expect(page.at_css('.document-links a + button[aria-haspopup="dialog"]').text).to eq("生成摘要")
      expect(page.at_css("#summary-batch-title").text).to eq("生成摘要")
      expect(page.at_css('dialog input[name="count"]')["max"]).to eq("20")
      expect(page.at_css('dialog input[name="count"]')["value"]).to eq("10")
      expect(page.at_css('dialog textarea[name="summary_batch_prompt"]')).to be_present

      expect do
        post batch_path, params: fields.merge(count: "21", summary_batch_prompt: "生成所有章节")
      end.not_to have_enqueued_job(NovelSummaryBatchJob)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "uses the latest twenty summaries and rolls the new draft into the next chapter's references" do
      1.upto(22) do |number|
        @drafts.join(format("%04d_summary.txt", number)).write("第#{number}章　线索\n\n线索 #{number}。")
      end
      @drafts.join("0023.txt").write("只有正文的章节。")
      fields = batch_fields
      expect(fields.fetch("start_number")).to eq("24")
      expect(codex).to receive(:write_summary).with(number: "0024", references: anything,
        context: a_string_including("继续探索井下。", "# 私人设定"), instruction: "延续井下线索").ordered do |references:, **|
        expect(references.scan(/^\[(\d{4})\]$/).flatten).to eq((3..22).map { |number| format("%04d", number) })
        "井下的光\n\n他终于看见井底的光。"
      end
      expect(codex).to receive(:write_summary).with(number: "0025", references: anything,
        context: anything, instruction: "延续井下线索").ordered do |references:, **|
        expect(references.scan(/^\[(\d{4})\]$/).flatten).to eq((4..22).map { |number| format("%04d", number) } + [ "0024" ])
        expect(references).to include("他终于看见井底的光。")
        "第25章　追光\n\n他循着微光走去。"
      end

      perform_enqueued_jobs(only: NovelSummaryBatchJob) do
        post batch_path, params: fields.merge(count: "2", summary_batch_prompt: "延续井下线索")
      end
      expect(response).to have_http_status(:see_other)
      follow_redirect!
      expect(response.body).to include("已生成 2 / 2 章", novel_browser_chapter_path(book_name, "0025"))
      page = Nokogiri::HTML(response.body)
      chapter = page.at_css("#summary-batch-chapter-0025")
      expect(chapter["open"]).to be_nil
      expect(chapter.at_css("summary").text).to eq("第 25 章摘要")
      expect(chapter.at_css("summary a")).to be_nil
      expect(chapter.at_css("a[target='_blank'][rel='noopener']")['href']).to eq(novel_browser_chapter_path(book_name, "0025"))
      expect(chapter.at_css(".manuscript").text).to eq("第25章　追光\n\n他循着微光走去。\n")
      expect(@drafts.join("0024_summary.txt").read).to match(/\Astatus: draft\nupdated: .+\n\n第24章　井下的光\n\n/)
      expect(@drafts.join("0025_summary.txt").read).to include("第25章　追光\n\n他循着微光走去。")
      expect(@drafts.join("0024.txt")).not_to exist
    end

    it "keeps completed drafts when generation fails and refuses a submission with an old chapter number" do
      fields = batch_fields
      allow(codex).to receive(:write_summary).with(number: "0004", references: anything, context: anything,
        instruction: "").and_return("灯火\n\n旧灯终于亮了。")
      allow(codex).to receive(:write_summary).with(number: "0005", references: anything, context: anything,
        instruction: "").and_raise(NovelBrowser::LocalCodex::Error, "本地 Codex 生成超时。")

      perform_enqueued_jobs(only: NovelSummaryBatchJob) { post batch_path, params: fields.merge(count: "2") }
      follow_redirect!
      expect(response.body).to include("本地 Codex 生成超时。", "已生成 1 / 2 章")
      expect(@drafts.join("0004_summary.txt").read).to include("旧灯终于亮了。")
      expect(@drafts.join("0005_summary.txt")).not_to exist

      post batch_path, params: fields.merge(count: "1")
      expect(response).to have_http_status(:conflict)
    end

    it "starts after database-only chapters in the same novel" do
      author = Author.create!(name: "测试作者")
      novel = Novel.create!(title: book_name, author: author)
      imported = novel.chapters.create!(position: 5, title: "只有入库版本的第五章", summary: "原入库摘要。")
      Novel.create!(title: "其他小说", author: author).chapters.create!(position: 50, title: "其他小说的第五十章")
      fields = batch_fields
      expect(fields.fetch("start_number")).to eq("6")
      expect(response.body).to include("从第 6 章开始")
      expect(codex).to receive(:write_summary).with(number: "0006", references: anything, context: anything,
        instruction: "").and_return("续章\n\n他沿井道走去。")

      perform_enqueued_jobs(only: NovelSummaryBatchJob) { post batch_path, params: fields.merge(count: "1") }
      follow_redirect!
      expect(response.body).to include("已生成 1 / 1 章")
      expect(@drafts.join("0006_summary.txt").read).to include("他沿井道走去。")
      expect(@drafts.join("0005_summary.txt")).not_to exist
      expect(imported.reload.summary).to eq("原入库摘要。")
    end

    it "rejects chapter numbers superseded before submission or while Codex is generating" do
      novel = Novel.create!(title: book_name, author: Author.create!(name: "测试作者"))
      fields = batch_fields
      novel.chapters.create!(position: 5, title: "新入库的第五章")
      post batch_path, params: fields.merge(count: "1")
      expect(response).to have_http_status(:conflict)

      fields = batch_fields
      expect(codex).to receive(:write_summary).with(number: "0006", references: anything, context: anything,
        instruction: "") do
        novel.chapters.create!(position: 6, title: "生成时入库的第六章", summary: "数据库中的摘要。")
        "生成的第六章\n\n他再次发现了井。"
      end

      perform_enqueued_jobs(only: NovelSummaryBatchJob) { post batch_path, params: fields.merge(count: "1") }
      follow_redirect!
      expect(response.body).to include("章节目录已变化", "已生成 0 / 1 章")
      expect(@drafts.join("0006_summary.txt")).not_to exist
      expect(novel.chapters.find_by!(position: 6).summary).to eq("数据库中的摘要。")
    end
  end

  describe "chapter import" do
    let(:content_path) { novel_browser_chapter_path(book_name, "0001", version: "content") }
    let(:import_path) { novel_browser_chapter_import_path(book_name, "0001") }
    let(:content) { @drafts.join("0001.txt") }
    let(:summary) { @drafts.join("0001_summary.txt") }
    let(:short) { @drafts.join("0001_short.txt") }
    let(:approved_header) { "status: approved\nupdated: 2026-12-04T17:22:20+08:00\n\n" }
    let(:body) { "第一章　井下\n\n他看见井底的光。\n" }

    def import_fields
      get content_path
      form = Nokogiri::HTML(response.body).at_css('form[action$="/content/import"]')
      form.css("input[type=hidden][name]").to_h { |input| [ input["name"], input["value"] ] }
    end

    it "creates one novel with its author and imports all three files without their headers" do
      content.write(approved_header + body)
      summary.write(approved_header.sub("approved", "draft") + "他下了井。")
      short.write(approved_header + "他看到光。")
      fields = import_fields
      form = Nokogiri::HTML(response.body).at_css('.manuscript-actions > button[data-open-dialog] + form[action$="/content/import"]')
      expect(form.at_css("button").text).to eq("入库")
      expect(form.at_css("select, input[type=text]")).to be_nil
      expect do
        post import_path, params: fields
      end.to change(Novel, :count).by(1).and change(Author, :count).by(1)
      expect(response).to redirect_to(content_path)

      novel = Novel.find_by!(title: book_name)
      chapter = novel.chapters.find_by!(position: 1)
      expect(novel.author.name).to eq("佚名")
      expect(chapter).to have_attributes(title: "井下", display_number: "0001", status: "unpublished",
        content: body, summary: "他下了井。", content_short: "他看到光。")
      expect(content.read).to eq(approved_header + body)
      expect do
        post import_path, params: fields
      end.not_to change { novel.chapters.count }
      expect(chapter.reload.updated_at).to eq(chapter.created_at)
      follow_redirect!
      expect(response.body).to include("已入库", "发布状态：未发布")
    end

    it "marks updated content as unpublished and preserves missing companion files" do
      author = Author.create!(name: "已有作者")
      novel = Novel.create!(title: book_name, author: author)
      published_at = 1.day.ago.change(usec: 0)
      chapter = novel.chapters.create!(position: 1, title: "旧章名", content: "旧正文", summary: "旧摘要",
        content_short: "旧精简正文", status: :published, published_at: published_at)
      content.write(approved_header + body)
      summary.delete

      fields = import_fields
      expect(response.body).to include("更新入库", "发布状态：已发布")
      expect do
        post import_path, params: fields
      end.not_to change(Novel, :count)
      expect(response).to redirect_to(content_path)
      expect(chapter.reload).to have_attributes(title: "井下", content: body, summary: "旧摘要",
        content_short: "旧精简正文", status: "unpublished", published_at: nil)
      expect(novel.reload.author).to eq(author)
      expect(novel.chapters.count).to eq(1)
      follow_redirect!
      expect(response.body).to include("发布状态：未发布")
    end

    it "uses a Markdown chapter title without changing the imported text" do
      formatted_body = "**第一章　少一声**\n\n他在井边停了一下。\n"
      content.write(approved_header + formatted_body)
      summary.write(approved_header + "第一章　旧摘要标题\n\n他走到了井边。")
      fields = import_fields

      post import_path, params: fields
      expect(response).to redirect_to(content_path)
      chapter = Novel.find_by!(title: book_name).chapters.find_by!(position: 1)
      expect(chapter).to have_attributes(title: "少一声", content: formatted_body)
    end

    it "falls back to the summary heading when the content has no chapter title" do
      content.write(approved_header + "正文从这里开始。")
      summary.write(approved_header + "## 第 1 章：**井边**\n\n他听到响声。")
      fields = import_fields

      post import_path, params: fields
      expect(response).to redirect_to(content_path)
      chapter = Novel.find_by!(title: book_name).chapters.find_by!(position: 1)
      expect(chapter.title).to eq("井边")
    end

    it "preserves publication when the same manuscript is submitted again" do
      content.write(approved_header + body)
      fields = import_fields
      post import_path, params: fields
      chapter = Novel.find_by!(title: book_name).chapters.find_by!(position: 1)
      published_at = 1.day.ago.change(usec: 0)
      chapter.update!(status: :published, published_at: published_at)

      post import_path, params: fields
      expect(response).to redirect_to(content_path)
      expect(chapter.reload).to have_attributes(status: "published", published_at: published_at)
      expect(Chapter.statuses.keys).to contain_exactly("unpublished", "published")
    end

    it "reuses the anonymous author if one already exists" do
      content.write(approved_header + body)
      author = Author.create!(name: "佚名")
      fields = import_fields

      expect do
        post import_path, params: fields
      end.not_to change(Author, :count)
      expect(response).to redirect_to(content_path)
      expect(Novel.find_by!(title: book_name).author).to eq(author)
    end

    it "requires approved content and rejects requests for stale revisions" do
      content.write(approved_header.sub("approved", "draft") + body)
      get content_path
      expect(response.body).not_to include("/content/import")
      content.write(approved_header)
      get content_path
      expect(response.body).not_to include("/content/import")

      content.write(approved_header + body)
      fields = import_fields
      get first_chapter_path
      expect(response.body).not_to include("/content/import")
      content.write(approved_header + body + "作者补写了正文。")
      post import_path, params: fields
      expect(response).to have_http_status(:conflict)
      expect(Novel.exists?(title: book_name)).to be(false)
    end

    it "rolls back authors and novels when content changes before the chapter is saved" do
      content.write(approved_header + body)
      fields = import_fields
      allow(Author).to receive(:find_or_create_by!).and_wrap_original do |create, **attributes|
        author = create.call(**attributes)
        content.write(approved_header.sub("approved", "draft") + body)
        author
      end

      expect do
        post import_path, params: fields
      end.not_to change(Author, :count)
      expect(response).to have_http_status(:conflict)
      expect(Novel.exists?(title: book_name)).to be(false)
    end
  end
end
