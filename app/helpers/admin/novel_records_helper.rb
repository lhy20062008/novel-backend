module Admin
  module NovelRecordsHelper
    CLUE_KINDS = { "event" => "事件", "character_relationship" => "人物关系", "character_element_relationship" => "人物与元素关系" }.freeze
    CLUE_STATUSES = { "unverified" => "待核实", "confirmed" => "已确认", "refuted" => "已证伪" }.freeze
    SOURCE_KINDS = { "mention" => "提及", "confirmation" => "证实", "refutation" => "反驳" }.freeze
    ELEMENT_KINDS = { "item" => "物品", "location" => "地点", "technique" => "功法", "creature" => "生物",
      "organization" => "组织", "realm" => "境界", "other" => "其他" }.freeze

    def admin_chapter_number(chapter)
      format("%04d", chapter.position)
    end

    def admin_chapter_link(novel, chapter)
      return "—" unless chapter

      link_to "#{admin_chapter_number(chapter)} · #{chapter.title}", admin_novel_chapter_path(novel, chapter), class: "admin-table-link"
    end

    def admin_updated_time(record)
      time = record.updated_at
      time_tag(time, time.to_time.getlocal.strftime("%Y-%m-%d %H:%M:%S"))
    end

    def admin_element_kind(kind)
      ELEMENT_KINDS.fetch(kind, kind)
    end
  end
end
