module Novels
  class ContentGenerationJob < ApplicationJob
    queue_as :default

    def perform(id)
      repository = Novels::SummaryRewrites.new
      task = repository.find(id)
      return unless task && task["kind"] == "content" && task["status"] == "queued"

      repository.save(task.merge("status" => "running"))
      library = Novels::Library.new
      book = library.find_book(task.fetch("book"))
      chapter = book&.chapters&.find { |entry| entry.number == task.fetch("chapter") }
      Novels::ChapterImport.ensure_unimported!(task.fetch("book"), task.fetch("chapter"))
      summary = library.read_manuscript(chapter.files["summary"]) if chapter
      unless summary&.content_revision == task.fetch("revision") && library.content_vacant?(chapter)
        raise Novels::LocalCodex::Error, "摘要已修改或正文已有内容，请刷新章节查看。"
      end

      earlier = earlier_chapters(library, book, chapter.number.to_i)
      text = ChapterContent.generate(LocalCodex.new, number: chapter.number,
        context: writing_context(library, book, earlier[earlier.keys.max]), summary: summary.text, references: earlier.transform_values(&:last))

      result = Novels::ChapterImport.with_unimported(book.name, chapter.number) do
        library.save_generated_content(chapter, revision: task.fetch("revision"), text: text)
      end
      case result
      when :saved
        repository.save(task.merge("status" => "saved"))
      when :conflict
        raise Novels::LocalCodex::Error, "生成期间摘要已修改或正文已写入，请刷新章节查看。"
      when :write_failed
        raise Novels::LocalCodex::Error, "无法保存正文，请检查稿件目录的写入权限。"
      end
    rescue Novels::LocalCodex::Error, Novels::ChapterImport::AlreadyImported => error
      repository.save(task.merge("status" => "failed", "error" => error.message))
    rescue StandardError
      if task
        repository.save(task.merge("status" => "failed", "error" => "正文生成中断，请返回摘要页重新生成。"))
      end
      raise
    end

    private

    def writing_context(library, book, previous)
      context = book.documents.filter_map do |key, path|
        text = library.read(path)&.slice(0, 2_000)
        "#{Novels::Library::DOCUMENTS.fetch(key).last}\n#{text}" if text.present?
      end
      context << ChapterContent.previous_context(*previous) if previous
      context.join("\n\n")
    end

    def earlier_chapters(library, book, position)
      chapters = book.chapters.take_while { |entry| entry.number.to_i < position }.filter_map do |entry|
        next unless entry.status == "approved"

        content = library.read_manuscript(entry.files["content"])
        next unless ChapterImport.eligible?(content)

        [ entry.number.to_i, [ library.read_manuscript(entry.files["summary"])&.text, content.text ] ]
      end.to_h
      return chapters unless ChapterImport.local_database?

      Chapter.for_novel_title(book.name).where(position: ...position).where.not(content: nil)
        .pluck(:position, :summary, :content).each do |number, summary, content|
          chapters[number] = [ summary, content ] if content.present?
        end
      chapters
    end
  end
end
