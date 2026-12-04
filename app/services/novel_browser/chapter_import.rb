module NovelBrowser
  class ChapterImport
    class StaleManuscript < StandardError; end

    def self.eligible?(manuscript)
      manuscript&.status == "approved" && manuscript.word_count.positive?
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

    def state(manuscript)
      record = Novel.find_by(title: @title)&.chapters&.find_by(position: @position)
      return [ :new_chapter, nil ] unless record

      record.assign_attributes(attributes(manuscript))
      [ record.has_changes_to_save? ? :changed : :imported, record.status ]
    end

    def import!(revision:)
      current_manuscript!(revision)
      retried = false
      begin
        Novel.transaction(requires_new: true) do
          novel = Novel.find_by(title: @title)
          novel ||= Novel.create!(title: @title, author: Author.find_or_create_by!(name: "佚名"))
          novel.with_lock do
            manuscript = current_manuscript!(revision)
            record = novel.chapters.find_or_initialize_by(position: @position)
            record.assign_attributes(attributes(manuscript))
            if record.has_changes_to_save?
              record.status = :unpublished
              record.published_at = nil
              record.save!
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

    private

    def current_manuscript!(revision)
      manuscript = @library.read_manuscript(@chapter.files["content"])
      return manuscript if self.class.eligible?(manuscript) && manuscript.revision == revision

      raise StaleManuscript, "正文已变更或尚未通过审核，请刷新正文页。"
    end

    def attributes(manuscript)
      attributes = { display_number: @chapter.number, content: manuscript.text }
      { "summary" => :summary, "short" => :content_short }.each do |version, column|
        text = @library.read_manuscript(@chapter.files[version])&.text
        attributes[column] = text if text.present?
      end
      attributes[:title] = Library.chapter_title(manuscript.text.lines.first) ||
        Library.chapter_title(attributes[:summary]&.lines&.first) || "第 #{@position} 章"
      attributes
    end
  end
end
