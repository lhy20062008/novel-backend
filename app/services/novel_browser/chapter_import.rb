module NovelBrowser
  class ChapterImport
    class StaleManuscript < StandardError; end
    class MetadataNotUpdated < StandardError; end
    class AlreadyImported < StandardError
      def initialize
        super("此章节已入库，网页稿件为只读。")
      end
    end

    def self.ensure_unimported!(title, number)
      return unless local_database?

      imported = Chapter.uncached { Chapter.for_novel_title(title).exists?(position: number.to_i) }
      raise AlreadyImported if imported
    end

    def self.with_unimported(title, number)
      with_manuscript_lock(title, number) do
        ensure_unimported!(title, number)
        yield
      end
    end

    def self.with_manuscript_lock(title, number)
      return yield unless local_database?

      Chapter.transaction do
        # Serialize filesystem writes and imports even before a Novel record exists.
        connection = Chapter.lease_connection
        key = connection.quote([ "novel_browser_chapter", title, number.to_i ].to_json)
        connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(#{key}, 0))")
        yield
      end
    end

    def self.eligible?(manuscript)
      manuscript&.status == "approved" && manuscript.word_count.positive?
    end

    def self.chapter_attributes(position:, content:, summary: nil, content_short: nil)
      title = Library.chapter_title(content.lines.first) ||
        Library.chapter_title(summary&.lines&.first) || "第 #{position} 章"
      { title: title, display_number: format("%04d", position), content: content,
        summary: summary.presence, content_short: content_short.presence }.compact
    end

    def self.local_database?
      config = Novel.connection_db_config.configuration_hash
      return false unless config[:adapter] == "postgresql" && config[:service].blank? && ENV["PGSERVICE"].blank?

      hosts = [ config[:host] || ENV["PGHOST"], config[:hostaddr] || ENV["PGHOSTADDR"] ]
      hosts.compact.all? { |host| host.blank? || host.start_with?("/") || %w[localhost 127.0.0.1 ::1].include?(host) }
    end

    def initialize(library:, book:, chapter:)
      @library = library
      @title = book.name
      @chapter = chapter
      @position = chapter.number.to_i
    end

    def import!(revision:)
      self.class.ensure_unimported!(@title, @position)
      current_manuscript!(revision)
      record, content, summary = persist!(revision)
      failures = { "content" => content, "summary" => summary }.filter_map do |version, manuscript|
        next unless manuscript&.text.present?

        result = @library.stamp_imported_manuscript(@chapter, version: version, revision: manuscript.revision,
          imported_at: record.created_at, utc_offset: content.updated.utc_offset)
        Library::VERSIONS.fetch(version) unless result == :approved
      end
      if failures.any?
        raise MetadataNotUpdated, "章节已入库，但#{failures.join('、')}的审核状态或更新时间未能同步。请检查文件是否已修改或不可写。"
      end

      record
    end

    private

    def persist!(revision)
      retried = false
      begin
        Novel.transaction(requires_new: true) do
          self.class.with_unimported(@title, @position) do
            novel = Novel.find_by(title: @title)
            novel ||= Novel.create!(title: @title, author: Author.find_or_create_by!(name: "佚名"))
            novel.with_lock do
              content = current_manuscript!(revision)
              summary = @library.read_manuscript(@chapter.files["summary"])
              attributes = self.class.chapter_attributes(position: @position, content: content.text,
                summary: summary&.text, content_short: @library.read_manuscript(@chapter.files["short"])&.text)
              record = novel.chapters.create!(**attributes, position: @position, status: :unpublished)
              [ record, content, summary ]
            end
          end
        end
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => error
        raise if retried
        if error.is_a?(ActiveRecord::RecordInvalid)
          raise unless error.record.is_a?(Novel) && error.record.errors.of_kind?(:title, :taken)
        end

        retried = true
        retry
      end
    end

    def current_manuscript!(revision)
      manuscript = @library.read_manuscript(@chapter.files["content"])
      return manuscript if self.class.eligible?(manuscript) && manuscript.revision == revision

      raise StaleManuscript, "正文已变更或尚未通过审核，请刷新正文页。"
    end
  end
end
