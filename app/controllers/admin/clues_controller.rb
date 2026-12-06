module Admin
  class CluesController < NovelRecordsController
    def index
      @kind = params[:kind].to_s.presence
      @status = params[:status].to_s.presence
      filters = { kind: @kind, status: @status }.compact
      @clues = paginate(@novel.clues.where(filters).order(updated_at: :desc, id: :desc))
    end

    def show
      @clue = @novel.clues.find(params[:id])
      @participants = @clue.clue_participants.includes(:character, :novel_element).order(:id)
      @sources = @clue.clue_sources.joins(:chapter).includes(:chapter).order("chapters.position", :id)
    end
  end
end
