module Admin
  class NovelsController < BaseController
    def index
      @novels = paginate(Novel.order(updated_at: :desc, id: :desc)).includes(:author)
    end
  end
end
