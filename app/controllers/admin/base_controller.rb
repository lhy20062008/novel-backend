require "digest"

module Admin
  class BaseController < ActionController::Base
    layout "admin"

    PER_PAGE = 20
    MENU = [
      { label: "小说管理", items: [ { label: "小说列表", route: :admin_novels_path } ] },
      { label: "任务管理", items: [ { label: "Job 列表", route: :admin_jobs_path } ] }
    ].freeze

    helper_method :admin_menu, :admin_stylesheet_path

    private

    def admin_menu
      MENU
    end

    def admin_stylesheet_path
      digest = Digest::SHA256.file(Rails.public_path.join("admin.css")).hexdigest.first(12)
      "/admin.css?v=#{digest}"
    end

    def paginate(records)
      @page_count = [ (records.count + PER_PAGE - 1) / PER_PAGE, 1 ].max
      @page = (Integer(params[:page], exception: false) || 1).clamp(1, @page_count)
      records.offset((@page - 1) * PER_PAGE).limit(PER_PAGE)
    end
  end
end
