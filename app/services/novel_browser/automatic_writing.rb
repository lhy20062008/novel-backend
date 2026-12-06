module NovelBrowser
  class AutomaticWriting
    MAX_REVISIONS = 2
    MAX_BODY_OVERLAP = 0.6
    SOURCE_VERSIONS = { "summary" => :summary, "content" => :content, "short" => :content_short }.freeze
    class InvalidManuscript < LocalCodex::Error; end
    class InvalidBody < InvalidManuscript
      attr_reader :position

      def initialize(position, message)
        @position = position
        super(message)
      end
    end

    def initialize(task)
      @task = task
      @library = Library.new
      @codex = LocalCodex.new
    end

    def run
      if @task.pending?
        @task.with_lock do
          @task.update!(status: :inprogress, started_at: @task.started_at || Time.current)
          @task.audit!("started")
        end
      end
      book = current_book
      snapshot_sources(book)
      load_context(book) unless @task.phase_importing?
      write_stage("summary") { |position| write_summary(position) } if @task.phase_summary?
      write_stage("content") { |position| write_content(position) } if @task.phase_content?
      review_batch if @task.phase_final_review?
      import_batch
    rescue LocalCodex::Error => error
      fail_task(error.message)
    rescue StandardError => error
      fail_task("自动写作失败，请检查本机服务后继续。", error_class: error.class.name)
      raise
    end

    private

    def positions
      @task.target_positions
    end

    def chapter(position)
      @task.checkpoints.fetch(position.to_s, {})
    end

    def source(position, version)
      @task.progress.fetch("sources").fetch(position.to_s).fetch(version, {})
    end

    def snapshot_sources(book)
      return if @task.progress.key?("sources")

      local = book.chapters.index_by { |entry| entry.number.to_i }
      occupied = @task.novel.chapters.where(position: positions).pluck(:position)
      sources = positions.index_with do |position|
        entry = local[position]
        next {} unless entry && !occupied.include?(position) && chapter(position).empty?

        SOURCE_VERSIONS.keys.filter_map do |version|
          manuscript = @library.read_manuscript(entry.files[version])
          [ version, { text: manuscript.text, revision: manuscript.revision } ] if manuscript
        end.to_h
      end
      @task.with_lock do
        @task.update!(progress: @task.progress.merge("sources" => sources.deep_stringify_keys))
        @task.audit!("sources_captured", details: { positions: positions })
      end
    end

    def load_context(book)
      if (context = @task.progress["context"])
        @context = context.fetch("documents")
        return
      end

      outline = @library.read(book.documents["outline"])
      raise LocalCodex::Error, "自动写作需要可读的大纲。" if outline.blank?

      bible = @library.read(book.documents["bible"])
      @context = "大纲\n#{excerpt(outline, 2_400)}"
      @context += "\n\n设定集\n#{excerpt(bible, 1_600)}" if bible.present?
      @task.update!(progress: @task.progress.merge("context" => { "documents" => @context }))
    end

    def refresh_imported_history
      chapters = @task.novel.chapters
      earlier = chapters.where(position: ...positions.first).order(position: :desc).limit(20)
      within_batch = chapters.where(position: positions.first..(positions.last + 1))
      @imported_history = (earlier.pluck(:position, :summary, :content) + within_batch.pluck(:position, :summary, :content))
        .to_h { |position, summary, content| [ position, { "summary" => summary, "content" => content } ] }
    end

    def skip_imported(position)
      return true if chapter(position)["skipped"]

      imported = Chapter.uncached { @task.novel.chapters.exists?(position: position) }
      return false unless imported

      skip(position, "already_imported")
      true
    end

    def skip(position, reason)
      checkpoint(position, chapter(position).merge("skipped" => reason), "skipped", reason: reason)
    end

    def current_book
      @library.find_book(@task.novel.title) || raise(LocalCodex::Error, "小说目录不存在。")
    end

    def write_stage(version)
      refresh_imported_history
      positions.each do |position|
        next if skip_imported(position)

        entry = chapter(position)
        next if entry["rejected"] || entry["#{version}_passed"]

        if entry[version].nil?
          existing = unless version == "content" && entry["regenerate_body"]
            source(position, version)["text"].presence
          end
          text = existing || yield(position)
          draft = version == "summary" && !existing ? normalize_summary(position, text) : text
          entry = entry.except("regenerate_body") if version == "content"
          checkpoint(position, entry.merge(version => draft), existing ? "existing_manuscript" : "generated", version: version, text: draft)
        end
        review_chapter(position, version)
      end
      advance(version == "summary" ? "content" : "final_review")
    end

    def write_summary(position)
      if (body = source(position, "content")["text"].presence)
        return @codex.summarize_content(number: position, content: body, context: @context, instruction: @task.prompt)
      end

      @codex.write_summary(number: position, references: summary_references(position), context: @context, instruction: @task.prompt)
    end

    def summary_references(position)
      reviewed = @task.checkpoints.filter_map do |number, entry|
        [ number.to_i, entry["summary"] ] if entry["summary_passed"] && !entry["rejected"] && !entry["skipped"] && number.to_i < position
      end.to_h
      imported = @imported_history.select { |number, _| number < position }.transform_values { |entry| entry["summary"] }
      references = reviewed.merge(imported).select { |_, summary| summary.present? }.sort.last(20)
      references.map { |number, summary| "第#{number}章\n#{excerpt(summary, 320)}" }.join("\n\n")
    end

    def write_content(position)
      previous = (positions | @imported_history.keys).select { |number| number < position }.sort.reverse_each.find do |number|
        entry = chapter(number)
        @imported_history[number]&.fetch("content").present? || (entry["content_passed"] && !entry["rejected"] && !entry["skipped"])
      end
      reference = previous_context(previous) if previous
      context = [ @context, reference, "作者补充\n#{@task.prompt}" ].compact.join("\n\n")
      generate_content(position, context)
    end

    def previous_context(position)
      entry = @imported_history[position] || chapter(position)
      summary = entry["summary"]
      content = entry["content"].to_s
      tail_length = [ content.length / 4, 400 ].min
      [ ("前一章摘要\n#{excerpt(summary, 600)}" if summary.present?),
        ("前一章结尾节选，仅供衔接\n#{content.last(tail_length)}" if tail_length.positive?) ].compact.join("\n\n")
    end

    def generate_content(position, context)
      summary = chapter(position).fetch("summary")
      require_body(position, @codex.write_content(number: position, context: context, summary: summary))
    rescue InvalidManuscript, LocalCodex::InvalidOutput => error
      @task.audit!("content_generation_retried", position: position, details: { message: error.message })
      require_body(position, @codex.write_content(number: position, context: context, summary: summary, format_feedback: error.message))
    end

    def review_chapter(position, version)
      loop do
        entry = chapter(position)
        return if entry["rejected"] || entry["#{version}_passed"]

        if (feedback = entry["feedback"])
          rewrite(position, entry, version, feedback)
          next
        end

        references = excerpt(summary_references(position), 2_400)
        review_entry = version == "summary" ? entry.merge("content" => source(position, "content")["text"]) : entry
        material = "#{@context}\n\n前情摘要\n#{references}\n\n#{chapter_material(position, review_entry)}"
        stage = version == "summary" ? "逐章摘要审核" : "逐章正文审核"
        feedback = @codex.review(stage: stage, positions: [ position ], material: material)[position]
        round = entry.fetch("#{version}_round", 0)
        event = if !feedback
          "passed"
        elsif round >= MAX_REVISIONS
          "accepted_after_limit"
        else
          "changes_requested"
        end
        outcome = event == "changes_requested" ? entry.merge("feedback" => feedback) : entry.merge("#{version}_passed" => true)
        checkpoint(position, outcome, event, version: version, feedback: feedback, round: round)
      end
    end

    def rewrite(position, entry, version, feedback)
      context = @context
      context += "\n\n本章摘要\n#{entry.fetch('summary')}" if version == "content"
      current = entry.fetch(version)
      text = validated_revision(position, version, current) do
        candidate = @codex.rewrite(version: version, instruction: feedback, context: context, text: current)
        version == "summary" ? normalize_summary(position, candidate) : require_body(position, candidate)
      end
      round = entry.fetch("#{version}_round", 0) + 1
      updated = entry.except("feedback").merge(version => text, "#{version}_round" => round)
      checkpoint(position, updated, "revised", version: version, round: round, text: text)
    end

    def review_batch
      loop do
        positions.each { |position| skip_imported(position) }
        refresh_imported_history
        revise_batch
        candidates = positions.select do |position|
          entry = chapter(position)
          entry["content_passed"] && !entry["rejected"] && !entry["skipped"]
        end
        break if candidates.empty?

        followup = @task.progress["final_review_followup"]
        review_positions = if followup
          candidates.select { |position| followup.any? { |changed| (position - changed).abs <= 1 } }
        else
          candidates
        end
        break if review_positions.empty?

        material = summary_timeline(candidates)
        if followup
          material = "复核第 #{followup.join('、')} 章上一轮指出的冲突和本轮改稿可能引发的衔接问题。其他章节只作为参照。\n\n#{material}"
        end
        issues = @codex.review(stage: "整体审核", positions: review_positions, summary_only: true, material: material)
        to_revise = []
        @task.with_lock do
          @task.audit!("batch_reviewed", details: { positions: review_positions, issues: issues })
          issues.each do |position, comments|
            entry = chapter(position)
            feedback = comments.uniq
            if entry.fetch("final_round", 0) >= MAX_REVISIONS
              unless entry["final_accepted_after_limit"]
                checkpoint(position, entry.merge("final_accepted_after_limit" => true), "accepted_after_limit", feedback: feedback, round: MAX_REVISIONS)
              end
            else
              checkpoint(position, entry.merge("final_feedback" => feedback), "changes_requested", feedback: feedback)
              to_revise << position
            end
          end
          if to_revise.empty?
            advance("importing")
          else
            @task.update!(progress: @task.progress.merge("final_review_followup" => to_revise))
          end
        end
        return if to_revise.empty?
      end
      advance("importing")
    end

    def summary_timeline(candidates)
      fixed = @imported_history.keys.select do |position|
        position.between?(positions.first - 1, positions.last + 1) && @imported_history[position]["summary"].present?
      end
      fixed = fixed.min_by(20) { |position| candidates.map { |target| (target - position).abs }.min }
      (candidates + fixed).sort.map do |position|
        if fixed.include?(position)
          "已入库第#{position}章（仅供参照）\n#{excerpt(@imported_history.fetch(position).fetch('summary'), 160)}"
        else
          "第#{position}章\n#{excerpt(chapter(position).fetch('summary'), 500)}"
        end
      end.join("\n\n")
    end

    def revise_batch
      positions.each do |position|
        entry = chapter(position)
        feedback = entry["final_feedback"]
        next unless feedback && !entry["skipped"]

        # Persisted feedback from before scoped reviews applied to both files.
        feedback = [ { "target" => "both", "feedback" => feedback } ] if feedback.is_a?(String)
        round = entry.fetch("final_round", 0) + 1
        updated = entry.except("final_feedback").merge("final_round" => round)
        begin
          versions = revise_batch_chapter(position, entry, feedback)
        rescue InvalidManuscript, LocalCodex::InvalidOutput => error
          checkpoint(position, updated, "invalid_revision_ignored", round: round, message: error.message)
          next
        end
        checkpoint(position, updated.merge(versions), "revised", round: round, **versions.symbolize_keys)
      end
    end

    def revise_batch_chapter(position, entry, feedback)
      summary_issues = feedback.select { |issue| %w[summary both].include?(issue.fetch("target")) }
      content_issues = feedback.select { |issue| %w[content both].include?(issue.fetch("target")) }
      versions = {}
      if summary_issues.any?
        context = "#{@context}\n\n#{chapter_material(position, entry)}"
        versions["summary"] = normalize_summary(position, @codex.rewrite(version: "summary",
          instruction: revision_instructions(summary_issues), context: context, text: entry.fetch("summary")))
      end
      if content_issues.any?
        context = "#{@context}\n\n本章摘要\n#{versions.fetch('summary', entry.fetch('summary'))}"
        versions["content"] = revise_final_content(position, entry.fetch("content"), context, content_issues)
      end

      material = chapter_material(position, entry.merge(versions))
      mismatch = @codex.review(stage: "改稿一致性复核", positions: [ position ], material: material)[position]
      raise InvalidManuscript, mismatch if mismatch

      versions
    end

    def revision_instructions(issues)
      issues.map { |issue| issue.fetch("feedback") }.uniq.join("\n").slice(0, 2_000)
    end

    def revise_final_content(position, text, context, issues)
      instruction = revision_instructions(issues)
      revised = revise_paragraphs(text, context, issues) || revise_passages(text, context, instruction)
      return validate_content(position, clean_manuscript(position, revised)) if revised

      require_body(position, @codex.rewrite(version: "content", instruction: instruction, context: context, text: text))
    end

    def revise_passages(text, context, instruction)
      passages = ManuscriptPassages.new(text)
      return if passages.paragraphs.empty?

      patches = @codex.rewrite_passages(instruction: instruction, context: context, passages: passages.paragraphs)
      passages.apply(patches)
    end

    def revise_paragraphs(text, context, issues)
      paragraphs = text.split(/\r?\n[ \t]*\r?\n/).map(&:strip)
      by_paragraph = issues.group_by { |issue| issue["paragraph"] }
      return unless by_paragraph.all? do |paragraph, notes|
        paragraph.present? && !Library.chapter_title(paragraph) && paragraphs.count(paragraph) == 1 &&
          text.scan(paragraph).size == 1 && notes.all? { |issue| issue["target"] == "content" }
      end

      replacements = by_paragraph.map do |paragraph, notes|
        revised = @codex.rewrite_paragraph(instruction: revision_instructions(notes), context: context, text: paragraph)
        return if revised.blank? || revised.match?(/\r?\n[ \t]*\r?\n/) || Library.chapter_title(revised.lines.first) ||
          ManuscriptNotes.contaminated?(revised)

        [ paragraph, revised ]
      end.to_h
      text.gsub(Regexp.union(replacements.keys)) { |paragraph| replacements.fetch(paragraph) }
    end

    def chapter_material(position, entry)
      "第#{position}章\n摘要\n#{entry.fetch('summary')}\n正文\n#{entry['content']}"
    end

    def validated_revision(position, version, current)
      yield
    rescue InvalidManuscript, LocalCodex::InvalidOutput => error
      @task.audit!("invalid_revision_ignored", position: position, details: { version: version, message: error.message })
      current
    end

    def normalize_summary(position, text)
      heading, _, body = clean_manuscript(position, text).partition("\n")
      title = Library.chapter_title(heading) || heading.strip
      unless title.length.between?(1, 80) && body.present?
        raise InvalidManuscript, "第 #{position} 章缺少章名或摘要。"
      end
      body = body.strip
      if body.length > Library::MAX_SUMMARY_LENGTH
        raise InvalidManuscript, "第 #{position} 章的摘要超过 #{Library::MAX_SUMMARY_LENGTH} 字。"
      end

      "第#{position}章　#{title}\n\n#{body}"
    end

    def require_body(position, text)
      lines = text.lines
      heading = lines.first(8).index { |line| Library.chapter_title(line) }
      raise InvalidManuscript, "第 #{position} 章缺少章标题。" unless heading

      manuscript = clean_manuscript(position, lines.drop(heading).join.strip)
      body = manuscript.partition("\n").last
      raise InvalidManuscript, "第 #{position} 章缺少正文内容。" if body.blank?

      validate_content(position, manuscript)
    end

    def validate_content(position, content)
      heading_position = Library.chapter_position(content.lines.first)
      if heading_position && heading_position != position
        raise InvalidBody.new(position, "应生成第 #{position} 章，正文标题却是第 #{heading_position} 章。")
      end

      earlier = @task.novel.chapters.where(position: ...position).where.not(content: nil).order(:position).pluck(:position, :content)
      reviewed = @task.checkpoints.filter_map do |number, entry|
        if number.to_i < position && entry["content_passed"] && !entry["rejected"] && !entry["skipped"] && entry["content"].present?
          [ number.to_i, entry["content"] ]
        end
      end.to_h
      match = ManuscriptOverlap.strongest(ManuscriptOverlap.normalized_body(content), reviewed.merge(earlier.to_h))
      if match && match.ratio >= MAX_BODY_OVERLAP
        raise InvalidBody.new(position, "第 #{position} 章正文与第 #{match.position} 章重复（#{(match.ratio * 100).round}%）。")
      end

      content
    end

    def clean_manuscript(position, text)
      ManuscriptNotes.clean(text)
    rescue ManuscriptNotes::Contaminated
      raise InvalidManuscript, "第 #{position} 章的稿件包含无法安全移除的模型说明。"
    end

    def excerpt(text, limit)
      return text if text.length <= limit

      half = (limit - 3) / 2
      "#{text.first(half)} … #{text.last(half)}"
    end

    def checkpoint(position, entry, event, **details)
      NovelWritingTask.transaction do
        @task.update!(progress: @task.progress.merge("chapters" => @task.checkpoints.merge(position.to_s => entry)))
        @task.audit!(event, position: position, details: details)
      end
    end

    def advance(phase)
      NovelWritingTask.transaction do
        @task.update!(phase: phase)
        @task.audit!("phase_started")
      end
    end

    def import_batch
      book = nil
      imported = Novel.transaction do
        # Match manual imports' lock order: chapter locks before the novel row.
        positions.each { |position| ChapterImport.with_manuscript_lock(@task.novel.title, position) { } }
        @task.novel.with_lock do
          book = current_book
          local = book.chapters.index_by { |entry| entry.number.to_i }
          records = positions.filter_map { |position| import_position(position, local[position]) }
          @task.update!(status: :finished, finished_at: Time.current)
          @task.audit!("finished", details: { imported_count: records.size })
          records
        end
      end
      imported.each { |record, local| sync_imported_files(book, record, local) }
    rescue InvalidBody => error
      @task.reload
      position = error.position
      entry = chapter(position).except("content", "content_passed", "content_round", "feedback", "final_feedback",
        "final_round", "final_accepted_after_limit").merge("regenerate_body" => true)
      @task.transaction do
        checkpoint(position, entry, "import_blocked", message: error.message)
        @task.update!(phase: :content, progress: @task.progress.except("final_review_followup"))
      end
      raise
    end

    def import_position(position, local)
      return if skip_imported(position) || chapter(position)["rejected"]

      changed = SOURCE_VERSIONS.keys.any? do |version|
        @library.read_manuscript(local&.files&.[](version))&.revision != source(position, version)["revision"]
      end
      if changed
        skip(position, "local_manuscript_changed")
        return
      end

      entry = chapter(position)
      content = validate_content(position, clean_manuscript(position, entry.fetch("content")))
      summary = clean_manuscript(position, entry.fetch("summary"))
      attributes = ChapterImport.chapter_attributes(position: position, content: content,
        summary: summary, content_short: source(position, "short")["text"])
      record = @task.novel.chapters.create!(**attributes, position: position, status: :unpublished)
      checkpoint(position, entry.merge("imported_chapter_id" => record.id), "imported", chapter_id: record.id)
      [ record, local ]
    end

    def sync_imported_files(book, record, local)
      %w[summary content].each do |version|
        original = source(record.position, version)
        text = record.public_send(SOURCE_VERSIONS.fetch(version))
        result = if original["revision"]
          @library.stamp_imported_manuscript(local, version: version, revision: original.fetch("revision"),
            imported_at: record.created_at, utc_offset: Time.now.utc_offset, text: text == original["text"] ? nil : text)
        else
          @library.create_imported_manuscript(book, number: format("%04d", record.position), version: version,
            imported_at: record.created_at, utc_offset: Time.now.utc_offset, text: text)
        end
        @task.audit!("manuscript_sync", position: record.position, details: { version: version, result: result })
      end
    end

    def fail_task(message, **details)
      @task.with_lock do
        @task.update!(status: :failed, finished_at: Time.current)
        @task.audit!("failed", details: details.merge(message: message))
      end
    end
  end
end
