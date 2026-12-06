module NovelBrowser
  class ChapterScoring
    WEIGHTS = { "plot" => 4, "character" => 3, "prose" => 3 }.freeze
    OVERLAP_DEDUCTIONS = { 0.6 => 1.8, 0.4 => 1.2, 0.3 => 0.7 }.freeze

    def self.call(chapter_id:)
      new(Chapter.find(chapter_id)).call
    end

    def initialize(chapter)
      @chapter = chapter
    end

    def call
      revision = @chapter.manuscript_revision
      if Library.word_count(@chapter.content.to_s).zero?
        raise LocalCodex::Error, "这章暂无可评分的正文。"
      end

      dimensions = LocalCodex.new.score_chapter(number: @chapter.position, content: @chapter.content, context: scoring_context)
      base_score = WEIGHTS.sum { |dimension, weight| dimensions.fetch(dimension) * weight }.fdiv(10).round(1)
      match = strongest_overlap
      score = adjusted_score(base_score, match)
      result = {
        dimensions: dimensions, base_score: base_score,
        overlap: match && { chapter_position: match.position, ratio: match.ratio, exact: match.exact },
        deduction: (base_score - score).round(1), final_score: score
      }

      @chapter.with_lock do
        verify_revision!(revision)
        unless @chapter.update_columns(score: score, score_result: result.to_json)
          raise LocalCodex::Error, "章节评分无法保存。"
        end
      end
      score
    end

    private

    def earlier_chapters
      @chapter.novel.chapters.where(position: ...@chapter.position)
    end

    def scoring_context
      library = Library.new
      book = library.find_book(@chapter.novel.title)
      documents = book&.documents.to_h.filter_map do |key, path|
        text = library.read(path)&.first(2_000)
        "#{Library::DOCUMENTS.fetch(key).last}\n#{text}" if text.present?
      end
      summaries = earlier_chapters.order(position: :desc).limit(5).pluck(:position, :summary).reverse.map do |position, summary|
        "第 #{position} 章摘要\n#{summary.presence&.first(600) || '暂无摘要'}"
      end
      (documents + summaries).join("\n\n")
    end

    def strongest_overlap
      text = ManuscriptOverlap.normalized_body(@chapter.content)
      references = earlier_chapters.where.not(content: nil).order(:position).pluck(:position, :content)
      ManuscriptOverlap.strongest(text, references)
    end

    def adjusted_score(base_score, match)
      return [ base_score, 3.0 ].min if match&.exact

      ratio = match&.ratio || 0
      return [ base_score, 4.0 ].min if ratio >= 0.9

      deduction = OVERLAP_DEDUCTIONS.find { |threshold, _| ratio >= threshold }&.last || 0
      [ base_score - deduction, 0 ].max.round(1)
    end

    def verify_revision!(revision)
      return if @chapter.manuscript_revision == revision

      raise LocalCodex::Error, "数据库里的摘要或正文已发生改动，请刷新后重试。"
    end
  end
end
