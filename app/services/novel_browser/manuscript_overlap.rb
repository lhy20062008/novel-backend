module NovelBrowser
  module ManuscriptOverlap
    Match = Data.define(:position, :ratio, :exact)

    def self.strongest(text, references)
      grams = shingles(text)
      references.filter_map do |position, content|
        body = normalized_body(content)
        return Match.new(position, 1.0, true) if body == text
        next if grams.empty?

        Match.new(position, (grams & shingles(body)).size.fdiv(grams.size), false)
      end.max_by(&:ratio)
    end

    def self.normalized_body(content)
      first, _, body = content.partition("\n")
      (Library.chapter_title(first) ? body : content).gsub(/[[:space:]]/, "")
    end

    def self.shingles(text)
      text.chars.each_cons(10).map(&:join).to_set
    end
    private_class_method :shingles
  end
end
