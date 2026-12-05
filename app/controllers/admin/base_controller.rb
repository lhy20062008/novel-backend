module Admin
  class BaseController < ActionController::Base
    layout "admin"

    PER_PAGE = 20
    MENU = [
      { label: "小说管理", items: [ { label: "小说列表", route: :admin_novels_path } ] }
    ].freeze

    helper_method :admin_menu

    private

    def admin_menu
      MENU
    end

    def paginate(records)
      @page_count = [ (records.count + PER_PAGE - 1) / PER_PAGE, 1 ].max
      @page = (Integer(params[:page], exception: false) || 1).clamp(1, @page_count)
      records.offset((@page - 1) * PER_PAGE).limit(PER_PAGE)
    end
  end
end
