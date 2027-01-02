class AvatarsController < ApplicationController
  TAKEN_MESSAGE = "That avatar was just taken! Pick another one.".freeze

  # The database unique index is the reservation of record: the picker's
  # availability list (and therefore Shuffle) can be stale, so a losing
  # simultaneous claim is answered with a freshly rendered picker.
  def update
    new_avatar = params[:avatar]

    unless @current_user.player?
      return render_avatar_error("Only players can choose an avatar")
    end

    unless User::AVATARS.include?(new_avatar)
      return render_avatar_error("Invalid avatar selection")
    end

    old_avatar = @current_user.avatar
    @current_user.avatar = new_avatar

    if save_reservation(new_avatar)
      broadcast_avatar_update(old_avatar)
      render_avatar_success
    else
      @current_user.reload
      render_avatar_error(TAKEN_MESSAGE, contested: new_avatar)
    end
  end

  private

  def save_reservation(new_avatar)
    retries = 0
    begin
      @current_user.save
    rescue ActiveRecord::RecordNotUnique
      false
    rescue ActiveRecord::StatementInvalid => error
      raise unless error.cause.is_a?(SQLite3::BusyException) && retries < 2

      # save has rolled back by this point. Reload before validating again so
      # the next attempt sees reservations committed by the other connection.
      retries += 1
      @current_user.reload
      @current_user.avatar = new_avatar
      retry
    end
  end

  def broadcast_avatar_update(old_avatar)
    room = @current_user.room

    Turbo::StreamsChannel.broadcast_replace_to(
      "rooms:#{room.id}:users",
      target: ActionView::RecordIdentifier.dom_id(@current_user, :waiting_room),
      partial: "rooms/partials/user_list_item",
      locals: { user: @current_user }
    )
  end

  def render_avatar_success
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.replace("avatar-display", partial: "avatars/current_avatar", locals: { user: @current_user }),
          turbo_stream.replace("avatar-picker", partial: "avatars/picker", locals: { user: @current_user, room: @current_user.room, just_selected: true })
        ]
      end
    end
  end

  def render_avatar_error(message, contested: nil)
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.replace("avatar-picker", partial: "avatars/picker", locals: { user: @current_user, room: @current_user.room, error: message, contested: contested })
        ]
      end
    end
  end
end
