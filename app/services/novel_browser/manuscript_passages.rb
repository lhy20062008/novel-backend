module NovelBrowser
  class ManuscriptPassages
    attr_reader :paragraphs

    def initialize(text)
      @pieces = text.split(/(\r?\n[ \t]*\r?\n)/, -1)
      heading, newline, first_paragraph = @pieces.first.to_s.partition(/\r?\n/)
      if Library.chapter_title(heading) && first_paragraph.present?
        @pieces[0, 1] = [ heading, newline, first_paragraph ]
      end
      @paragraphs = @pieces.each_with_index.filter_map do |piece, index|
        next if index.odd? || piece.blank? || Library.chapter_title(piece.lines.first)

        [ index / 2 + 1, piece ]
      end.to_h
    end

    def apply(patches, numbers: nil)
      return unless patches.is_a?(Array) && patches.size.between?(1, 3)

      replacements = {}
      patches.each do |patch|
        return unless patch.is_a?(Hash)

        number = patch["number"]
        original = paragraphs[number]
        replacement = patch["text"]
        return unless original && patch["original"] == original.strip && !replacements.key?(number) &&
          replacement.is_a?(String) && replacement.present? && !replacement.match?(/\r?\n[ \t]*\r?\n/) &&
          !Library.chapter_title(replacement.lines.first) && !ManuscriptNotes.contaminated?(replacement)

        replacements[number] = original.sub(original.strip) { replacement.strip }
      end
      return if numbers && replacements.keys.sort != numbers.sort

      revised = @pieces.dup
      replacements.each { |number, text| revised[(number - 1) * 2] = text }
      revised.join
    end
  end
end
