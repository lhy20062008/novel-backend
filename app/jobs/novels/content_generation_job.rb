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

      text = Novels::LocalCodex.new.write_content(number: chapter.number,
        context: writing_context(library, book, chapter), summary: summary.text)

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

    def writing_context(library, book, chapter)
      context = book.documents.filter_map do |key, path|
        text = library.read(path)&.slice(0, 2_000)
        "#{Novels::Library::DOCUMENTS.fetch(key).last}\n#{text}" if text.present?
      end
      previous = book.chapters.reverse_each.find { |entry| entry.number < chapter.number && entry.status == "approved" }
      manuscript = library.read_manuscript(previous.files["content"]) if previous
      context << "前一篇已定稿正文的末尾\n#{manuscript.text.last(1_500)}" if manuscript&.status == "approved"
      context.join("\n\n")
    end
  end
end
