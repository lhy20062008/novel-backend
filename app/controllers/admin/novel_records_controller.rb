module Admin
  class NovelRecordsController < BaseController
    helper Admin::NovelRecordsHelper

    before_action :load_novel

    private

    def load_novel
      @novel = Novel.find(params[:novel_id])
    end

    def matching_name(records, query)
      return records if query.blank?

      records.where("name ILIKE ?", "%#{ActiveRecord::Base.sanitize_sql_like(query)}%")
    end
  end
end
