class NovelBrowserController < ActionController::Base
  CHAPTER_STATUSES = { "draft" => "草稿", "approved" => "已通过审核" }.freeze
  CHAPTERS_PER_PAGE = 20

  layout "novel_browser"
  before_action :prevent_caching
  before_action :load_book, except: :index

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

  def load_book
    @book = library.find_book(params[:book])
    head :not_found unless @book
  end

  def library
    @library ||= NovelBrowser::Library.new
  end
end
