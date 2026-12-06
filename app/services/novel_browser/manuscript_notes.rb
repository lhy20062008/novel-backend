module NovelBrowser
  module ManuscriptNotes
    class Contaminated < StandardError; end

    PARAGRAPH_BREAK = /\r?\n[ \t]*\r?\n/
    WORD_COUNT = /\A(?:[*_]{1,3})?[（(](?:全文|本章)[ \t]*约?[ \t]*[0-9][0-9,，]*[ \t]*字[）)](?:[*_]{1,3})?\z/
    LABELS = /修改说明|关键补充说明|写作说明|创作说明|写作总结|字数统计|final notes?|revision notes?|editor(?:'s)? notes?|writing notes?|word count/i
    NOTE_HEADING = /\A(?:\#{1,6}[ \t]+)?(?:[*_]{1,3})?(?:#{LABELS})(?:[*_]{1,3})?[ \t]*(?:[：:]|\z)/i

    def self.clean(text)
      return text if text.blank?

      cleaned = text.rstrip
      loop do
        if WORD_COUNT.match?(cleaned.lines.last.to_s.strip)
          cleaned = cleaned.lines[0...-1].join.rstrip
          next
        end

        paragraphs = cleaned.split(/(#{PARAGRAPH_BREAK})/)
        unless paragraphs.size >= 3 && NOTE_HEADING.match?(paragraphs.last.lines.first.to_s.strip)
          break
        end

        cleaned = paragraphs[0...-2].join.rstrip
      end

      if cleaned.blank? || contaminated?(cleaned)
        raise Contaminated, "稿件包含无法安全移除的模型说明。"
      end

      cleaned == text.rstrip ? text : cleaned
    end

    def self.contaminated?(text)
      text.each_line.any? do |line|
        stripped = line.strip
        WORD_COUNT.match?(stripped) || NOTE_HEADING.match?(stripped)
      end
    end
  end
end
