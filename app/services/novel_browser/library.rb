require "pathname"
require "time"

module NovelBrowser
  class Library
    VERSIONS = { "summary" => "摘要", "content" => "正文", "short" => "精简正文" }.freeze
    DOCUMENTS = { "bible" => [ "story-bible.md", "设定集" ], "outline" => [ "outine.md", "大纲" ] }.freeze
    CHAPTER_FILE = /\A(?!0000)([0-9]{4})(?:_(summary|short))?\.txt\z/
    BOOK_TITLE = /\A第[0-9零〇一二三四五六七八九十百千万两]+章[[:space:]　]+(.+)\z/
    Book = Data.define(:name, :chapters, :documents)
    Chapter = Data.define(:number, :title, :files, :status)
    Manuscript = Data.define(:text, :status, :updated) do
      def word_count
        first_line, _, remainder = text.partition("\n")
        body = BOOK_TITLE.match?(first_line.strip) ? remainder : text
        body.gsub(/[[:space:]]/, "").length
      end
    end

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
      directory = children(@root).find { |path| path.basename.to_s == name }
      book_at(directory) if directory
    end

    def read(path)
      open_text(path, &:read)&.scrub
    end

    def read_manuscript(path)
      open_text(path) do |file|
        status, updated = read_header(file)
        Manuscript.new(text: file.read.scrub, status: status, updated: updated)
      end
    end

    private

    def book_at(directory)
      return unless safe_path?(directory, :directory?)

      documents = DOCUMENTS.each_with_object({}) do |(key, (filename, _label)), result|
        path = directory.join(filename)
        result[key] = path if safe_path?(path, :file?)
      end
      chapters = chapters_at(directory.join("drafts"))
      return if documents.empty? && chapters.empty? && !safe_path?(directory.join("drafts"), :directory?)

      Book.new(name: directory.basename.to_s, chapters: chapters, documents: documents)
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
        title = BOOK_TITLE.match(title_line.to_s)&.[](1) if title_line.to_s.valid_encoding?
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

    def open_text(path)
      return unless safe_path?(path, :file?)

      File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK, encoding: "bom|utf-8") do |file|
        yield file if file.stat.file?
      end
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES, Errno::ELOOP
      nil
    end
  end
end
