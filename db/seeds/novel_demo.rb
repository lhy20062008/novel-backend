# In Rails console: load Rails.root.join("db/seeds/novel_demo.rb")
ApplicationRecord.transaction do
  author = Author.find_or_create_by!(name: "青砚（演示）")
  novel = author.novels.find_or_create_by!(title: "青云剑记（演示）") do |record|
    record.synopsis = "张三在青云秘境得到一把沉睡多年的古剑。"
  end

  mention = novel.chapters.find_or_create_by!(position: 37) do |chapter|
    chapter.title = "石台旧事"
    chapter.content = "张三记得，十八岁那年，他在青云秘境的石台上拔出一柄古剑。"
    chapter.summary = "张三回忆起十八岁时在秘境取得古剑。"
    chapter.content_short = "十八岁那年，张三在秘境拔出古剑。"
  end

  confirmation = novel.chapters.find_or_create_by!(position: 42) do |chapter|
    chapter.title = "玄天剑"
    chapter.content = "守阁人翻开秘境名录，指着石台所载的剑名。张三当年拔出的，正是玄天剑。"
    chapter.summary = "秘境名录证实张三当年取得的是玄天剑。"
    chapter.content_short = "守阁人查阅名录，确认那柄古剑就是玄天剑。"
  end

  character = novel.characters.find_or_create_by!(name: "张三") do |record|
    record.first_appearance_chapter = mention
  end
  sword = novel.novel_elements.find_or_create_by!(name: "玄天剑", kind: "item") do |element|
    element.first_appearance_chapter = mention
    element.properties = { "category" => "sword" }
  end
  location = novel.novel_elements.find_or_create_by!(name: "青云秘境", kind: "location") do |element|
    element.first_appearance_chapter = mention
  end

  clue = novel.clues.find_or_create_by!(kind: "event", predicate: "acquired", title: "张三获得玄天剑") do |record|
    record.story_time_label = "张三十八岁时"
    record.status = :confirmed
  end

  clue.clue_participants.find_or_create_by!(character: character, role: "actor") do |participant|
    participant.age_at_event = 18
  end
  clue.clue_participants.find_or_create_by!(novel_element: sword, role: "object")
  clue.clue_participants.find_or_create_by!(novel_element: location, role: "location")

  clue.clue_sources.find_or_create_by!(chapter: mention, kind: "mention") do |source|
    source.excerpt = mention.content
  end
  clue.clue_sources.find_or_create_by!(chapter: confirmation, kind: "confirmation") do |source|
    source.excerpt = confirmation.content
  end
end
