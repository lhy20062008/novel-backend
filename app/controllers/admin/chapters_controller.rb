module Admin
  class ChaptersController < BaseController
    VERSIONS = { "content" => [ "正文", :content ], "summary" => [ "摘要", :summary ],
      "short" => [ "精简正文", :content_short ] }.freeze

    self.allow_forgery_protection = true
    protect_from_forgery with: :exception, only: :publish
    before_action :load_novel

    def index
      load_chapters
    end

    def show
      @versions = VERSIONS
      @version = params.fetch(:version, "content")
      selected = @versions[@version]
      return head :not_found unless selected

      @chapter = @novel.chapters.find(params[:id])
      @version_label, column = selected
      @text = @chapter.public_send(column)
      @word_count = NovelBrowser::Library.word_count(@text.to_s)
      @list_page = list_page_for(@chapter)
    end

    def publish
      chapter = @novel.chapters.find(params[:id])
      published = chapter.with_lock do
        chapter.published? || chapter.update(status: :published, published_at: Time.current)
      end

      if published
        page = list_page_for(chapter)
        redirect_to admin_novel_chapters_path(@novel, page: page > 1 ? page : nil), status: :see_other
      else
        @publication_error = if chapter.errors[:content].any?
          "《#{chapter.title}》暂无正文，无法发布。"
        else
          chapter.errors.full_messages.to_sentence
        end
        load_chapters
        render :index, status: :unprocessable_content
      end
    end

    private

    def load_novel
      @novel = Novel.find(params[:novel_id])
    end

    def load_chapters
      @chapters = paginate(@novel.chapters.order(position: :desc))
        .select(:id, :position, :display_number, :title, :status, :published_at, :updated_at)
    end

    def list_page_for(chapter)
      @novel.chapters.where("position > ?", chapter.position).count / PER_PAGE + 1
    end
  end
end
