module Admin
  class ElementsController < NovelRecordsController
    def index
      @query = params[:q].to_s.strip
      @kind = params[:kind].to_s.presence
      @kinds = @novel.novel_elements.distinct.order(:kind).pluck(:kind)
      elements = matching_name(@novel.novel_elements, @query)
      elements = elements.where(kind: @kind) if @kind
      @elements = paginate(elements.order(updated_at: :desc, id: :desc)).includes(:first_appearance_chapter)
    end

    def show
      @element = @novel.novel_elements.find(params[:id])
      @clues = @element.clues.order(id: :desc)
    end
  end
end
