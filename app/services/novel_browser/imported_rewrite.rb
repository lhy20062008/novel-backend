require "digest"
require "set"

module NovelBrowser
  class ImportedRewrite
    HIGH_OVERLAP = 0.6
    DEFAULT_INSTRUCTION = "保留章名、既定情节、人物视角和设定。优先解决本章最影响阅读的不足，删掉无实质推进的重复段落，" \
      "让关键行动推动情节，用具体选择和对白体现人物动机。保留合理悬念和有效段落。"

    def self.revision(chapter)
      Digest::SHA256.hexdigest([ chapter.content, chapter.summary ].to_json)
    end

    def initialize(library:, book:, chapter:)
      @library = library
      @book = book
      @chapter = chapter
      @codex = LocalCodex.new
      @number = format("%04d", chapter.position)
    end

    def rewrite!(instruction, revision:)
      verify_revision!(revision)
      if Library.word_count(@chapter.content.to_s).zero?
        raise LocalCodex::Error, "这章暂无可重写的正文。"
      end

      local = @book.chapters.find { |draft| draft.number == @number }
      revisions = %w[content summary].index_with { |version| @library.read_manuscript(local&.files&.[](version))&.revision }
      original = normalized_body(@chapter.content)
      baseline = strongest_overlap(original)
      regenerated = baseline && baseline.ratio >= HIGH_OVERLAP
      if regenerated
        content = regenerate_content(instruction, local)
      else
        content, diagnosed_issues = rewrite_content(instruction.presence, original, baseline)
      end
      summary = normalize(@codex.summarize_content(number: @chapter.position, content: content,
        context: story_context, instruction: "原摘要仅供参照，以新版正文实际发生的情节为准。"), "摘要")
      verify_rewrite!(content, summary, diagnosed_issues, regenerated: regenerated)

      at = Time.current
      @library.with_rewritten_manuscripts(@book, number: @number, revisions: revisions, texts: { "content" => content, "summary" => summary }, at: at) do |write_files|
        @chapter.with_lock do
          verify_revision!(revision)
          @chapter.update!(content: content, summary: summary, score: nil, updated_at: at)
          write_files.call
        end
      end
      self.class.revision(@chapter)
    end

    def rescore!(revision:)
      verify_revision!(revision)
      score = @codex.score_chapter(number: @chapter.position, content: @chapter.content, context: story_context)
      score = adjusted_score(score)
      @chapter.with_lock do
        verify_revision!(revision)
        raise LocalCodex::Error, "章节评分无法保存。" unless @chapter.update_columns(score: score)
      end
      score
    end

    private

    def regenerate_content(instruction, local)
      summary = @chapter.summary.presence || @library.read_manuscript(local&.files&.[]("summary"))&.text.presence
      summary ||= "第#{@chapter.position}章　#{@chapter.title}\n\n本章暂无摘要，请结合大纲和相邻章安排本章事件。"
      context = [ story_context, "当前章名：#{@chapter.title}。前章摘要用于接续，后章摘要用于确定本章止点。" \
        "从本章摘要的关键行动或选择写出新场景，避免重述相邻章已发生的事，也不要提前写到后章的情节。",
        ("作者补充\n#{instruction}" if instruction.present?) ].compact.join("\n\n")
      references = @chapter.novel.chapters.where(position: ..(@chapter.position + 1))
        .where.not(position: @chapter.position).where.not(content: nil).order(:position).pluck(:position, :content)
      correction = nil
      2.times do
        begin
          prose = @codex.write_content(number: @chapter.position, context: context, summary: summary, format_feedback: correction)
          content = normalize(prose, "正文")
          match = ManuscriptOverlap.strongest(normalized_body(content), references)
          return content unless match && match.ratio >= HIGH_OVERLAP

          correction = "正文与第 #{match.position} 章重复（#{(match.ratio * 100).round}%），请改写成独立的新场景。"
        rescue LocalCodex::InvalidOutput => error
          correction = error.message
        end
      end
      raise LocalCodex::Error, "按摘要重新生成两次仍未通过检查。#{correction}"
    end

    def rewrite_content(instruction, original, baseline)
      context = [ story_context, "原摘要\n#{@chapter.summary}" ]
      diagnosed_issues = nil
      if instruction.nil?
        passages = ManuscriptPassages.new(@chapter.content)
        plan = @codex.diagnose_rewrite(number: @chapter.position, content: @chapter.content, context: context.join("\n\n"),
          passages: passages.paragraphs)
        raise LocalCodex::Error, "未诊断出有明确原文依据的问题，已保留原稿。" if plan.fetch("scope") == "none"

        diagnosed_issues = plan.fetch("issues").map do |issue|
          prefix = "第 #{issue['paragraph']} 段，" if issue["paragraph"]
          "#{prefix}依据：#{issue.fetch('evidence')}。改法：#{issue.fetch('feedback')}"
        end.join("\n")
        instruction = "#{DEFAULT_INSTRUCTION}\n只处理以下已定位的问题。\n#{diagnosed_issues}"
        if plan.fetch("scope") == "passages"
          numbers = plan.fetch("issues").map { |issue| issue.fetch("paragraph") }.uniq
          content = rewrite_selected_passages(passages, numbers, instruction, context.join("\n\n"), original, baseline)
          return [ content, diagnosed_issues ]
        end
      end

      correction = nil
      2.times do
        prose = @codex.rewrite(version: "content", text: @chapter.content, context: context.join("\n\n"),
          instruction: [ instruction, correction ].compact.join("\n"))
        content = normalize(prose, "正文")
        correction = rewrite_problem(content, original, baseline)
        return [ content, diagnosed_issues ] unless correction
      end
      raise LocalCodex::Error, "重写两次仍未通过检查。#{correction}"
    end

    def rewrite_selected_passages(passages, numbers, instruction, context, original, baseline)
      selected = passages.paragraphs.slice(*numbers)
      correction = nil
      2.times do
        patches = @codex.rewrite_passages(instruction: [ instruction, correction ].compact.join("\n"), context: context, passages: selected)
        content = passages.apply(patches, numbers: numbers)
        correction = content ? rewrite_problem(content, original, baseline) : "请按原编号返回这 #{numbers.size} 个段落的有效替换。"
        return content unless correction
      end
      raise LocalCodex::Error, "局部改稿两次仍未通过检查。#{correction}"
    end

    def verify_rewrite!(content, summary, diagnosed_issues, regenerated:)
      material = "第 #{@chapter.position} 章\n新版摘要\n#{summary}\n新版正文\n#{content}"
      stage = "改稿一致性复核"
      if regenerated
        stage = "重写衔接复核"
        material = "#{story_context}\n\n#{material}"
      elsif diagnosed_issues
        stage = "定向改稿复核"
        material = "诊断指出的问题\n#{diagnosed_issues}\n\n原正文\n#{@chapter.content}\n\n#{story_context}\n\n#{material}"
      end
      feedback = @codex.review(stage: stage, positions: [ @chapter.position ], material: material)[@chapter.position]
      raise LocalCodex::Error, "改稿复核未通过。#{feedback}" if feedback
    end

    def rewrite_problem(content, original, baseline)
      text = normalized_body(content)
      overlap = strongest_overlap(text)
      if overlap && (overlap.ratio >= 0.9 || (baseline && overlap.ratio >= 0.6 && baseline.ratio - overlap.ratio < 0.15))
        return "正文与第 #{overlap.position} 章重复（#{(overlap.ratio * 100).round}%），请改写成独立的新场景。"
      end
      "正文未发生实质变化，请改写人物行动、叙述或对白。" if text == original
    end

    def verify_revision!(revision)
      return if self.class.revision(@chapter) == revision

      raise LocalCodex::Error, "数据库里的摘要或正文已发生改动，请刷新后重试。"
    end

    def normalize(text, label)
      manuscript = ManuscriptNotes.clean(text)
      title, _, body = manuscript.partition("\n")
      unless title.present? && body.present? && (label == "摘要" || Library.chapter_title(title))
        raise LocalCodex::InvalidOutput, "模型返回的#{label}缺少章名或有效内容。"
      end
      if label == "正文" && Library.chapter_position(title) != @chapter.position
        raise LocalCodex::InvalidOutput, "模型返回的正文标题应为第 #{@chapter.position} 章。"
      end
      if label == "摘要" && body.strip.length > Library::MAX_SUMMARY_LENGTH
        raise LocalCodex::Error, "模型返回的摘要超过 #{Library::MAX_SUMMARY_LENGTH} 字。"
      end

      "第#{@chapter.position}章　#{@chapter.title}\n\n#{body.strip}"
    rescue ManuscriptNotes::Contaminated
      raise LocalCodex::InvalidOutput, "模型返回的#{label}包含说明文字。"
    end

    def story_context
      @story_context ||= begin
        documents = @book.documents.filter_map do |key, path|
          text = @library.read(path)&.slice(0, 2_000)
          "#{Library::DOCUMENTS.fetch(key).last}\n#{text}" if text.present?
        end
        nearby = @chapter.novel.chapters.where(position: [ @chapter.position - 1, @chapter.position + 1 ]).order(:position)
        summaries = nearby.pluck(:position, :summary).filter_map do |position, summary|
          "第 #{position} 章摘要\n#{summary.first(600)}" if summary.present?
        end
        (documents + summaries).join("\n\n")
      end
    end

    def adjusted_score(score)
      match = strongest_overlap(normalized_body(@chapter.content))
      return [ score, 3.0 ].min if match&.exact

      overlap = match&.ratio || 0
      return [ score, 4.0 ].min if overlap >= 0.9

      deduction = { 0.6 => 1.8, 0.4 => 1.2, 0.3 => 0.7 }.find { |threshold, _| overlap >= threshold }&.last || 0
      [ score - deduction, 0 ].max.round(1)
    end

    def strongest_overlap(text)
      earlier = @chapter.novel.chapters.where("position < ?", @chapter.position).where.not(content: nil).order(:position).pluck(:position, :content)
      ManuscriptOverlap.strongest(text, earlier)
    end

    def normalized_body(content)
      ManuscriptOverlap.normalized_body(content)
    end
  end
end
