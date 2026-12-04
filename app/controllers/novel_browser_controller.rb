class NovelBrowserController < ActionController::Base
  CHAPTER_STATUSES = { "draft" => "草稿", "approved" => "已通过审核" }.freeze
  CHAPTERS_PER_PAGE = 20

  layout "novel_browser"
  self.allow_forgery_protection = true
  self.forgery_protection_origin_check = true
  before_action :prevent_caching
  before_action :require_approval_session, only: :approve_manuscript
  protect_from_forgery with: :exception, only: :approve_manuscript
  before_action :load_book, except: :index
  rescue_from ActionController::InvalidAuthenticityToken do
    render plain: "请刷新章节页面后再提交审核。", status: :unprocessable_content
  end

  def index
    @books = library.books
  end

  def book
    @statuses = CHAPTER_STATUSES
    @status = @statuses.key?(params[:status]) ? params[:status] : "draft"
    by_status = @book.chapters.group_by(&:status)
    @counts = @statuses.keys.index_with { |status| by_status.fetch(status, []).size }
    @page_count = [ (@counts.fetch(@status) + CHAPTERS_PER_PAGE - 1) / CHAPTERS_PER_PAGE, 1 ].max
    @page = (Integer(params[:page], exception: false) || 1).clamp(1, @page_count)
    @chapters = by_status.fetch(@status, []).slice((@page - 1) * CHAPTERS_PER_PAGE, CHAPTERS_PER_PAGE)
  end

  def chapter
    index = @book.chapters.index { |chapter| chapter.number == params[:number] }
    @version = params.fetch(:version, "summary")
    @versions = NovelBrowser::Library::VERSIONS
    return head :not_found unless index && @versions.key?(@version)

    @chapter = @book.chapters.fetch(index)
    chapter_index = @book.chapters.take(index).count { |chapter| chapter.status == @chapter.status }
    @directory_page = chapter_index / CHAPTERS_PER_PAGE + 1
    @previous = @book.chapters[index - 1] if index.positive?
    @next = @book.chapters[index + 1]
    @manuscript = library.read_manuscript(@chapter.files[@version])
  end

  def approve_manuscript
    chapter = @book.chapters.find { |entry| entry.number == params[:number] }
    version = params[:version]
    label = NovelBrowser::Library::VERSIONS[version]
    return head :not_found unless chapter && label

    case library.approve_manuscript(chapter, version: version, revision: params[:revision])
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
    @text = library.read(@book.documents[document])
    head :not_found unless @text
  end

  private

  def prevent_caching
    response.headers["Cache-Control"] = "no-store"
  end

  def require_approval_session
    return if session.enabled?

    render plain: "请重启 Rails 服务，然后刷新章节页面再提交审核。", status: :service_unavailable
  end

  def load_book
    @book = library.find_book(params[:book])
    head :not_found unless @book
  end

  def library
    @library ||= NovelBrowser::Library.new
  end
end
