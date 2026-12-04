class NovelSummaryBatchJob < ApplicationJob
  MAX_CHAPTERS = 20
  REFERENCE_CHAPTERS = 20
  REFERENCE_CHARACTERS = 6_400

  queue_as :default

  def perform(id)
    repository = NovelBrowser::SummaryRewrites.new
    task = repository.find(id)
    return unless queued_batch?(task)

    repository.with_summary_batch_lock(task.fetch("book")) do
      task = repository.find(id)
      next unless queued_batch?(task)

      library = NovelBrowser::Library.new
      book = library.find_book(task.fetch("book"))
      start = task.fetch("chapter")
      count = task.fetch("count")
      outline = library.read(book.documents["outline"]) if book
      imported = Chapter.for_novel_title(book.name) if book && NovelBrowser::ChapterImport.local_database?
      next_number = book&.next_chapter_number(database_position: imported&.maximum(:position))
      unless outline && start == next_number && count.between?(1, MAX_CHAPTERS) && start + count - 1 <= 9_999
        raise NovelBrowser::LocalCodex::Error, "大纲或章节编号已变化，请返回章节目录重新提交。"
      end

      recent = recent_summaries(library, book)
      reference_time = recent.reverse_each.find { |_, manuscript| manuscript.updated }&.last&.updated
      references = recent.map { |number, manuscript| [ number, manuscript.text ] }
      context = "大纲\n#{excerpt(outline, 2_400)}"
      bible = library.read(book.documents["bible"])
      context += "\n\n设定集\n#{excerpt(bible, 1_600)}" if bible.present?
      codex = NovelBrowser::LocalCodex.new
      task = repository.save(task.merge("status" => "running"))

      count.times do |offset|
        number = format("%04d", start + offset)
        text = codex.write_summary(number: number, references: reference_text(references),
          context: context, instruction: task.fetch("instruction"))
        summary = format_summary(number, text)
        save_summary(library, book, number, summary, reference_time, imported: imported)
        references = (references + [ [ number, summary ] ]).last(REFERENCE_CHAPTERS)
        task = task.merge("generated" => task.fetch("generated") + [ number ])
        repository.save(task)
      end

      repository.save(task.except("instruction").merge("status" => "saved"))
    end
  rescue NovelBrowser::LocalCodex::Error => error
    repository.save(task.except("instruction").merge("status" => "failed", "error" => error.message))
  rescue StandardError
    if task
      repository.save(task.except("instruction").merge("status" => "failed", "error" => "摘要生成中断，请查看已生成的章节。"))
    end
    raise
  end

  private

  def queued_batch?(task)
    task && task["kind"] == "summary_batch" && task["status"] == "queued"
  end

  def recent_summaries(library, book)
    book.chapters.reverse_each.lazy.filter_map do |chapter|
      manuscript = library.read_manuscript(chapter.files["summary"])
      [ chapter.number, manuscript ] if manuscript&.text.present?
    end.take(REFERENCE_CHAPTERS).force.reverse
  end

  def reference_text(references)
    return "暂无历史摘要。" if references.empty?

    budget = REFERENCE_CHARACTERS / references.size
    references.map { |number, summary| "[#{number}]\n#{excerpt(summary, budget)}" }.join("\n\n")
  end

  def excerpt(text, limit)
    return text if text.length <= limit

    half = (limit - 12) / 2
    "#{text.first(half)}\n…（中间节选）…\n#{text.last(half)}"
  end

  def format_summary(number, text)
    title, _, body = text.partition("\n")
    title = title.sub(/\A\#{1,6}\s+/, "").sub(NovelBrowser::Library::BOOK_TITLE, '\1').strip
    unless title.length.between?(1, 80) && body.present?
      raise NovelBrowser::LocalCodex::Error, "第 #{number.to_i} 章缺少章名或摘要内容。"
    end

    "第#{number.to_i}章　#{title}\n\n#{body.strip}"
  end

  def save_summary(library, book, number, text, reference_time, imported:)
    occupied = imported && Chapter.uncached { imported.where(position: number.to_i..).exists? }
    result = occupied ? :conflict : library.save_generated_summary(book, number: number, text: text, reference_time: reference_time)
    case result
    when :conflict
      raise NovelBrowser::LocalCodex::Error, "章节目录已变化，已停止生成第 #{number.to_i} 章。"
    when :write_failed
      raise NovelBrowser::LocalCodex::Error, "无法保存第 #{number.to_i} 章摘要，请检查稿件目录。"
    end
  end
end
