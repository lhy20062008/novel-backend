require "digest"
require "fileutils"
require "pathname"
require "stringio"
require "tempfile"
require "time"

module NovelBrowser
  class Library
    class SyncError < StandardError; end

    VERSIONS = { "summary" => "摘要", "content" => "正文", "short" => "精简正文" }.freeze
    MAX_SUMMARY_LENGTH = 800
    DOCUMENTS = { "bible" => [ "story-bible.md", "设定集" ], "outline" => [ "outine.md", "大纲" ] }.freeze
    CHAPTER_FILE = /\A(?!0000)([0-9]{4})(?:_(summary|short))?\.txt\z/
    CHAPTER_NUMBER = /[0-9零〇一二三四五六七八九十百千万两]+/
    BOOK_TITLE = /\A第[[:space:]]*#{CHAPTER_NUMBER}[[:space:]]*章(?:[[:space:]]*[：:][[:space:]]*|[[:space:]]+)(.+)\z/
    CHINESE_DIGITS = "零一二三四五六七八九".chars.each_with_index.to_h.merge("〇" => 0, "两" => 2).freeze
    CHINESE_UNITS = { "十" => 10, "百" => 100, "千" => 1_000 }.freeze
    HEADING_EMPHASIS = /\A(\*{1,3}|_{1,3})(\S.*?\S|\S)\1\z/
    Book = Data.define(:name, :directory, :chapters, :documents) do
      def next_chapter_number(database_position: nil)
        [ chapters.last&.number.to_i, database_position.to_i ].max + 1
      end

      def unimported_chapters(positions)
        chapters.reject { |chapter| positions.include?(chapter.number.to_i) }
      end

      def writing_positions(imported, limit:)
        start = unimported_chapters(imported).first&.number&.to_i || next_chapter_number(database_position: imported.max)
        (start..9_999).lazy.reject { |position| imported.include?(position) }.first(limit)
      end
    end
    Chapter = Data.define(:number, :title, :files, :status)
    Manuscript = Data.define(:text, :status, :updated, :revision) do
      def content_revision
        Digest::SHA256.hexdigest(text)
      end

      def rewritable?(version)
        case version
        when "summary" then status && word_count.positive?
        when "content" then text.present?
        end
      end

      def word_count
        Library.word_count(text)
      end
    end

    def self.word_count(text)
      first_line, _, remainder = text.partition("\n")
      body = chapter_title(first_line) ? remainder : text
      body.gsub(/[[:space:]]/, "").length
    end

    def self.chapter_title(line)
      title = BOOK_TITLE.match(plain_heading(line))&.[](1)
      title&.strip&.sub(HEADING_EMPHASIS, '\\2')
    end

    def self.chapter_position(line)
      number = plain_heading(line)&.match(/\A第[[:space:]]*(#{CHAPTER_NUMBER})[[:space:]]*章(?=[[:space:]：:]|\z)/)&.[](1)
      return unless number
      return number.to_i if number.match?(/\A[0-9]+\z/)

      number.split("万", -1).reduce(0) { |total, section| total * 10_000 + chinese_section(section) }
    end

    def self.chinese_section(section)
      remainder = nil
      total = 0
      section.each_char do |character|
        if (unit = CHINESE_UNITS[character])
          total += (remainder || 1) * unit
          remainder = nil
        else
          remainder = remainder.to_i * 10 + CHINESE_DIGITS.fetch(character) { character.to_i }
        end
      end
      total + remainder.to_i
    end

    def self.plain_heading(line)
      heading = line.to_s
      return unless heading.valid_encoding?

      heading.strip.sub(/\A\#{1,6}[ \t]+(.+?)(?:[ \t]+\#+)?\z/, '\1').sub(HEADING_EMPHASIS, '\2')
    end
    private_class_method :plain_heading, :chinese_section

    def initialize(root: Rails.root.join("novels"))
      candidate = Pathname.new(root)
      @root = candidate.realpath if candidate.lstat.directory?
    rescue Errno::ENOENT, Errno::ENOTDIR
      @root = nil
    end

    def books
      children(@root).filter_map { |path| book_at(path) }.sort_by(&:name)
    end

    def find_book(name)
      directory = book_directory(name)
      book_at(directory) if directory
    end

    def read_batch_summaries(book_name, numbers)
      drafts = book_directory(book_name)&.join("drafts")
      return {} unless safe_path?(drafts, :directory?)

      numbers.each_with_object({}) do |number, summaries|
        next unless /\A(?!0000)[0-9]{4}\z/.match?(number)

        summaries[number] = read_manuscript(drafts.join("#{number}_summary.txt"))&.text
      end
    end

    def read(path)
      open_text(path, &:read)&.scrub
    end

    def read_manuscript(path)
      open_text(path, encoding: "ASCII-8BIT") { |file| manuscript_from(file.read) }
    end

    def approve_manuscript(chapter, version:, revision:)
      path = chapter.files[version]
      open_text(path, encoding: "ASCII-8BIT") do |file|
        next :write_failed unless file.flock(File::LOCK_EX)

        bytes = file.read
        manuscript = manuscript_from(bytes)
        next :approved if manuscript.status == "approved"
        next :conflict unless manuscript.revision == revision
        next :not_approvable unless manuscript.status == "draft" && manuscript.word_count.positive?

        replace_manuscript(path, file, bytes, updated_manuscript(bytes, manuscript, status: "approved"), result: :approved)
      end || :not_found
    end

    def stamp_imported_manuscript(chapter, version:, revision:, imported_at:, utc_offset:, text: nil)
      path = chapter.files[version]
      open_text(path, encoding: "ASCII-8BIT") do |file|
        next :write_failed unless file.flock(File::LOCK_EX)

        bytes = file.read
        manuscript = manuscript_from(bytes)
        next :conflict unless manuscript.revision == revision

        replacement = if manuscript.status && text.nil?
          updated_manuscript(bytes, manuscript, status: "approved", at: imported_at)
        else
          imported_manuscript_bytes(bytes, manuscript, text, imported_at, utc_offset)
        end
        replace_manuscript(path, file, bytes, replacement, result: :approved)
      end || :not_found
    rescue SystemCallError, IOError
      :write_failed
    end

    def with_rewritten_manuscripts(book, number:, revisions:, texts:, at:)
      written = []
      yield -> do
        texts.each do |version, text|
          path = imported_manuscript_path(book, number, version)
          raise SyncError, "无法写入本地稿件目录。" unless path

          write_rewritten_manuscript(path, revisions.fetch(version), text, at, written)
        end
      end
    rescue StandardError
      restore_rewritten_manuscripts(written)
      raise
    end

    def create_imported_manuscript(book, number:, version:, imported_at:, utc_offset:, text:)
      path = imported_manuscript_path(book, number, version)
      return :conflict unless path

      create_manuscript(path, import_header(imported_at, utc_offset, "\n") + text)
      :approved
    rescue Errno::EEXIST
      :conflict
    rescue SystemCallError, IOError
      :write_failed
    end

    def apply_rewrite(chapter, version:, revision:, candidate:)
      path = chapter.files[version]
      open_text(path, encoding: "ASCII-8BIT") do |file|
        next :write_failed unless file.flock(File::LOCK_EX)

        bytes = file.read
        manuscript = manuscript_from(bytes)
        next :conflict unless manuscript.rewritable?(version) && manuscript.revision == revision

        replacement = if manuscript.status
          updated_manuscript(bytes, manuscript, status: "draft", candidate: candidate)
        else
          legacy_draft_content(bytes, candidate)
        end
        replace_manuscript(path, file, bytes, replacement, result: :updated)
      end || :not_found
    end

    def content_vacant?(chapter)
      path = content_path(chapter)
      return false unless path

      path.lstat
      read_manuscript(path)&.text&.blank? == true
    rescue Errno::ENOENT
      true
    rescue Errno::EACCES, Errno::ENOTDIR
      false
    end

    def save_generated_content(chapter, revision:, text:)
      summary = read_manuscript(chapter.files["summary"])
      return :conflict unless summary&.content_revision == revision

      path = content_path(chapter)
      return :conflict unless path

      if path.exist? || path.symlink?
        return open_text(path, encoding: "ASCII-8BIT") do |file|
          next :write_failed unless file.flock(File::LOCK_EX)

          bytes = file.read
          manuscript = manuscript_from(bytes)
          next :conflict unless manuscript.text.blank?

          replacement = if manuscript.status
            updated_manuscript(bytes, manuscript, status: "draft", candidate: text)
          else
            draft_content(text, summary.updated)
          end
          replace_manuscript(path, file, bytes, replacement, result: :saved)
        end || :conflict
      end

      create_draft(path, text, summary.updated)
    rescue Errno::EEXIST
      :conflict
    rescue SystemCallError, IOError
      :write_failed
    end

    def save_generated_summary(book, number:, text:, reference_time:)
      return :conflict unless /\A(?!0000)[0-9]{4}\z/.match?(number) && safe_path?(book.directory, :directory?)

      drafts = book.directory.join("drafts")
      FileUtils.mkdir_p(drafts)
      return :conflict unless safe_path?(drafts, :directory?)

      occupied = drafts.children.any? do |path|
        chapter_number = CHAPTER_FILE.match(path.basename.to_s)&.[](1)
        chapter_number && chapter_number >= number
      end
      return :conflict if occupied

      create_draft(drafts.join("#{number}_summary.txt"), text, reference_time)
    rescue Errno::EEXIST
      :conflict
    rescue SystemCallError, IOError
      :write_failed
    end

    private

    def imported_manuscript_path(book, number, version)
      return unless /\A(?!0000)[0-9]{4}\z/.match?(number) && safe_path?(book.directory, :directory?)

      filename = { "summary" => "#{number}_summary.txt", "content" => "#{number}.txt" }.fetch(version)
      drafts = book.directory.join("drafts")
      FileUtils.mkdir_p(drafts)
      drafts.join(filename) if safe_path?(drafts, :directory?)
    end

    def write_rewritten_manuscript(path, revision, text, at, written)
      if revision
        result = open_text(path, encoding: "ASCII-8BIT") do |file|
          next :write_failed unless file.flock(File::LOCK_EX)

          bytes = file.read
          manuscript = manuscript_from(bytes)
          next :conflict unless manuscript.revision == revision

          replacement = imported_manuscript_bytes(bytes, manuscript, text, at, Time.now.utc_offset)
          result = replace_manuscript(path, file, bytes, replacement, result: :approved)
          written << [ path, bytes, replacement ] if result == :approved
          result
        end
        return if result == :approved
        raise SyncError, "本地稿件已变更或无法写入，请刷新后重试。"
      end

      replacement = (import_header(at, Time.now.utc_offset, "\n") + text).b
      create_manuscript(path, replacement)
      written << [ path, nil, replacement ]
    rescue SystemCallError, IOError
      raise SyncError, "本地稿件已变更或无法写入，请刷新后重试。"
    end

    def restore_rewritten_manuscripts(written)
      written.reverse_each do |path, bytes, replacement|
        restored = open_text(path, encoding: "ASCII-8BIT") do |file|
          next unless file.flock(File::LOCK_EX) && file.read == replacement

          if bytes
            replace_manuscript(path, file, replacement, bytes, result: :restored)
          else
            File.unlink(path)
            :restored
          end
        end
        raise SyncError, "本地稿件未能完整恢复，请核对摘要和正文文件。" unless restored == :restored
      end
    rescue SystemCallError, IOError
      raise SyncError, "本地稿件未能完整恢复，请核对摘要和正文文件。"
    end

    def imported_manuscript_bytes(bytes, manuscript, text, at, utc_offset)
      bom = "\uFEFF".b
      prefix = bytes.start_with?(bom) ? bom : "".b
      newline = bytes.include?("\r\n") ? "\r\n" : "\n"
      header = import_header(at, manuscript.updated&.utc_offset || utc_offset, newline)
      prefix + header.b + (text.nil? ? bytes.delete_prefix(bom) : text.b)
    end

    def book_directory(name)
      children(@root).find { |path| path.basename.to_s == name }
    end

    def create_draft(path, text, reference_time)
      create_manuscript(path, draft_content(text, reference_time))
      :saved
    end

    def create_manuscript(path, bytes)
      Tempfile.create(".manuscript-write-", path.dirname.to_s, binmode: true) do |file|
        file.write(bytes)
        file.fsync
        File.link(file.path, path)
      end
    end

    def import_header(imported_at, utc_offset, newline)
      timestamp = imported_at.to_time.getlocal(utc_offset).iso8601
      [ "status: approved", "updated: #{timestamp}", "", "" ].join(newline)
    end

    def legacy_draft_content(bytes, text)
      newline = bytes.include?("\r\n") ? "\r\n" : "\n"
      manuscript = draft_content(text, nil).gsub(/\r?\n/, newline)
      bytes.start_with?("\uFEFF".b) ? "\uFEFF#{manuscript}" : manuscript
    end

    def content_path(chapter)
      directory = chapter.files["summary"]&.dirname
      directory.join("#{chapter.number}.txt") if safe_path?(directory, :directory?)
    end

    def draft_content(text, reference_time)
      now = Time.now
      now = now.getlocal(reference_time.utc_offset) if reference_time
      "status: draft\nupdated: #{now.iso8601}\n\n#{text}\n"
    end

    def manuscript_from(bytes)
      text = bytes.dup.force_encoding(Encoding::UTF_8).scrub.delete_prefix("\uFEFF")
      stream = StringIO.new(text)
      status, updated = read_header(stream)
      Manuscript.new(text: stream.read, status: status, updated: updated, revision: Digest::SHA256.hexdigest(bytes))
    end

    def updated_manuscript(bytes, manuscript, status:, candidate: nil, at: Time.now)
      status_line, updated_line, body = bytes.split("\n", 3)
      updated = at.to_time.getlocal(manuscript.updated.utc_offset).iso8601
      if candidate
        newline = updated_line.end_with?("\r") ? "\r\n" : "\n"
        text = candidate.gsub(/\r?\n/, newline)
        body = "#{newline}#{text}#{newline}".b
      end
      [
        status_line.sub(/status: (draft|approved)/, "status: #{status}"),
        updated_line.sub(/\Aupdated: [^\r]+/, "updated: #{updated}"),
        body
      ].join("\n")
    end

    def replace_manuscript(path, original, bytes, replacement, result:)
      Tempfile.create(".manuscript-write-", path.dirname.to_s, binmode: true) do |file|
        file.write(replacement)
        file.chmod(original.stat.mode & 0o777)
        file.fsync

        current = open_text(path, encoding: "ASCII-8BIT") do |source|
          source.stat.ino == original.stat.ino && source.stat.dev == original.stat.dev && source.read == bytes
        end
        return :conflict unless current

        File.rename(file.path, path)
      end
      result
    rescue SystemCallError, IOError
      :write_failed
    end

    def book_at(directory)
      return unless safe_path?(directory, :directory?)

      documents = DOCUMENTS.each_with_object({}) do |(key, (filename, _label)), result|
        path = directory.join(filename)
        result[key] = path if safe_path?(path, :file?)
      end
      chapters = chapters_at(directory.join("drafts"))
      return if documents.empty? && chapters.empty? && !safe_path?(directory.join("drafts"), :directory?)

      Book.new(name: directory.basename.to_s, directory: directory, chapters: chapters, documents: documents)
    end

    def chapters_at(directory)
      files_by_number = children(directory).each_with_object({}) do |path, numbers|
        match = CHAPTER_FILE.match(path.basename.to_s)
        next unless match && safe_path?(path, :file?)

        number, version = match.captures
        (numbers[number] ||= {})[version || "content"] = path
      end
      files_by_number.sort.map do |number, files|
        path = files.values_at(*VERSIONS.keys).compact.first
        status, title_line = open_text(path) do |file|
          file_status, = read_header(file)
          [ file_status, file.gets(512)&.strip ]
        end
        content_path = files["content"]
        status = open_text(content_path) { |file| read_header(file).first } if content_path != path
        title = Library.chapter_title(title_line)
        Chapter.new(number: number, title: title, files: files, status: status || "draft")
      end
    end

    def read_header(file)
      start = file.pos
      status = /\Astatus: (draft|approved)\z/.match(file.gets(512).to_s.scrub.chomp)&.[](1)
      updated = parse_updated(file.gets(512).to_s.scrub.chomp) if status
      unless status && updated
        file.seek(start)
        return []
      end

      after_header = file.pos
      file.seek(after_header) unless file.gets(512).to_s.scrub.strip.empty?
      [ status, updated ]
    end

    def parse_updated(line)
      match = /\Aupdated: (\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2}))\z/.match(line)
      Time.iso8601(match[1]) if match
    rescue ArgumentError
      nil
    end

    def children(directory)
      return [] unless safe_path?(directory, :directory?)

      directory.children.reject { |path| path.basename.to_s.start_with?(".") }
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES
      []
    end

    def safe_path?(path, expected_type)
      return false unless @root && path && path.lstat.public_send(expected_type)

      path.realpath == path && (path == @root || path.to_s.start_with?("#{@root}/"))
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES, Errno::ELOOP
      false
    end

    def open_text(path, encoding: "bom|utf-8")
      return unless safe_path?(path, :file?)

      File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK, encoding: encoding) do |file|
        yield file if file.stat.file?
      end
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES, Errno::ELOOP
      nil
    end
  end
end
