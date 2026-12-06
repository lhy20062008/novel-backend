require "digest"
require "set"

class NovelBrowserController < ActionController::Base
  CHAPTER_STATUSES = { "draft" => "草稿", "approved" => "已审核", "imported" => "已入库" }.freeze
  IMPORTED_VERSIONS = { "summary" => :summary, "content" => :content, "short" => :content_short }.freeze
  CHAPTERS_PER_PAGE = 20
  MANUSCRIPT_WRITES = %i[
    approve_manuscript create_manuscript_rewrite apply_manuscript_rewrite discard_manuscript_rewrite
    create_content_generation create_summary_batch import_chapter create_writing_task resume_writing_task
    create_imported_rewrite rescore_imported_rewrite
  ].freeze

  layout "novel_browser"
  helper_method :novel_browser_asset, :writing_duration
  self.allow_forgery_protection = true
  self.forgery_protection_origin_check = true
  before_action :prevent_caching
  before_action :require_manuscript_session, only: MANUSCRIPT_WRITES
  protect_from_forgery with: :exception, only: MANUSCRIPT_WRITES
  before_action :load_book, except: %i[index summary_batch writing_task resume_writing_task]
  before_action :load_chapter, only: %i[
    create_manuscript_rewrite manuscript_rewrite apply_manuscript_rewrite discard_manuscript_rewrite
    create_content_generation content_generation import_chapter
  ]
  before_action :load_rewrite, only: %i[manuscript_rewrite apply_manuscript_rewrite discard_manuscript_rewrite]
  before_action :load_imported_rewrite_chapter, only: %i[create_imported_rewrite imported_rewrite rescore_imported_rewrite]
  before_action :load_imported_rewrite, only: %i[imported_rewrite rescore_imported_rewrite]
  rescue_from NovelBrowser::ChapterImport::AlreadyImported do |error|
    render plain: error.message, status: :conflict
  end
  rescue_from ActionController::InvalidAuthenticityToken do
    render plain: "请刷新章节页面后再提交。", status: :unprocessable_content
  end

  def index
    @books = library.books
  end

  def book
    @statuses = CHAPTER_STATUSES
    @status = @statuses.key?(params[:status]) ? params[:status] : "draft"
    @imported_available = NovelBrowser::ChapterImport.local_database?
    positions = imported_positions
    unimported = @book.unimported_chapters(positions)
    by_status = unimported.reverse_each.group_by(&:status)
    @counts = @statuses.keys.index_with { |status| by_status.fetch(status, []).size }
    @counts["imported"] = positions.size
    @page_count = [ (@counts.fetch(@status) + CHAPTERS_PER_PAGE - 1) / CHAPTERS_PER_PAGE, 1 ].max
    @page = (Integer(params[:page], exception: false) || 1).clamp(1, @page_count)
    offset = (@page - 1) * CHAPTERS_PER_PAGE
    @chapters = if @status == "imported"
      @imported_available ? imported_chapters.order(position: :desc).offset(offset).limit(CHAPTERS_PER_PAGE).select(:position, :display_number, :title, :status, :score) : []
    else
      by_status.fetch(@status, []).slice(offset, CHAPTERS_PER_PAGE)
    end
    @summary_batch_start = @book.next_chapter_number(database_position: positions.max)
    @summary_batch_max = [ NovelSummaryBatchJob::MAX_CHAPTERS, 10_000 - @summary_batch_start ].min
    if @imported_available && @book.documents.key?("outline")
      @writing_positions = @book.writing_positions(positions, limit: NovelWritingTask::MAX_CHAPTERS)
    end
  end

  def writing_log
    return head :not_found unless NovelBrowser::ChapterImport.local_database?

    @writing_tasks = writing_tasks.order(id: :desc)
  end

  def create_writing_task
    count = params[:count].presence || NovelWritingTask::DEFAULT_CHAPTERS
    task = NovelWritingJob.start!(book_name: @book.name, count: Integer(count.to_s, 10, exception: false),
      prompt: params[:writing_prompt].to_s.strip)
    redirect_to novel_browser_writing_task_path(@book.name, task), status: :see_other
  rescue NovelBrowser::LocalCodex::Error => error
    render plain: error.message, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid
    render plain: "无法创建任务，请检查章数和补充提示词（最多 2,000 字）。", status: :unprocessable_content
  end

  def writing_task
    return head :not_found unless NovelBrowser::ChapterImport.local_database?

    @writing_task = writing_tasks.find_by(id: params[:id])
    head :not_found unless @writing_task
  end

  def writing_audit_logs
    return head :not_found unless NovelBrowser::ChapterImport.local_database?

    @writing_task = writing_tasks.find_by(id: params[:id])
    return head :not_found unless @writing_task

    @audit_logs = @writing_task.audit_logs.order(:id)
  end

  def resume_writing_task
    return head :not_found unless NovelBrowser::ChapterImport.local_database?

    task = writing_tasks.find_by(id: params[:id])
    return head :not_found unless task

    NovelWritingJob.resume!(task)
    redirect_to novel_browser_writing_task_path(params[:book], task), status: :see_other
  rescue NovelBrowser::LocalCodex::Error => error
    render plain: error.message, status: :unprocessable_content
  end

  def imported_chapter
    unless NovelBrowser::ChapterImport.local_database?
      return render plain: "查看已入库章节需要连接本机 PostgreSQL。", status: :service_unavailable
    end

    @version = params.fetch(:version, "content")
    column = IMPORTED_VERSIONS[@version]
    return head :not_found unless column

    chapters = imported_chapters
    @chapter = chapters.find_by(position: params[:position])
    return head :not_found unless @chapter

    @text = @chapter.public_send(column)
    @directory_page = chapters.where("position > ?", @chapter.position).count / CHAPTERS_PER_PAGE + 1
    @previous = chapters.where("position < ?", @chapter.position).order(position: :desc).pick(:position)
    @next = chapters.where("position > ?", @chapter.position).order(:position).pick(:position)
  end

  def create_imported_rewrite
    instruction = params[:rewrite_instruction].to_s.strip
    if instruction.length > 2_000
      return render plain: "重写意见最多 2,000 字。", status: :unprocessable_content
    end
    unless @chapter.content.present?
      return render plain: "这章暂无可重写的正文。", status: :unprocessable_content
    end
    return render plain: "重写任务需要使用本机 Redis。", status: :service_unavailable unless NovelBrowser::SummaryRewrites.local_queue?

    task = rewrites.create(book: @book.name, chapter: @chapter.position, chapter_id: @chapter.id,
      kind: "imported_rewrite", instruction: instruction, revision: NovelBrowser::ImportedRewrite.revision(@chapter))
    raise ActiveJob::EnqueueError unless NovelImportedRewriteJob.perform_later(task.fetch("id"))

    redirect_to novel_browser_imported_rewrite_path(@book.name, @chapter.position, task.fetch("id")), status: :see_other
  rescue RedisClient::Error, ActiveJob::EnqueueError
    render_enqueue_failure(task)
  end

  def imported_rewrite
    @directory_page = imported_chapters.where("position > ?", @chapter.position).count / CHAPTERS_PER_PAGE + 1
  end

  def rescore_imported_rewrite
    return head :conflict unless @imported_rewrite["status"] == "score_failed"
    return render plain: "重新评分需要使用本机 Redis。", status: :service_unavailable unless NovelBrowser::SummaryRewrites.local_queue?

    rewrites.save(@imported_rewrite.merge("status" => "score_queued"))
    raise ActiveJob::EnqueueError unless NovelImportedRewriteJob.perform_later(@imported_rewrite.fetch("id"))

    redirect_to novel_browser_imported_rewrite_path(@book.name, @chapter.position, @imported_rewrite.fetch("id")), status: :see_other
  rescue RedisClient::Error, ActiveJob::EnqueueError
    rewrites.save(@imported_rewrite)
    render_enqueue_failure(nil)
  end

  def create_summary_batch
    return head :not_found unless @book.documents.key?("outline")
    unless NovelBrowser::SummaryRewrites.local_queue?
      return render plain: "批量生成摘要需要使用本机 Redis。", status: :service_unavailable
    end

    count = Integer(params[:count].to_s, 10, exception: false)
    unless count&.between?(1, NovelSummaryBatchJob::MAX_CHAPTERS)
      return render plain: "每次只能生成 1–#{NovelSummaryBatchJob::MAX_CHAPTERS} 章摘要。", status: :unprocessable_content
    end

    database_position = imported_chapters.maximum(:position) if NovelBrowser::ChapterImport.local_database?
    start = @book.next_chapter_number(database_position: database_position)
    return render plain: "章节编号已变化，请刷新后重新提交。", status: :conflict unless params[:start_number].to_s == start.to_s
    return render plain: "新章节编号不能超过 9999。", status: :unprocessable_content if start + count - 1 > 9_999

    instruction = params[:summary_batch_prompt].to_s.strip
    return render plain: "补充提示词不能超过 2,000 字。", status: :unprocessable_content if instruction.length > 2_000

    task = rewrites.create(book: @book.name, chapter: start, kind: "summary_batch", count: count,
      instruction: instruction, generated: [])
    raise ActiveJob::EnqueueError unless NovelSummaryBatchJob.perform_later(task.fetch("id"))

    redirect_to novel_browser_summary_batch_path(@book.name, task.fetch("id")), status: :see_other
  rescue RedisClient::Error, ActiveJob::EnqueueError
    render_enqueue_failure(task)
  end

  def summary_batch
    @summary_batch = rewrites.find(params[:batch])
    return head :not_found unless @summary_batch&.values_at("book", "kind") == [ params[:book], "summary_batch" ]

    @generated_summaries = library.read_batch_summaries(params[:book], @summary_batch.fetch("generated"))
  end

  def chapter
    index = @book.chapters.index { |chapter| chapter.number == params[:number] }
    @version = params.fetch(:version, "summary")
    @versions = NovelBrowser::Library::VERSIONS
    return head :not_found unless index && @versions.key?(@version)

    @chapter = @book.chapters.fetch(index)
    positions = imported_positions
    position = @chapter.number.to_i
    @chapter_imported = positions.include?(position)
    if @chapter_imported
      @directory_status = "imported"
      chapter_index = positions.count { |imported| imported > position }
    else
      @directory_status = @chapter.status
      chapter_index = @book.chapters.drop(index + 1).count do |chapter|
        chapter.status == @chapter.status && !positions.include?(chapter.number.to_i)
      end
    end
    @directory_page = chapter_index / CHAPTERS_PER_PAGE + 1
    @previous = @book.chapters[index - 1] if index.positive?
    @next = @book.chapters[index + 1]
    @manuscript = library.read_manuscript(@chapter.files[@version])
    @can_generate_content = !@chapter_imported && @version == "summary" && @manuscript&.text.present? && library.content_vacant?(@chapter)
    if @chapter_imported
      @import_state = :imported
      @chapter_publication_status = imported_chapters.where(position: position).pick(:status) if @version == "content"
    elsif @version == "content" && NovelBrowser::ChapterImport.eligible?(@manuscript)
      if NovelBrowser::ChapterImport.local_database?
        @import_state = :new_chapter
      else
        @import_state = :unavailable
      end
    end
  end

  def import_chapter
    unless NovelBrowser::ChapterImport.local_database?
      return render plain: "入库需要连接本机 PostgreSQL。", status: :service_unavailable
    end

    chapter_import.import!(revision: params[:revision])
    redirect_to novel_browser_chapter_path(@book.name, @chapter.number, version: "content"), status: :see_other
  rescue NovelBrowser::ChapterImport::MetadataNotUpdated => error
    render plain: error.message, status: :internal_server_error
  rescue NovelBrowser::ChapterImport::StaleManuscript, ActiveRecord::RecordNotUnique => error
    message = error.is_a?(NovelBrowser::ChapterImport::StaleManuscript) ? error.message : "入库记录已有更新，请刷新后重试。"
    render plain: message, status: :conflict
  rescue ActiveRecord::RecordInvalid
    render plain: "本章入库失败，请检查小说、作者和章节资料。", status: :unprocessable_content
  end

  def approve_manuscript
    chapter = @book.chapters.find { |entry| entry.number == params[:number] }
    version = params[:version]
    label = NovelBrowser::Library::VERSIONS[version]
    return head :not_found unless chapter && label

    result = NovelBrowser::ChapterImport.with_unimported(@book.name, chapter.number) do
      library.approve_manuscript(chapter, version: version, revision: params[:revision])
    end
    case result
    when :approved
      redirect_to novel_browser_chapter_path(@book.name, chapter.number, version: version == "summary" ? nil : version), status: :see_other
    when :conflict
      render plain: "#{label}已被修改，请返回并刷新页面，重新审核后再提交。", status: :conflict
    when :not_approvable
      render plain: "只有带有效文件头且包含内容的草稿可以审核通过。", status: :unprocessable_content
    when :write_failed
      render plain: "未能保存审核状态，请检查稿件目录的写入权限。", status: :internal_server_error
    when :not_found
      head :not_found
    end
  end

  def document
    document = params[:document]
    @label = NovelBrowser::Library::DOCUMENTS.dig(document, 1)
    text = library.read(@book.documents[document])
    return head :not_found unless text

    @markdown = Commonmarker.to_html(text, options: {
      extension: { table: true, tasklist: true, strikethrough: true, autolink: true },
      render: { unsafe: false, escape: true }
    }, plugins: { syntax_highlighter: nil })
  end

  def create_content_generation
    NovelBrowser::ChapterImport.ensure_unimported!(@book.name, @chapter.number)
    unless NovelBrowser::SummaryRewrites.local_queue?
      return render plain: "生成正文需要使用本机 Redis。", status: :service_unavailable
    end

    summary = library.read_manuscript(@chapter.files["summary"])
    unless summary&.text.present? && library.content_vacant?(@chapter)
      return render plain: "只有摘要有内容且正文为空时，才可以生成正文。", status: :unprocessable_content
    end
    return render plain: "摘要已有改动，请刷新页面。", status: :conflict unless summary.content_revision == params[:revision]

    task = rewrites.create(book: @book.name, chapter: @chapter.number, kind: "content", revision: summary.content_revision)
    raise ActiveJob::EnqueueError unless NovelContentGenerationJob.perform_later(task.fetch("id"))

    redirect_to novel_browser_content_generation_path(@book.name, @chapter.number, task.fetch("id")), status: :see_other
  rescue RedisClient::Error, ActiveJob::EnqueueError
    render_enqueue_failure(task)
  end

  def content_generation
    @generation = rewrites.find(params[:generation])
    unless @generation && @generation.values_at("book", "chapter", "kind") == [ @book.name, @chapter.number, "content" ]
      return head :not_found
    end

    if @generation["status"] == "saved"
      redirect_to novel_browser_chapter_path(@book.name, @chapter.number, version: "content"), status: :see_other
    end
  end

  def create_manuscript_rewrite
    NovelBrowser::ChapterImport.ensure_unimported!(@book.name, @chapter.number)
    instruction = params[:rewrite_instruction].to_s.strip
    unless instruction.length.between?(1, 2_000)
      return render plain: "请输入 1–2,000 字的改稿指令。", status: :unprocessable_content
    end
    unless NovelBrowser::SummaryRewrites.local_queue?
      return render plain: "改稿任务需要使用本机 Redis。", status: :service_unavailable
    end

    version = params[:version]
    manuscript = library.read_manuscript(@chapter.files[version])
    return head :not_found unless manuscript&.rewritable?(version)
    label = NovelBrowser::Library::VERSIONS.fetch(version)
    return render plain: "#{label}已有改动，请刷新页面。", status: :conflict unless manuscript.revision == params[:revision]

    context = %w[bible outline].filter_map { |key| library.read(@book.documents[key])&.slice(0, 2_000) }
    if version == "content"
      summary = library.read_manuscript(@chapter.files["summary"])&.text&.slice(0, 2_000)
      context.unshift("本章摘要\n#{summary}") if summary.present?
    end
    task = rewrites.create(book: @book.name, chapter: @chapter.number, version: version, revision: manuscript.revision,
      original: manuscript.text, instruction: instruction, context: context.join("\n\n"))
    raise ActiveJob::EnqueueError unless NovelManuscriptRewriteJob.perform_later(task.fetch("id"))

    redirect_to novel_browser_manuscript_rewrite_path(@book.name, @chapter.number, version, task.fetch("id")), status: :see_other
  rescue RedisClient::Error, ActiveJob::EnqueueError
    render_enqueue_failure(task)
  end

  def manuscript_rewrite
    @chapter_imported = imported_positions.include?(@chapter.number.to_i)
  end

  def apply_manuscript_rewrite
    return head :conflict unless @rewrite["status"] == "ready"

    result = NovelBrowser::ChapterImport.with_unimported(@book.name, @chapter.number) do
      library.apply_rewrite(@chapter, version: @version, revision: @rewrite.fetch("revision"), candidate: @rewrite.fetch("candidate"))
    end
    case result
    when :updated
      rewrites.save(@rewrite.merge("status" => "applied").except("context"))
      redirect_to @rewrite_back_path, status: :see_other
    when :conflict
      @apply_error = "原#{@rewrite_label}已被修改。候选稿仍可查看，请返回#{@rewrite_label}页重新生成。"
      render :manuscript_rewrite, status: :conflict
    when :write_failed
      @apply_error = "无法保存候选稿，请检查稿件目录的写入权限。"
      render :manuscript_rewrite, status: :internal_server_error
    when :not_found
      head :not_found
    end
  end

  def discard_manuscript_rewrite
    return head :conflict unless %w[ready failed].include?(@rewrite["status"])

    rewrites.save(@rewrite.except("candidate", "original", "context", "instruction").merge("status" => "discarded"))
    redirect_to @rewrite_back_path, status: :see_other
  end

  private

  def writing_duration(task)
    return "—" unless task.started_at

    seconds = [ ((task.finished_at || Time.current) - task.started_at).to_i, 0 ].max
    hours, remainder = seconds.divmod(3_600)
    minutes, seconds = remainder.divmod(60)
    parts = []
    parts << "#{hours} 小时" if hours.positive?
    parts << "#{minutes} 分" if hours.positive? || minutes.positive?
    parts << "#{seconds} 秒"
    parts.join(" ")
  end

  def writing_tasks
    NovelWritingTask.where(novel_id: Novel.where(title: params[:book]).select(:id))
  end

  def imported_chapters
    Chapter.for_novel_title(@book.name)
  end

  def imported_positions
    return Set.new unless NovelBrowser::ChapterImport.local_database?

    imported_chapters.pluck(:position).to_set
  end

  def chapter_import
    NovelBrowser::ChapterImport.new(library: library, book: @book, chapter: @chapter)
  end

  def render_enqueue_failure(task)
    message = "无法提交本机任务，请确认 Redis 已启动。"
    if task
      rewrites.save(task.except("original", "context", "instruction").merge("status" => "failed", "error" => message))
    end
    render plain: message, status: :service_unavailable
  end

  def novel_browser_asset(filename)
    digest = Digest::SHA256.file(Rails.public_path.join(filename)).hexdigest.slice(0, 12)
    "/#{filename}?v=#{digest}"
  end

  def prevent_caching
    response.headers["Cache-Control"] = "no-store"
  end

  def require_manuscript_session
    return if session.enabled?

    render plain: "请重启 Rails 服务，然后刷新章节页面再提交。", status: :service_unavailable
  end

  def load_book
    @book = library.find_book(params[:book])
    head :not_found unless @book
  end

  def library
    @library ||= NovelBrowser::Library.new
  end

  def rewrites
    @rewrites ||= NovelBrowser::SummaryRewrites.new
  end

  def load_chapter
    @chapter = @book.chapters.find { |entry| entry.number == params[:number] }
    head :not_found unless @chapter
  end

  def load_rewrite
    @version = params[:version]
    @rewrite = rewrites.find(params[:rewrite])
    unless @rewrite && @rewrite.values_at("book", "chapter", "kind") == [ @book.name, @chapter.number, nil ] &&
        @rewrite.fetch("version", "summary") == @version
      return head :not_found
    end

    @rewrite_label = NovelBrowser::Library::VERSIONS.fetch(@version)
    @rewrite_back_path = novel_browser_chapter_path(@book.name, @chapter.number, version: @version == "summary" ? nil : @version)
  end

  def load_imported_rewrite_chapter
    return head :not_found unless NovelBrowser::ChapterImport.local_database?

    @chapter = imported_chapters.find_by(position: params[:position])
    head :not_found unless @chapter
  end

  def load_imported_rewrite
    @imported_rewrite = rewrites.find(params[:rewrite])
    unless @imported_rewrite&.values_at("book", "chapter_id", "kind") == [ @book.name, @chapter.id, "imported_rewrite" ]
      head :not_found
    end
  end
end
