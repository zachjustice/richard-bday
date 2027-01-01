# Picks one prompt for every blank in a story so that no prompt is used
# twice in a game. Blanks may share prompt choices, so a greedy pick can
# strand a later blank (blank A takes the only prompt blank B has). This
# uses augmenting-path bipartite matching, which finds a distinct prompt
# for every blank whenever one exists. Candidates are shuffled so games
# still get varied prompts.
class StoryPromptAllocator
  def initialize(story, random: Random.new)
    @story = story
    @random = random
  end

  # Returns { blank_id => prompt_id } covering every blank, or nil when no
  # distinct assignment exists (including a blank with no prompt choices).
  def call
    choices = choices_by_blank
    return nil if choices.empty? || choices.values.any?(&:empty?)

    @prompt_owner = {}
    choices.each_key do |blank_id|
      return nil unless assign(blank_id, choices, {})
    end

    @prompt_owner.invert
  end

  # Blank ids that cannot all receive distinct prompts, or [] when an
  # allocation exists. Used to explain publication and start failures.
  def unallocatable_blank_ids
    choices = choices_by_blank
    @prompt_owner = {}
    choices.keys.reject { |blank_id| assign(blank_id, choices, {}) }
  end

  private

  def choices_by_blank
    blank_ids = @story.blanks.order(:id).pluck(:id)
    prompts = StoryPrompt.where(story_id: @story.id, blank_id: blank_ids)
      .distinct.pluck(:blank_id, :prompt_id)
      .group_by(&:first).transform_values { |rows| rows.map(&:last) }

    blank_ids.to_h { |id| [ id, prompts.fetch(id, []).shuffle(random: @random) ] }
  end

  def assign(blank_id, choices, visited)
    choices[blank_id].each do |prompt_id|
      next if visited[prompt_id]
      visited[prompt_id] = true

      owner = @prompt_owner[prompt_id]
      if owner.nil? || assign(owner, choices, visited)
        @prompt_owner[prompt_id] = blank_id
        return true
      end
    end
    false
  end
end
