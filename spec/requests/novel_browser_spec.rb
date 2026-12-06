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
    allow(Novels::Library).to receive(:new).and_wrap_original { |original| original.call(root: root) }
    allow(Novels::SummaryRewrites).to receive(:new).and_wrap_original do |original|
      original.call(directory: @workspace.join("rewrites"))
    end
    allow(Rails.env).to receive(:development?).and_return(true)
  end

  describe "automatic writing" do
    include ActiveJob::TestHelper

    let(:codex) { instance_double(Novels::LocalCodex) }
    let(:novel) { Novel.create!(title: book_name, author: Author.create!(name: "作者")) }

    before do
      @drafts.dirname.join("outine.md").write("# 本地大纲\n继续调查井口。")
      [ 1, 3 ].each { |position| novel.chapters.create!(position: position, title: "已入库的第 #{position} 章") }
      allow(Novels::LocalCodex).to receive(:new).and_return(codex)
      allow(codex).to receive(:rewrite_passages).and_return([])
      allow(codex).to receive(:score_chapter).and_return({ "plot" => 8, "character" => 8, "prose" => 8 })
    end

    def review_issue(target, feedback)
      { "target" => target, "feedback" => feedback, "evidence" => "具体冲突原文" }
    end

    it "keeps automatic writing available with the standalone summary batch feature removed" do
      get book_path
      page = Nokogiri::HTML(response.body)
      expect(page.css(".document-links button").map(&:text)).to eq([ "自动写作" ])

      routes = Rails.application.routes
      path = "#{book_path}/summary-batches"
      expect { routes.recognize_path(path, method: :post) }.to raise_error(ActionController::RoutingError)
      expect { routes.recognize_path("#{path}/old-task", method: :get) }.to raise_error(ActionController::RoutingError)
    end

    it "links to a per-novel writing log and opens existing task details from newest to oldest" do
      log_path = novel_browser_writing_log_path(book_name)
      get book_path
      entry = Nokogiri::HTML(response.body).css(".document-links a").find { |link| link.text == "写作日志" }
      expect(entry["href"]).to eq(log_path)

      get log_path
      expect(response.body).to include("暂无自动写作任务")

      older = novel.novel_writing_tasks.create!(chapter_count: 1, start_position: 4, status: :finished)
      finished_at = Time.current.change(usec: 0)
      newer = novel.novel_writing_tasks.create!(chapter_count: 2, start_position: 6, status: :failed,
        started_at: finished_at - 65.seconds, finished_at: finished_at, progress: { target_positions: [ 6, 8 ] })
      other = Novel.create!(title: "另一部小说", author: novel.author)
      other.novel_writing_tasks.create!(chapter_count: 1, start_position: 99)

      get log_path
      rows = Nokogiri::HTML(response.body).css(".chapter-list .chapter-row")
      expect(rows.map { |row| row["href"] }).to eq([ newer, older ].map { |task| novel_browser_writing_task_path(book_name, task) })
      expect(rows.first.text).to include("0006、0008", "执行失败", "耗时 1 分 5 秒")
      expect(rows.last.text).to include("0004", "已完成", "耗时 —")

      get rows.first["href"]
      expect(response.body).to include("目标章号 0006、0008", "继续任务", "耗时 1 分 5 秒")
      back_link = Nokogiri::HTML(response.body).css(".chapter-navigation a").find { |link| link.text == "返回写作日志" }
      expect(back_link["href"]).to eq(log_path)
    end

    it "opens only the selected task's audit logs from the writing log" do
      task = novel.novel_writing_tasks.create!(chapter_count: 1, start_position: 4, status: :finished)
      other_task = novel.novel_writing_tasks.create!(chapter_count: 1, start_position: 5, status: :finished)
      task.audit!("started")
      task.audit!("revised", position: 4, details: { text: "第一行\n第二行" })
      other_task.audit!("failed", details: { message: "其他任务的日志" })

      get novel_browser_writing_log_path(book_name)
      audit_path = novel_browser_writing_audit_logs_path(book_name, task)
      expect(Nokogiri::HTML(response.body).css(".writing-audit-link").map { |link| link["href"] }).to include(audit_path)

      get audit_path
      expect(response).to have_http_status(:ok)
      entries = Nokogiri::HTML(response.body).css(".audit-log-list li")
      expect(entries.map { |entry| entry.at_css("strong").text }).to eq(%w[任务开始 已改稿])
      expect(entries.last.text).to include("第 0004 章")
      expect(entries.last.at_css("details pre").text).to eq("第一行\n第二行")
      expect(response.body).not_to include("其他任务的日志")
    end

    it "starts at the earliest local chapter missing from the database and skips imported positions" do
      @drafts.join("0005_summary.txt").write("第5章　起点\n\n已有摘要。")
      novel.chapters.create!(position: 8, title: "已入库")
      submit_writing(count: 4)

      task = novel.novel_writing_tasks.sole
      expect(task.target_positions).to eq([ 5, 6, 7, 9 ])
      follow_redirect!
      expect(response.body).to include("0005、0006、0007、0009")
    end

    it "skips a chapter imported after submission without replacing its target on resume" do
      @drafts.join("0002_summary.txt").write("第2章　井口\n\n已有摘要。")
      submit_writing(count: 2)
      task = novel.novel_writing_tasks.sole
      novel.chapters.create!(position: 2, title: "手工入库的章名")
      expect(codex).to receive(:write_summary).with(number: 4, references: anything, context: anything, instruction: "")
        .and_raise(Novels::LocalCodex::Error, "测试故障")

      perform_enqueued_jobs(only: Novels::WritingJob)
      expect(task.reload).to be_failed
      expect(task.audit_logs.where(event: "skipped", position: 2)).to exist
      expect { NovelWritingTask.resume!(task) }.to have_enqueued_job(Novels::WritingJob).with(task.id)
      expect(task.reload.target_positions).to eq([ 2, 4 ])
    end

    it "reviews existing manuscripts, summarizes existing prose, uses imported neighbors and syncs reviewed files" do
      summary = @drafts.join("0002_summary.txt")
      summary.write("第2章　井口\n\n在井边等候。")
      @drafts.join("0002.txt").write("第2章　井口\n\n他在井边等候。")
      @drafts.join("0004.txt").write("第4章　水声\n\n他听见水声。远处瓦片落地。")
      novel.chapters.find_by!(position: 3).update!(summary: "第三章发生的事。", content: "第三章原文。")
      expect(codex).not_to receive(:write_summary)
      expect(codex).not_to receive(:write_content)
      expect(codex).to receive(:summarize_content).with(number: 4, content: a_string_including("他听见水声。"),
        context: anything, instruction: "").and_return("水声\n\n他听见水声。")
      allow(codex).to receive(:review).and_return({})
      expect(codex).to receive(:review).with(stage: "逐章摘要审核", positions: [ 2 ],
        material: a_string_including("在井边等候。", "他在井边等候。")).and_return({ 2 => "交代等候的人是他。" })
      expect(codex).to receive(:rewrite).with(version: "summary", instruction: "交代等候的人是他。",
        context: anything, text: a_string_including("在井边等候。")).and_return("井口\n\n他在井边等候。")
      expect(codex).to receive(:review).with(stage: "逐章摘要审核", positions: [ 2 ],
        material: a_string_including("第2章　井口\n\n他在井边等候。")).and_return({})
      expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 2, 4 ], summary_only: true, material: anything) do |material:, **|
        expect(material).to match(/第2章.*已入库第3章.*第三章发生的事。.*第4章/m)
        expect(material).not_to include("第三章原文。", "远处瓦片落地。")
        {}
      end
      expect(codex).to receive(:score_chapter).with(number: 2, content: anything, context: anything).ordered do
        expect(novel.chapters.exists?(position: 4)).to be(true)
        expect(@drafts.join("0004.txt").read).to start_with("status: approved")
        { "plot" => 8, "character" => 8, "prose" => 8 }
      end
      expect(codex).to receive(:score_chapter).with(number: 4, content: anything, context: anything).ordered do
        expect(novel.chapters.find_by!(position: 2).score).to eq(8.0)
        { "plot" => 9, "character" => 8, "prose" => 8 }
      end

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 2) }
      task = novel.novel_writing_tasks.sole
      expect(task).to be_finished
      expect(task.target_positions).to eq([ 2, 4 ])
      final_summary = novel.chapters.find_by!(position: 2).summary
      expect(final_summary).to eq("第2章　井口\n\n他在井边等候。")
      expect(summary.read).to start_with("status: approved\nupdated: ").and end_with(final_summary)
      expect(@drafts.join("0004.txt").read).to start_with("status: approved\nupdated: ")
      expect(@drafts.join("0004_summary.txt").read).to start_with("status: approved\nupdated: ")
        .and end_with(novel.chapters.find_by!(position: 4).summary)
      expect(novel.chapters.find_by!(position: 3)).to have_attributes(content: "第三章原文。", score: nil, score_result: nil)
      scored = novel.chapters.find_by!(position: 4)
      expect(scored.score).to eq(8.4)
      expect(JSON.parse(scored.score_result)).to include("final_score" => 8.4)
      expect(task.audit_logs.where(event: "chapter_scored").order(:id).pluck(:position)).to eq([ 2, 4 ])
    end

    it "keeps the previous summary when an overall review returns prose and creates both approved files" do
      summary = "第4章　井口\n\n他停在井边。"
      content = "第四章　井口\n\n他停在井边，听见水声。"
      allow(codex).to receive(:review).and_return({})
      expect(codex).to receive(:write_summary).and_return(summary)
      expect(codex).to receive(:write_content).once.and_return("Here is the chapter.\n\n#{content}\n\n（全文约 1,980 字）")
      expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 4 ], summary_only: true, material: anything)
        .and_return({ 4 => [ review_issue("summary", "调整摘要措辞") ] }, {})
      expect(codex).to receive(:rewrite).with(version: "summary", instruction: "调整摘要措辞", context: anything, text: summary)
        .and_return("第四章　井口\n\n#{'他停在井边。' * 200}")

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 1) }
      task = novel.novel_writing_tasks.sole
      expect(task).to be_finished
      expect(task.audit_logs.where(event: "invalid_revision_ignored", position: 4)).to exist
      expect(novel.chapters.find_by!(position: 4)).to have_attributes(summary: summary, content: content)
      expect(@drafts.join("0004_summary.txt").read).to start_with("status: approved\nupdated: ").and end_with(summary)
      expect(@drafts.join("0004.txt").read).to start_with("status: approved\nupdated: ").and end_with(content)
    end

    it "retries a chapter once when model notes appear inside the prose" do
      summary = "第4章　井口\n\n他停在井边。"
      content = "第四章　井口\n\n他停在井边。\n\n他听见了水声。"
      allow(codex).to receive(:review).and_return({})
      expect(codex).to receive(:write_summary).once.and_return(summary)
      expect(codex).to receive(:write_content).with(number: 4, context: anything, summary: summary).ordered
        .and_return(content.sub("他听见了水声。", "修改说明：补上动作。\n\n他听见了水声。"))
      expect(codex).to receive(:write_content).with(number: 4, context: anything, summary: summary,
        format_feedback: "第 4 章的稿件包含无法安全移除的模型说明。").ordered.and_return(content)

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 1) }
      task = novel.novel_writing_tasks.sole
      expect(task).to be_finished
      expect(task.audit_logs.where(event: "content_generation_retried", position: 4).count).to eq(1)
      expect(novel.chapters.find_by!(position: 4).content).to eq(content)
    end

    it "retries copied prose without providing the entire previous chapter" do
      previous_body = "沈砚在井口点灯，沿青石阶一路走下去。井壁留着许多划痕，水面却静得照不见灯火。\n\n鱼跃出水面。"
      novel.chapters.find_by!(position: 3).update!(summary: "他入井寻找划痕。", content: "第三章　入井\n\n#{previous_body}")
      summary = "第4章　路上\n\n沈砚去城里找药。"
      content = "第四章　路上\n\n沈砚沿着山道去了集市，问客商有没有治咳嗽的药。"
      allow(codex).to receive(:review).and_return({})
      allow(codex).to receive(:write_summary).and_return(summary)
      expect(codex).to receive(:write_content).with(number: 4, context: anything, summary: summary).ordered do |context:, **|
        expect(context).to include("他入井寻找划痕。", "鱼跃出水面。")
        expect(context).not_to include("沈砚在井口点灯")
        "第四章　路上\n\n#{previous_body.gsub("\n", "　")}"
      end
      expect(codex).to receive(:write_content).with(number: 4, context: anything, summary: summary,
        format_feedback: "第 4 章正文与第 3 章重复（100%）。").ordered.and_return(content)

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 1) }
      expect(novel.novel_writing_tasks.sole).to be_finished
      expect(novel.chapters.find_by!(position: 4).content).to eq(content)
    end

    it "retries a manuscript with the wrong chapter number in its title" do
      summary = "第4章　井口\n\n他停在井边。"
      content = "## **第零零零四章　井口**\n\n他停在井边。"
      allow(codex).to receive(:review).and_return({})
      allow(codex).to receive(:write_summary).and_return(summary)
      expect(codex).to receive(:write_content).with(number: 4, context: anything, summary: summary).ordered
        .and_return(content.sub("零零零四", "0003"))
      expect(codex).to receive(:write_content).with(number: 4, context: anything, summary: summary,
        format_feedback: "应生成第 4 章，正文标题却是第 3 章。").ordered.and_return(content)

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 1) }
      expect(novel.novel_writing_tasks.sole).to be_finished
      expect(novel.chapters.find_by!(position: 4).content).to eq(content)
    end

    it "blocks a duplicate from an older import checkpoint and regenerates only its prose on resume" do
      body = "沈砚在石门前停住脚步，听见门里有人低声唤他的名字。"
      summary = "第5章　集市\n\n他走上了去集市的路。"
      new_content = "第五章　集市\n\n天色刚亮，第一辆马车已载着箱笼出了城门。"
      @drafts.join("0005.txt").write("第五章　集市\n\n#{body}")
      task = novel.novel_writing_tasks.create!(chapter_count: 2, start_position: 4, phase: :importing, progress: {
        chapters: {
          "4" => { content: "第四章　石门\n\n#{body}", summary: "石门前有人。", content_passed: true, summary_passed: true },
          "5" => { content: "第五章　集市\n\n#{body}", summary: summary, content_passed: true, summary_passed: true }
        },
        sources: { "4" => {}, "5" => { content: { text: @drafts.join("0005.txt").read,
          revision: Digest::SHA256.hexdigest(@drafts.join("0005.txt").binread) } } }
      })

      Novels::WritingJob.perform_now(task.id)
      expect(task.reload).to be_failed.and be_phase_content
      expect(task.audit_logs.find_by!(event: "import_blocked", position: 5).details["message"]).to include("与第 4 章重复（100%）")
      expect(novel.chapters.where(position: [ 4, 5 ])).to be_empty

      allow(codex).to receive(:review).and_return({})
      expect(codex).not_to receive(:write_summary)
      expect(codex).to receive(:write_content).with(number: 5, context: anything, summary: summary).once.and_return(new_content)
      perform_enqueued_jobs(only: Novels::WritingJob) { NovelWritingTask.resume!(task) }

      expect(task.reload).to be_finished
      expect(novel.chapters.find_by!(position: 5).content).to eq(new_content)
      expect(@drafts.join("0005.txt").read).to end_with(new_content)
    end

    it "skips a chapter whose local text changed during review" do
      summary = @drafts.join("0002_summary.txt")
      summary.write("第2章　井口\n\n原摘要。")
      @drafts.join("0002.txt").write("第2章　井口\n\n原正文。")
      allow(codex).to receive(:review).and_return({})
      expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 2 ], summary_only: true, material: anything) do
        summary.write("作者在任务期间修改的摘要。")
        {}
      end

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 1) }
      task = novel.novel_writing_tasks.sole
      expect(task).to be_finished
      expect(task.checkpoints.fetch("2").fetch("skipped")).to eq("local_manuscript_changed")
      expect(novel.chapters.exists?(position: 2)).to be(false)
      expect(summary.read).to eq("作者在任务期间修改的摘要。")
    end

    def submit_writing(**fields)
      get book_path
      dialog = Nokogiri::HTML(response.body).at_css("#novel-writing-dialog")
      form = dialog.at_css("form")
      token = form.at_css('input[name="authenticity_token"]')["value"]
      post form["action"], params: fields.merge(authenticity_token: token)
    end

    it "defaults to five, caps new tasks at ten and allows only one active task for the novel" do
      get book_path
      field = Nokogiri::HTML(response.body).at_css("#writing-count")
      expect([ field["value"], field["max"] ]).to eq(%w[5 10])

      submit_writing(count: 11)
      expect(response).to have_http_status(:unprocessable_content)
      expect(novel.novel_writing_tasks).to be_empty

      expect do
        submit_writing(writing_prompt: "保持悬念")
      end.to have_enqueued_job(Novels::WritingJob)
      expect(response).to have_http_status(:see_other)
      task = Novel.find_by!(title: book_name).novel_writing_tasks.sole
      expect(task).to have_attributes(chapter_count: 5, start_position: 4, status: "pending", prompt: "保持悬念")
      expect(Novels::WritingJob).to have_been_enqueued.with(task.id)
      follow_redirect!
      expect(response.body).to include("等待执行")

      submit_writing(count: 1)
      expect(response).to have_http_status(:unprocessable_content)
      expect(task.novel.novel_writing_tasks.count).to eq(1)
    end

    it "keeps the created task and its targets when enqueueing fails" do
      expect(Novels::WritingJob).to receive(:perform_later).ordered do |task_id|
        expect(novel.novel_writing_tasks.find(task_id)).to be_pending
        false
      end

      submit_writing(count: 1)
      expect(response).to have_http_status(:unprocessable_content)
      task = novel.novel_writing_tasks.sole
      expect(task).to be_failed
      expect(task.target_positions).to eq([ 4 ])
      expect(task.audit_logs.order(:id).pluck(:event)).to eq(%w[queued enqueue_failed])

      expect(Novels::WritingJob).to receive(:perform_later).with(task.id).ordered.and_call_original
      expect { NovelWritingTask.resume!(task) }.to have_enqueued_job(Novels::WritingJob).with(task.id)
      expect(task.reload).to be_pending
      expect(task.target_positions).to eq([ 4 ])
    end

    it "changes only the targeted paragraph and limits the overall follow-up to neighboring chapters" do
      summary = "第4章　井边\n\n他用左手开门。"
      prose = "第四章　井边\r\n\r\n他走向井边。\r\n\r\n他用左手开门。\r\n\r\n井底很暗。"
      @drafts.join("0004_summary.txt").write(summary)
      @drafts.join("0004.txt").binwrite(prose)
      [ 5, 6 ].each do |position|
        @drafts.join("000#{position}_summary.txt").write("第#{position}章　井下\n\n他点了灯。")
        @drafts.join("000#{position}.txt").write("第#{position}章　井下\n\n#{position == 5 ? '他举起灯。' : '灯照出一道裂缝。'}")
      end
      allow(codex).to receive(:review).and_return({})
      expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 4, 5, 6 ], summary_only: true, material: anything)
        .once.and_return({ 4 => [ review_issue("both", "改为右手开门。") ] })
      expect(codex).to receive(:rewrite).with(version: "summary", instruction: "改为右手开门。", context: anything, text: summary)
        .and_return("第4章　井边\n\n他用右手开门。")
      expect(codex).to receive(:rewrite_passages).with(instruction: "改为右手开门。", context: anything,
        passages: { 2 => "他走向井边。", 3 => "他用左手开门。", 4 => "井底很暗。" })
        .and_return([ { "number" => 3, "original" => "他用左手开门。", "text" => "他用右手开门。" } ])
      expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 4, 5 ], summary_only: true,
        material: a_string_including("复核第 4 章", "第6章")).once.and_return({})

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 3) }
      expect(novel.novel_writing_tasks.sole).to be_finished
      expect(novel.chapters.find_by!(position: 4).content).to eq(prose.sub("左手", "右手"))
    end

    it "accepts a chapter at the two-revision limit in every review stage" do
      expect(codex).to receive(:write_summary).with(number: 4, references: anything, context: anything, instruction: "沿井追查").ordered.and_return("第四章　井底\n\n发现井口。")
      expect(codex).to receive(:review).with(stage: "逐章摘要审核", positions: [ 4 ], material: anything).ordered.and_return({})
      expect(codex).to receive(:write_summary).with(number: 5, references: a_string_including("发现井口。"), context: anything, instruction: "沿井追查").ordered.and_return("疑点\n\n时间线矛盾。")
      2.times do
        expect(codex).to receive(:review).with(stage: "逐章摘要审核", positions: [ 5 ], material: anything).ordered.and_return({ 5 => "修正时间线" })
        expect(codex).to receive(:rewrite).with(version: "summary", instruction: "修正时间线", context: anything, text: anything).ordered.and_return("疑点\n\n时间线仍有矛盾。")
      end
      expect(codex).to receive(:review).with(stage: "逐章摘要审核", positions: [ 5 ], material: anything).ordered.and_return({ 5 => "时间线仍有冲突" })
      expect(codex).to receive(:write_content).with(number: 4, context: anything, summary: a_string_including("发现井口。")).ordered.and_return("第四章　井底\n\n他发现了井口。")
      expect(codex).to receive(:review).with(stage: "逐章正文审核", positions: [ 4 ], material: anything).ordered.and_return({})
      expect(codex).to receive(:write_content).with(number: 5, context: anything, summary: a_string_including("时间线仍有矛盾。")).ordered.and_return("第五章　疑点\n\n已有正文。")
      2.times do
        expect(codex).to receive(:review).with(stage: "逐章正文审核", positions: [ 5 ], material: anything).ordered.and_return({ 5 => "调整正文" })
        expect(codex).to receive(:rewrite).with(version: "content", instruction: "调整正文", context: anything, text: anything).ordered.and_return("第五章　疑点\n\n已改写的正文。")
      end
      expect(codex).to receive(:review).with(stage: "逐章正文审核", positions: [ 5 ], material: anything).ordered.and_return({ 5 => "正文仍需调整" })
      3.times do |round|
        expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 4, 5 ], summary_only: true, material: anything).ordered
          .and_return({ 5 => [ review_issue("both", "调整衔接") ] })
        next if round == 2

        expect(codex).to receive(:rewrite).with(version: "summary", instruction: "调整衔接", context: anything, text: anything).ordered.and_return("疑点\n\n最终摘要第 #{round + 1} 版。")
        expect(codex).to receive(:rewrite).with(version: "content", instruction: "调整衔接", context: anything, text: anything).ordered.and_return("第五章　疑点\n\n最终正文第 #{round + 1} 版。")
        expect(codex).to receive(:review).with(stage: "改稿一致性复核", positions: [ 5 ], material: anything).ordered.and_return({})
      end

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 2, writing_prompt: "沿井追查") }
      expect(response).to have_http_status(:see_other)
      task = Novel.find_by!(title: book_name).novel_writing_tasks.sole
      expect(task).to be_finished
      expect(task.started_at).to be_present
      expect(task.finished_at).to be_present
      expect(task.novel.chapters.where(position: 4..).order(:position).pluck(:position)).to eq([ 4, 5 ])
      expect(task.novel.chapters.find_by!(position: 5).content).to end_with("最终正文第 2 版。")
      expect(task.audit_logs.where(position: 5, event: "accepted_after_limit").order(:id).pluck(:phase)).to eq(%w[summary content final_review])
      expect(task.audit_logs.where(event: "rejected")).to be_empty
      follow_redirect!
      expect(response.body).to include("入库 2 章，跳过 0 章")
      expect(response.body).not_to include("拒绝", "时间线仍有冲突")
    end

    it "resumes a failed review without regenerating its saved summary and applies final review changes" do
      expect(codex).to receive(:write_summary).once.and_return("井口\n\n他停在井边。")
      expect(codex).to receive(:review).with(stage: "逐章摘要审核", positions: [ 4 ], material: anything)
        .ordered.and_raise(Novels::LocalCodex::Error, "测试故障")
      expect(codex).to receive(:review).with(stage: "逐章摘要审核", positions: [ 4 ], material: anything).ordered.and_return({})
      expect(codex).to receive(:write_content).ordered.and_return("第四章　井口\n\n他停在井边。")
      expect(codex).to receive(:review).with(stage: "逐章正文审核", positions: [ 4 ], material: anything).ordered.and_return({})
      expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 4 ], summary_only: true, material: anything).ordered
        .and_return({ 4 => [ review_issue("both", "改为他走向井边。") ] })
      expect(codex).to receive(:rewrite).with(version: "summary", instruction: "改为他走向井边。", context: anything, text: anything).ordered.and_return("井口\n\n他走向井边。")
      expect(codex).to receive(:rewrite).with(version: "content", instruction: "改为他走向井边。", context: a_string_including("他走向井边。"), text: anything).ordered
        .and_return("第四章　井口\n\n他走向井边。\n\n**Final note**: The ending was adjusted as requested.")
      expect(codex).to receive(:review).with(stage: "改稿一致性复核", positions: [ 4 ],
        material: a_string_including("摘要\n第4章　井口", "正文\n第四章　井口")).ordered.and_return({})
      expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 4 ], summary_only: true, material: anything).ordered.and_return({})

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 1) }
      task = Novel.find_by!(title: book_name).novel_writing_tasks.sole
      expect(task).to be_failed
      expect(task.novel.chapters.where(position: 4..)).to be_empty

      perform_enqueued_jobs(only: Novels::WritingJob) { NovelWritingTask.resume!(task) }
      expect(task.reload).to be_finished
      expect(task.novel.chapters.where(position: 4..).sole).to have_attributes(
        summary: a_string_including("他走向井边。"), content: "第四章　井口\n\n他走向井边。")
    end

    it "preserves the original prose when the timeline review only requests a clearer summary" do
      original_summary = "第四章　井边\n\n他用左手开门。"
      original_content = "第四章　井边\r\n\r\n他走到井边。\r\n\r\n他用左手开门。\r\n\r\n他向井里望去。"
      @drafts.join("0004_summary.txt").write(original_summary)
      @drafts.join("0004.txt").binwrite(original_content)
      allow(codex).to receive(:review).and_return({})
      expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 4 ], summary_only: true, material: anything)
        .and_return({ 4 => [ review_issue("summary", "调整摘要措辞") ] }, {})
      expect(codex).to receive(:rewrite).with(version: "summary", instruction: "调整摘要措辞", context: anything, text: original_summary)
        .and_return("井边\n\n他打开了门。")

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 1) }
      task = novel.novel_writing_tasks.sole
      expect(task).to be_finished
      expect(novel.chapters.find_by!(position: 4)).to have_attributes(summary: "第4章　井边\n\n他打开了门。", content: original_content)
      expect(task.audit_logs.where(event: "changes_requested").sole.details.fetch("feedback").first.fetch("evidence")).to eq("具体冲突原文")
    end

    it "keeps the previous pair when a plot change produces an inconsistent summary and prose" do
      summary = "第四章　井边\n\n他两次看向井下。"
      prose = "第四章　井边\n\n他看向井下。\n\n他看向井下。"
      @drafts.join("0004_summary.txt").write(summary)
      @drafts.join("0004.txt").write(prose)
      allow(codex).to receive(:review).and_return({})
      expect(codex).to receive(:review).with(stage: "整体审核", positions: [ 4 ], summary_only: true, material: anything)
        .and_return({ 4 => [ review_issue("both", "区分两次察看") ] }, {})
      expect(codex).to receive(:rewrite).with(version: "summary", instruction: "区分两次察看", context: anything, text: summary)
        .and_return("井边\n\n他两次看见井壁。")
      expect(codex).to receive(:rewrite).with(version: "content", instruction: "区分两次察看", context: anything, text: prose)
        .and_return("第四章　井边\n\n他先看见井壁，随后看见水面。")
      expect(codex).to receive(:review).with(stage: "改稿一致性复核", positions: [ 4 ],
        material: a_string_including("他两次看见井壁。", "随后看见水面。")).and_return({ 4 => "第二次看见的东西不同。" })

      perform_enqueued_jobs(only: Novels::WritingJob) { submit_writing(count: 1) }
      task = novel.novel_writing_tasks.sole
      expect(task).to be_finished
      expect(task.audit_logs.where(event: "invalid_revision_ignored", position: 4)).to exist
      expect(novel.chapters.find_by!(position: 4)).to have_attributes(summary: summary, content: prose)
    end

    it "rolls back the whole import and its audit events if one chapter cannot be saved" do
      accepted = { "content_passed" => true, "summary" => "井边\n\n他抵达井边。", "content" => "他抵达了井边。" }
      task = novel.novel_writing_tasks.create!(chapter_count: 2, start_position: 4, phase: :importing,
        progress: { "chapters" => { "4" => accepted, "5" => accepted.except("content") } })

      expect { Novels::WritingJob.perform_now(task.id) }.to raise_error(KeyError)
      expect(task.reload).to be_failed
      expect(novel.chapters.where(position: 4..)).to be_empty
      expect(task.audit_logs.where(event: "imported")).to be_empty
      expect(task.audit_logs.where(event: "failed")).to exist
    end

    it "resumes unfinished scoring, keeps imported chapters on a scoring failure and scores the following chapter" do
      already_scored = novel.chapters.create!(position: 4, title: "已评分", content: "沈砚坐在井边。", score: 8.2)
      failing = novel.chapters.create!(position: 5, title: "待评分", content: "月光照进了窗子。")
      next_chapter = novel.chapters.create!(position: 6, title: "下一章", content: "青鸟从屋檐掠过。")
      task = novel.novel_writing_tasks.create!(chapter_count: 3, start_position: 4, phase: :scoring, status: :failed, progress: {
        chapters: {
          "4" => { imported_chapter_id: already_scored.id, scoring_status: "scored" },
          "5" => { imported_chapter_id: failing.id },
          "6" => { imported_chapter_id: next_chapter.id }
        }
      })
      expect(codex).not_to receive(:score_chapter).with(number: 4, content: anything, context: anything)
      expect(codex).to receive(:score_chapter).with(number: 5, content: anything, context: anything).ordered
        .and_raise(Novels::LocalCodex::InvalidOutput, "评分格式错误。")
      expect(codex).to receive(:score_chapter).with(number: 6, content: anything, context: anything).ordered
        .and_return({ "plot" => 8, "character" => 8, "prose" => 8 })

      perform_enqueued_jobs(only: Novels::WritingJob) { NovelWritingTask.resume!(task) }

      expect(task.reload).to be_finished
      expect(already_scored.reload.score).to eq(8.2)
      expect(failing.reload).to have_attributes(score: nil, score_result: nil)
      expect(next_chapter.reload.score).to eq(8.0)
      expect(task.audit_logs.find_by!(event: "chapter_scoring_failed", position: 5).details).to include("message" => "评分格式错误。")
      expect(task.audit_logs.find_by!(event: "finished").details).to include("imported_count" => 3, "scored_count" => 2, "scoring_failed_count" => 1)
      get novel_browser_writing_task_path(book_name, task)
      expect(response.body).to include("入库 3 章", "已评分 2 章，评分失败 1 章")
    end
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
    include ActiveJob::TestHelper

    let(:author) { Author.create!(name: "测试作者") }
    let(:novel) { Novel.create!(title: book_name, author: author) }
    let(:rewrite_codex) { instance_double(Novels::LocalCodex) }

    before do
      allow(rewrite_codex).to receive(:score_chapter).and_return({ "plot" => 8, "character" => 8, "prose" => 8 })
    end

    def submit_imported_rewrite(position, instruction: "把离开改为守夜。")
      get book_path, params: { status: "imported" }
      form = Nokogiri::HTML(response.body).at_css("#imported-rewrite-#{position} form")
      expect(form.at_css('textarea[name="rewrite_instruction"]')["required"]).to be_nil
      token = form.at_css('input[name="authenticity_token"]')["value"]
      post form["action"], params: { authenticity_token: token, rewrite_instruction: instruction }
    end

    def expect_imported_rewrite(position, instruction: "把离开改为守夜。")
      allow(Novels::LocalCodex).to receive(:new).and_return(rewrite_codex)
      expect(rewrite_codex).to receive(:rewrite).with(version: "content", context: a_string_including("私人设定"),
        text: anything, instruction: instruction) do |context:, **|
        yield(context) if block_given?
        "第#{position}章　模型改了标题\n\n他留在井边守夜。\n\n**Final note**: Changed the ending."
      end
      expect(rewrite_codex).to receive(:summarize_content).with(number: position, content: a_string_including("他留在井边守夜。"),
        context: anything, instruction: anything).and_return("井口\n\n他决定守夜。")
      expect(rewrite_codex).to receive(:review).with(stage: "改稿一致性复核", positions: [ position ],
        material: a_string_including("他留在井边守夜。", "他决定守夜。")).and_return({})
    end

    it "writes both versions into the database and local drafts before scoring the new prose" do
      [ 1, 3, 4, 6, 7, 9, 11, 12 ].each do |position|
        novel.chapters.create!(position: position, title: "前情", summary: ("第#{position}章发生的事" unless position == 6))
      end
      score_result = '{"dimensions":{"plot":5},"final_score":6.2}'
      chapter = novel.chapters.create!(position: 10, title: "井口", content: "他离开了。", summary: "离开井口。", score: 6.2,
        score_result: score_result)
      expect_imported_rewrite(10) do |context|
        expect(context.scan(/第 (\d+) 章摘要/).flatten).to eq(%w[3 4 6 7 9 11])
        expect(context).to include("第 6 章摘要\n暂无摘要", "后一章（仅供衔接）\n第 11 章摘要", "旧稿评分明细\n#{score_result}")
        expect(context).not_to include("第1章发生的事", "第12章发生的事")
      end
      expect(rewrite_codex).to receive(:score_chapter).with(number: 10, content: "第10章　井口\n\n他留在井边守夜。", context: anything) do
        expect(chapter.reload).to have_attributes(score: nil, score_result: nil)
        expect(@drafts.join("0010_summary.txt").read).to end_with(chapter.summary)
        expect(@drafts.join("0010.txt").read).to end_with(chapter.content)
        { "plot" => 9, "character" => 8, "prose" => 8 }
      end

      perform_enqueued_jobs(only: Novels::ChapterRewriteJob) { submit_imported_rewrite(10) }
      expect(response).to have_http_status(:see_other)
      expect(chapter.reload).to have_attributes(content: "第10章　井口\n\n他留在井边守夜。", summary: "第10章　井口\n\n他决定守夜。", score: 8.4)
      expect(JSON.parse(chapter.score_result)).to include("final_score" => 8.4)
      expect(@drafts.join("0010.txt").read).to start_with("status: approved\nupdated: ").and end_with(chapter.content)
      expect(@drafts.join("0010_summary.txt").read).to start_with("status: approved\nupdated: ").and end_with(chapter.summary)
      follow_redirect!
      expect(response.body).to include("重写完成，摘要和正文已写入。", "新评分 8.4 / 10")
    end

    it "keeps the rewritten manuscripts when the new score cannot be computed" do
      chapter = novel.chapters.create!(position: 1, title: "井口", content: "他离开了。", score: 6.2,
        score_result: '{"final_score":6.2}')
      expect_imported_rewrite(1)
      expect(rewrite_codex).to receive(:score_chapter).and_raise(Novels::LocalCodex::InvalidOutput, "评分格式错误。")

      perform_enqueued_jobs(only: Novels::ChapterRewriteJob) { submit_imported_rewrite(1) }

      expect(chapter.reload).to have_attributes(content: "第1章　井口\n\n他留在井边守夜。", score: nil, score_result: nil)
      expect(@drafts.join("0001.txt").read).to end_with(chapter.content)
      follow_redirect!
      expect(response.body).to include("重写完成，摘要和正文已写入。", "评分失败。评分格式错误。")
    end

    it "shows a completed rewrite without polling or actions for legacy scoring states" do
      chapter = novel.chapters.create!(position: 1, title: "井口", content: "他守了一夜。", summary: "他守夜。")
      repository = Novels::SummaryRewrites.new
      task = repository.create(book: book_name, chapter: chapter.position, chapter_id: chapter.id, kind: "imported_rewrite")
      path = novel_browser_imported_rewrite_path(book_name, chapter.position, task.fetch("id"))

      %w[score_failed score_queued scoring].each do |status|
        repository.save(task.merge("status" => status))
        get path
        expect(response.body).to include("重写完成，摘要和正文已写入。")
        expect(response.body).not_to include("重新评分", 'http-equiv="refresh"')
      end

      expect { Rails.application.routes.recognize_path("#{path}/rescore", method: :post) }
        .to raise_error(ActionController::RoutingError)
    end

    it "regenerates duplicated prose from the target and adjacent summaries without sending either old body" do
      repeat = "他伏在井边听风，等了整夜才看见天光。"
      next_body = "他站在沙丘上，盯着路尽头那列带铜铃的马车渐渐驶近。"
      novel.chapters.create!(position: 25, title: "风起", content: "第二十五章　风起\n\n#{repeat}", summary: "他在井边守夜。")
      novel.chapters.create!(position: 27, title: "等车", content: "第二十七章　等车\n\n#{next_body}", summary: "他去沙丘等车。")
      summary = "第26章　风停\n\n他请木匠封井。"
      score_result = '{"overlap":{"chapter_position":25,"ratio":1.0},"final_score":3.0}'
      chapter = novel.chapters.create!(position: 26, title: "风停", content: "第二十六章　风停\n\n#{repeat}", summary: summary, score: 3,
        score_result: score_result)
      allow(Novels::LocalCodex).to receive(:new).and_return(rewrite_codex)
      expect(rewrite_codex).not_to receive(:rewrite)
      expect(rewrite_codex).to receive(:write_content).with(number: 26, context: anything, summary: summary, format_feedback: nil)
        .ordered do |context:, **|
          expect(context).to include("他在井边守夜。", "他去沙丘等车。", "保留木匠出场", "旧稿评分明细\n#{score_result}")
          expect(context).not_to include(repeat, next_body)
          "第二十六章　风停\n\n#{next_body}"
        end
      expect(rewrite_codex).to receive(:write_content).with(number: 26, context: anything, summary: summary,
        format_feedback: a_string_including("正文与第 27 章重复（100%）")).ordered.and_return("第二十六章　风停\n\n天亮之后，他找来木匠封住井口。")
      expect(rewrite_codex).to receive(:summarize_content).once.and_return("风停\n\n他请木匠封井。")
      expect(rewrite_codex).to receive(:review).with(stage: "重写衔接复核", positions: [ 26 ],
        material: a_string_including("他在井边守夜。", "他请木匠封井。", "他去沙丘等车。")).once.and_return({})
      perform_enqueued_jobs(only: Novels::ChapterRewriteJob) { submit_imported_rewrite(26, instruction: "保留木匠出场") }

      expect(chapter.reload).to have_attributes(content: "第26章　风停\n\n天亮之后，他找来木匠封住井口。", score: 8.0)
    end

    it "diagnoses a nonduplicate chapter with no instructions and revises only the flagged passage" do
      body = "第一章　井口\r\n他在井边守夜。\r\n\r\n天亮了。"
      score_result = '{"dimensions":{"character":5},"final_score":6.2}'
      chapter = novel.chapters.create!(position: 1, title: "井口", content: body, summary: "他守夜。", score: 6.2,
        score_result: score_result)
      allow(Novels::LocalCodex).to receive(:new).and_return(rewrite_codex)
      plan = { "scope" => "passages", "issues" => [ { "paragraph" => 2, "evidence" => "守夜缺少动机", "feedback" => "交代守夜是为了等人" } ] }
      context = a_string_including("旧稿评分明细\n#{score_result}")
      expect(rewrite_codex).to receive(:diagnose_rewrite).with(number: 1, content: body, context: context,
        passages: { 2 => "他在井边守夜。", 3 => "天亮了。" }).and_return(plan)
      expect(rewrite_codex).not_to receive(:rewrite)
      expect(rewrite_codex).to receive(:rewrite_passages).with(context: context, instruction: a_string_including("交代守夜是为了等人"),
        passages: { 2 => "他在井边守夜。" }).and_return([ { "number" => 2, "original" => "他在井边守夜。", "text" => "他守在井边，等同伴回来。" } ])
      revised = body.sub("他在井边守夜。", "他守在井边，等同伴回来。")
      expect(rewrite_codex).to receive(:summarize_content).with(number: 1, content: revised, context: anything, instruction: anything)
        .and_return("井口\n\n他在井边等同伴。")
      expect(rewrite_codex).to receive(:review).with(stage: "定向改稿复核", positions: [ 1 ],
        material: a_string_including("守夜缺少动机", body, revised)).and_return({})
      perform_enqueued_jobs(only: Novels::ChapterRewriteJob) { submit_imported_rewrite(1, instruction: "") }

      expect(chapter.reload).to have_attributes(content: revised, summary: "第1章　井口\n\n他在井边等同伴。", score: 8.0)
    end

    it "keeps the original when the reader review finds that a diagnosed issue still exists" do
      body = "第一章　井口\n\n他在井边等了一夜。"
      score_result = '{"final_score":6.2}'
      chapter = novel.chapters.create!(position: 1, title: "井口", content: body, summary: "他等了一夜。", score: 6.2,
        score_result: score_result)
      allow(Novels::LocalCodex).to receive(:new).and_return(rewrite_codex)
      expect(rewrite_codex).to receive(:diagnose_rewrite).and_return({ "scope" => "chapter",
        "issues" => [ { "evidence" => "整章缺少行动", "feedback" => "让角色做出决定" } ] })
      expect(rewrite_codex).to receive(:rewrite).with(version: "content", text: body, context: anything,
        instruction: a_string_including("让角色做出决定")).and_return("第一章　井口\n\n他站在井边等到天亮。")
      expect(rewrite_codex).to receive(:summarize_content).and_return("井口\n\n他等到天亮。")
      expect(rewrite_codex).to receive(:review).with(stage: "定向改稿复核", positions: [ 1 ], material: anything)
        .and_return({ 1 => "仍未做出决定。" })
      expect(rewrite_codex).not_to receive(:score_chapter)

      perform_enqueued_jobs(only: Novels::ChapterRewriteJob) { submit_imported_rewrite(1, instruction: "") }

      expect(chapter.reload).to have_attributes(content: body, summary: "他等了一夜。", score: BigDecimal("6.2"), score_result: score_result)
      expect(@drafts.join("0001.txt")).not_to exist
      follow_redirect!
      expect(response.body).to include("改稿复核未通过", "仍未做出决定")
    end

    it "keeps the existing files, summary and score when both rewrite attempts leave the prose unchanged" do
      body = "第一章　井口\n\n他在井边等了一夜。"
      chapter = novel.chapters.create!(position: 1, title: "井口", content: body, summary: "他等了一夜。", score: 6.2)
      original_file = @drafts.join("0001_summary.txt").read
      allow(Novels::LocalCodex).to receive(:new).and_return(rewrite_codex)
      expect(rewrite_codex).to receive(:rewrite).twice do |context:, **|
        expect(context).not_to include("旧稿评分明细")
        body
      end
      expect(rewrite_codex).not_to receive(:summarize_content)
      expect(rewrite_codex).not_to receive(:score_chapter)

      perform_enqueued_jobs(only: Novels::ChapterRewriteJob) { submit_imported_rewrite(1) }

      expect(chapter.reload).to have_attributes(content: body, summary: "他等了一夜。", score: BigDecimal("6.2"))
      expect(@drafts.join("0001_summary.txt").read).to eq(original_file)
      expect(@drafts.join("0001.txt")).not_to exist
      follow_redirect!
      expect(response.body).to include("正文未发生实质变化")
    end

    it "leaves the database and original body intact when the local summary changes during rewriting" do
      chapter = novel.chapters.create!(position: 3, title: "井口", content: "详细正文", score: 6.2)
      allow(Novels::LocalCodex).to receive(:new).and_return(rewrite_codex)
      expect(rewrite_codex).to receive(:rewrite).and_return("第三章　井口\n\n他等了一夜。")
      expect(rewrite_codex).to receive(:summarize_content) do
        @drafts.join("0003_summary.txt").write("作者在生成期间新写的摘要")
        "井口\n\n他守了一夜。"
      end
      expect(rewrite_codex).to receive(:review).and_return({})
      expect(rewrite_codex).not_to receive(:score_chapter)

      perform_enqueued_jobs(only: Novels::ChapterRewriteJob) { submit_imported_rewrite(3) }
      expect(chapter.reload).to have_attributes(content: "详细正文", summary: nil, score: BigDecimal("6.2"))
      expect(@drafts.join("0003.txt").read).to eq("详细正文")
      expect(@drafts.join("0003_summary.txt").read).to eq("作者在生成期间新写的摘要")
      follow_redirect!
      expect(response.body).to include("本地稿件已变更或无法写入")
    end

    it "lists and reads database copies independently of local chapter files" do
      novel.chapters.create!(position: 1, title: "数据库章名", content: "数据库正文<script>example</script>", summary: "数据库摘要", score: 7)
      novel.chapters.create!(position: 5, title: "只在数据库中", content: "本地无文件的正文", content_short: "数据库精简正文")
      another_novel = Novel.create!(title: "其他小说", author: author)
      another_novel.chapters.create!(position: 6, title: "其他小说的章节", content: "其他小说正文")
      @drafts.join("0001.txt").write("编辑器里的正文")

      get book_path, params: { status: "imported" }
      page = Nokogiri::HTML(response.body)
      tabs = page.css('nav[aria-label="章节状态"] a').map(&:text)
      expect(tabs).to eq([ "已入库 (2)", "草稿 (1)", "已审核 (0)" ])
      expect(page.at_css('a[aria-current="page"]').text).to eq("已入库 (2)")
      expect(page.css(".chapter-row strong").map(&:text)).to eq(%w[只在数据库中 数据库章名])
      expect(page.css(".chapter-row .chapter-number").map(&:text)).to eq(%w[0005 0001])
      expect(page.css(".chapter-row .chapter-score").map(&:text)).to eq([ "评分 —", "评分 7.0" ])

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
        expect(page.css('.chapter-statuses a').map(&:text)).to eq([ "已入库 (2)", "草稿 (1)", "已审核 (1)" ])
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
    let(:codex) { instance_double(Novels::LocalCodex) }

    before do
      allow(Novels::LocalCodex).to receive(:new).and_return(codex)
    end

    def submit_rewrite_form(selector, fields = {})
      form = Nokogiri::HTML(response.body).at_css(selector)
      hidden = form.css("input[type=hidden][name]").to_h { |input| [ input["name"], input["value"] ] }
      post form["action"], params: hidden.merge(fields)
    end

    def generate_candidate(path = first_chapter_path, instruction: "缩短摘要")
      get path
      perform_enqueued_jobs(only: Novels::ManuscriptRewriteJob) do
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
      allow(codex).to receive(:rewrite).and_raise(Novels::LocalCodex::Error, "本地 Codex 生成超时。")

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
    let(:codex) { instance_double(Novels::LocalCodex) }

    before { allow(Novels::LocalCodex).to receive(:new).and_return(codex) }

    def chapter_actions
      get first_chapter_path
      Nokogiri::HTML(response.body).css(".manuscript-actions form button").map { |button| button.text.strip }
    end

    def generation_fields(path = first_chapter_path)
      get path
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
      perform_enqueued_jobs(only: Novels::ContentGenerationJob)

      get progress_path
      expect(response).to redirect_to(content_path)
      expect(content.binread.force_encoding(Encoding::UTF_8)).to match(/\Astatus: draft\r\nupdated: [^\r]+\+08:00\r\n\r\n第一章　少一声\r\n\r\n他推开门。\r\n\z/)
      expect(summary.read).to eq(approved_summary)
      expect(chapter_actions).to be_empty
    end

    it "retries a copied chapter and passes only a short excerpt of the preceding prose" do
      header = "status: approved\nupdated: 2026-12-04T18:30:00+08:00\n\n"
      previous_body = "沈砚放下井绳，提灯走下潮湿的青石阶。一层薄雾贴着井壁，灯火在风里颤了几下，井底静得能听见鞋底磨过青苔。\n\n鱼跃出水面。"
      summary.write(header + "第一章　石阶\n\n他进井查看水痕。")
      content.write(header + "第一章　石阶\n\n#{previous_body}")
      @drafts.join("0002_summary.txt").write("第二章　集市\n\n他去城里买绳。")
      next_path = novel_browser_chapter_path(book_name, "0002")
      next_generation_path = novel_browser_content_generations_path(book_name, "0002")
      fields = generation_fields(next_path)
      expect(codex).to receive(:write_content).with(number: "0002", context: anything, summary: anything).ordered do |context:, **|
        expect(context).to include("他进井查看水痕。", "鱼跃出水面。")
        expect(context).not_to include("沈砚放下井绳")
        "第二章　集市\n\n#{previous_body}"
      end
      expect(codex).to receive(:write_content).with(number: "0002", context: anything, summary: anything,
        format_feedback: "第 2 章正文与第 1 章重复（100%）。").ordered.and_return("第二章　集市\n\n他带着钱去集市买绳。")

      perform_enqueued_jobs(only: Novels::ContentGenerationJob) { post next_generation_path, params: fields }
      expect(@drafts.join("0002.txt").read).to start_with("status: draft").and include("他带着钱去集市买绳。")
    end

    it "leaves the manuscript empty if both attempts have the wrong chapter number" do
      fields = generation_fields
      wrong_body = "第二章　井下\n\n他听见了水声。"
      expect(codex).to receive(:write_content).with(number: "0001", context: anything, summary: anything).ordered.and_return(wrong_body)
      expect(codex).to receive(:write_content).with(number: "0001", context: anything, summary: anything,
        format_feedback: "应生成第 1 章，正文标题却是第 2 章。").ordered.and_return(wrong_body)

      perform_enqueued_jobs(only: Novels::ContentGenerationJob) { post generation_path, params: fields }
      follow_redirect!
      expect(response.body).to include("应生成第 1 章，正文标题却是第 2 章。")
      expect(content).not_to exist
    end

    it "rejects an obsolete summary submission and preserves content written during generation" do
      fields = generation_fields
      summary.write(summary.read + "\n作者补充。")
      post generation_path, params: fields
      expect(response).to have_http_status(:conflict)

      allow(codex).to receive(:write_content) do
        content.write("作者先写入的正文。")
        "第一章　少一声\n\n生成的正文。"
      end
      fields = generation_fields
      perform_enqueued_jobs(only: Novels::ContentGenerationJob) { post generation_path, params: fields }
      follow_redirect!
      expect(response.body).to include("正文已写入")
      expect(content.read).to eq("作者先写入的正文。")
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
      imported_header = "status: approved\nupdated: #{chapter.created_at.to_time.getlocal('+08:00').iso8601}\n\n"
      expect(content.read).to eq(imported_header + body)
      expect(summary.read).to eq(imported_header + "他下了井。")
      expect(short.read).to eq(approved_header + "他看到光。")
      follow_redirect!
      expect(response.body).to include("已入库", "发布状态：未发布")
      expect do
        post import_path, params: fields
      end.not_to change { novel.chapters.count }
      expect(response).to have_http_status(:conflict)
      expect(chapter.reload.updated_at).to eq(chapter.created_at)
    end

    it "keeps existing imported content and publication metadata when an old import form is submitted" do
      author = Author.create!(name: "已有作者")
      novel = Novel.create!(title: book_name, author: author)
      published_at = 1.day.ago.change(usec: 0)
      content.write(approved_header + body)
      fields = import_fields
      chapter = novel.chapters.create!(position: 1, title: "旧章名", content: "旧正文", summary: "旧摘要",
        content_short: "旧精简正文", status: :published, published_at: published_at)
      summary.delete

      post import_path, params: fields
      expect(response).to have_http_status(:conflict)
      expect(chapter.reload).to have_attributes(title: "旧章名", content: "旧正文", summary: "旧摘要",
        content_short: "旧精简正文", status: "published", published_at: published_at)
      expect(novel.reload.author).to eq(author)
      expect(novel.chapters.count).to eq(1)
      get content_path
      expect(response.body).to include("已入库", "发布状态：已发布")
      expect(response.body).not_to include("修改正文", "更新入库")
    end

    it "locks both local versions and rejects old rewrite and apply forms after import" do
      content.write(approved_header + body)
      novel = Novel.create!(title: book_name, author: Author.create!(name: "作者"))
      storage = Novels::SummaryRewrites.new
      forms = %w[summary content].map do |version|
        source = version == "summary" ? summary : content
        path = novel_browser_chapter_path(book_name, "0001", version: version)
        get path
        rewrite = Nokogiri::HTML(response.body).at_css("#manuscript-rewrite-dialog form")
        manuscript = Novels::Library.new.read_manuscript(source.realpath)
        task = storage.create(book: book_name, chapter: "0001", version: version, original: manuscript.text, revision: manuscript.revision)
        storage.save(task.merge("status" => "ready", "candidate" => "候选稿"))
        preview_path = novel_browser_manuscript_rewrite_path(book_name, "0001", version, task.fetch("id"))
        get preview_path
        apply = Nokogiri::HTML(response.body).at_css('form[action$="/apply"]')
        [ path, preview_path, rewrite, apply ]
      end
      chapter = novel.chapters.create!(position: 1, title: "已入库版", content: body)
      original_files = [ summary.read, content.read ]

      forms.each do |path, preview_path, rewrite, apply|
        get path
        expect(response.body).to include("已入库")
        expect(Nokogiri::HTML(response.body).at_css(".manuscript-actions, #manuscript-rewrite-dialog")).to be_nil

        get preview_path
        expect(response.body).to include("候选稿仅供查看")
        expect(Nokogiri::HTML(response.body).at_css('form[action$="/apply"]')).to be_nil

        [ rewrite, apply ].each do |form|
          fields = form.css("input[type=hidden][name]").to_h { |input| [ input["name"], input["value"] ] }
          post form["action"], params: fields.merge(rewrite_instruction: "旧页面提交")
          expect(response).to have_http_status(:conflict)
        end
      end
      expect([ summary.read, content.read ]).to eq(original_files)
      expect(chapter.reload.content).to eq(body)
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
      summary_body = "## 第 1 章：**井边**\r\n\r\n他听到响声。"
      summary.binwrite("\uFEFF#{summary_body}")
      fields = import_fields

      post import_path, params: fields
      expect(response).to redirect_to(content_path)
      chapter = Novel.find_by!(title: book_name).chapters.find_by!(position: 1)
      expect(chapter.title).to eq("井边")
      expect(chapter.summary).to eq(summary_body)
      stamp = chapter.created_at.to_time.getlocal("+08:00").iso8601
      expect(summary.binread).to eq("\uFEFFstatus: approved\r\nupdated: #{stamp}\r\n\r\n#{summary_body}".b)
    end

    it "preserves publication when the same manuscript is submitted again" do
      content.write(approved_header + body)
      fields = import_fields
      post import_path, params: fields
      chapter = Novel.find_by!(title: book_name).chapters.find_by!(position: 1)
      published_at = 1.day.ago.change(usec: 0)
      chapter.update!(status: :published, published_at: published_at)

      post import_path, params: fields
      expect(response).to have_http_status(:conflict)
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
