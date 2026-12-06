module Admin
  class CharactersController < NovelRecordsController
    def index
      @query = params[:q].to_s.strip
      @characters = paginate(matching_name(@novel.characters, @query).order(updated_at: :desc, id: :desc)).includes(:first_appearance_chapter)
    end

    def show
      @character = @novel.characters.find(params[:id])
      @clues = @character.clues.order(id: :desc)
    end
  end
end
