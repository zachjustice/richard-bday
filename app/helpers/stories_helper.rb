# app/helpers/stories_helper.rb
module StoriesHelper
  COLOR_CLASSES = [
    "bg-red-100",
    "bg-red-200",
    "bg-red-300",
    "bg-red-400",

    "bg-orange-100",
    "bg-orange-200",
    "bg-orange-300",
    "bg-orange-400",

    "bg-yellow-100",
    "bg-yellow-200",
    "bg-yellow-300",
    "bg-yellow-400",

    "bg-green-100",
    "bg-green-200",
    "bg-green-300",
    "bg-green-400",

    "bg-blue-100",
    "bg-blue-200",
    "bg-blue-300",
    "bg-blue-400",

    "bg-indigo-100",
    "bg-indigo-200",
    "bg-indigo-300",
    "bg-indigo-400",

    "bg-violet-100",
    "bg-violet-200",
    "bg-violet-300",
    "bg-violet-400"
  ]
  # iterate through each set of color (red 50, blue 50 etc) before moving to the next shade
  CHUNK_LENGTH = 5

  def blank_id_to_bg_color(blank_id)
    COLOR_CLASSES[(blank_id * CHUNK_LENGTH) % COLOR_CLASSES.size]
  end

  def highlight_blanks_in_text(text)
    text.gsub(/\{(\d+)\}/) do |match|
      blank_id = $1
      bg_color = blank_id_to_bg_color(blank_id.to_i)
      content_tag(:span, match, class: "blank-placeholder #{bg_color}", data: { blank_id: blank_id })
    end
  end

  def render_plaintext(text, blank_id_map)
    fill_story_blanks(text, blank_id_map) { |answer_text| answer_text }
  end

  def render_story_with_tooltips(text, blank_id_map)
    fill_story_blanks(text, blank_id_map) do |answer_text, game_prompt_id|
      # A round can end without a winning answer; leave that blank plain.
      next tag.span(answer_text, class: "game-prompt-answer") if game_prompt_id.nil?

      tag.span(
        answer_text,
        class: "game-prompt-answer",
        data: {
          controller: "game-prompt-tooltip",
          action: "mouseenter->game-prompt-tooltip#show mouseleave->game-prompt-tooltip#hide",
          game_prompt_tooltip_game_prompt_id_value: game_prompt_id,
          game_prompt_tooltip_url_value: game_prompt_tooltip_path(game_prompt_id)
        }
      )
    end
  end

  def render_story_with_bold_underline(text, blank_id_map)
    fill_story_blanks(text, blank_id_map) do |answer_text|
      tag.strong(tag.u(answer_text), style: "font-weight: 700; text-decoration: underline; text-decoration-thickness: 2px; text-underline-offset: 2px;")
    end
  end

  private

  def fill_story_blanks(text, blank_id_map)
    text.gsub(/\{\d+\}/) do |placeholder|
      answer, prompt_id = blank_id_map[placeholder]
      # Keep the template's period outside the highlighted answer.
      if Regexp.last_match.post_match.match?(/\A\.(?!\.)/)
        answer = answer&.sub(/\.\s*\z/, "")
      end
      yield answer, prompt_id
    end
  end
end
