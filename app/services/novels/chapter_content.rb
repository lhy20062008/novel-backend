module Novels
  module ChapterContent
    MAX_OVERLAP = 0.6

    class InvalidBody < LocalCodex::InvalidOutput
      attr_reader :position

      def initialize(position, message)
        @position = position
        super(message)
      end
    end

    def self.generate(codex, number:, context:, summary:, references:)
      text = codex.write_content(number: number, context: context, summary: summary)
      normalize(number.to_i, text, references)
    rescue LocalCodex::InvalidOutput => error
      yield error if block_given?
      text = codex.write_content(number: number, context: context, summary: summary, format_feedback: error.message)
      normalize(number.to_i, text, references)
    end

    def self.normalize(position, text, references)
      lines = text.lines
      heading = lines.first(8).index { |line| Library.chapter_title(line) }
      raise LocalCodex::InvalidOutput, "第 #{position} 章缺少章标题。" unless heading

      manuscript = ManuscriptNotes.clean(lines.drop(heading).join.strip)
      raise LocalCodex::InvalidOutput, "第 #{position} 章缺少正文内容。" if manuscript.partition("\n").last.blank?

      validate(position, manuscript, references)
    rescue ManuscriptNotes::Contaminated
      raise LocalCodex::InvalidOutput, "第 #{position} 章的稿件包含无法安全移除的模型说明。"
    end

    def self.validate(position, content, references)
      heading_position = Library.chapter_position(content.lines.first)
      if heading_position && heading_position != position
        raise InvalidBody.new(position, "应生成第 #{position} 章，正文标题却是第 #{heading_position} 章。")
      end

      match = ManuscriptOverlap.strongest(ManuscriptOverlap.normalized_body(content), references)
      if match && match.ratio >= MAX_OVERLAP
        raise InvalidBody.new(position, "第 #{position} 章正文与第 #{match.position} 章重复（#{(match.ratio * 100).round}%）。")
      end

      content
    end

    def self.previous_context(summary, content)
      content = content.to_s
      tail_length = [ content.length / 4, 400 ].min
      [ ("前一章摘要\n#{summary.first(600)}" if summary.present?),
        ("前一章结尾节选，仅供衔接\n#{content.last(tail_length)}" if tail_length.positive?) ].compact.join("\n\n")
    end
  end
end
