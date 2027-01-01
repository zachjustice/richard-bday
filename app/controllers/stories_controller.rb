# app/controllers/stories_controller.rb
class StoriesController < ApplicationController
  skip_before_action :require_authentication
  before_action :require_editor_auth
  before_action -> { @show_editor_navbar = true }
  before_action :set_story, only: [ :show, :edit, :update, :destroy ]
  before_action :authorize_story_owner!, only: [ :edit, :update, :destroy ]

  def index
    @stories = Story.visible_to(current_editor).includes(:author, :genres).order(created_at: :desc)

    if params[:query].present?
      query = "%#{ActiveRecord::Base.sanitize_sql_like(params[:query])}%"
      @stories = @stories.left_joins(:author, :genres)
                         .where("stories.title LIKE :q OR editors.username LIKE :q OR genres.name LIKE :q", q: query)
                         .distinct
    end
  end

  def show
    return if performed?

    @blanks = @story.blanks.includes(:prompts).index_by(&:id)
    @ordered_blanks = @story.blanks.includes(:prompts).order(:id)
    @validation = @story.validate_blanks
  end

  def new
    @story = Story.new
    @genres = Genre.all.order(:name)
  end

  def create
    @story = Story.new(story_params)
    @story.author = current_editor

    if save_story
      redirect_to story_path(@story)
    else
      @genres = Genre.all.order(:name)
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    return if performed?

    @blanks = @story.blanks.includes(prompts: :creator).order(:id)
    @genres = Genre.all.order(:name)
  end

  def update
    return if performed?

    @genres = Genre.all.order(:name)

    # genre_ids= writes immediately, so roll it back if the save fails.
    saved = Story.transaction do
      @story.assign_attributes(story_params)
      save_story || raise(ActiveRecord::Rollback)
    end

    if saved
      respond_to do |format|
        format.html {
          redirect_to edit_story_path(@story), notice: "Story updated successfully"
        }
        format.turbo_stream do
          flash[:notice] = "Story updated successfully"
          render turbo_stream: [
            turbo_stream.update(
              "story_form",
              partial: "stories/form",
              locals: { story: @story, success: true }
            ),
            turbo_stream.prepend("flash-messages", partial: "shared/flash_messages")
          ]
        end
      end
    else
      respond_to do |format|
        format.html do
          @blanks = @story.blanks.includes(prompts: :creator).order(:id)
          render :edit, status: :unprocessable_entity
        end
        format.turbo_stream do
          render turbo_stream: turbo_stream.update(
            "story_form",
            partial: "stories/form",
            locals: { story: @story }
          )
        end
      end
    end
  end

  def destroy
    return if performed?

    @story.destroy
    redirect_to stories_path, notice: "Story deleted successfully"
  end

  def prompts
    @prompts = Prompt.all.order(created_at: :desc)

    render json: @prompts.map { |p|
      {
        id: p.id,
        description: p.description,
        tags: p.tags,
        usage_count: p.story_prompts.select(:story_id).distinct.count
      }
    }
  end

  private

  # Publishing, or changing the text of a published story, requires the
  # story to be playable. Drafts save without that check.
  def save_story
    if @story.publication_check_needed?
      @story.save(context: :publication)
    else
      @story.save
    end
  end

  def set_story
    @story = Story.visible_to(current_editor).find_by(id: params[:id])
    return if @story

    redirect_to stories_path, alert: "Story not found"
  end

  def authorize_story_owner!
    return if @story.owned_by?(current_editor)

    redirect_to stories_path, alert: "You are not authorized to edit this story"
  end

  def trim_params(permitted_params)
    permitted_params.each do |key, value|
      permitted_params[key] = value.strip if value.is_a?(String)
    end
    permitted_params
  end

  def story_params
    trim_params(
      params.require(:story).permit(:title, :original_text, :text, :published, genre_ids: [])
    )
  end
end
