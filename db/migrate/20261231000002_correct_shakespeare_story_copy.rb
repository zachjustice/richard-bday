class CorrectShakespeareStoryCopy < ActiveRecord::Migration[8.1]
  def change
    up_only do
      correct_prompt(
        "What is a made-up title of an academic essay about sex that was required reading in your high school english class?",
        "english", "English"
      )
      correct_prompt(
        "Historians have located a long-lost Shakespearean play. Surprisingly, its named: _____.",
        "its named", "it's named"
      )

      execute <<~SQL
        UPDATE stories
        SET title = 'Short Excerpt from an Essay on a Shakespearean play',
            text = replace(text, 'real life.'' They write', 'real life. They write')
        WHERE title = 'Short Excerpt from an Essay on a Shakespearen play'
          AND NOT EXISTS (
            SELECT 1 FROM stories WHERE title = 'Short Excerpt from an Essay on a Shakespearean play'
          )
      SQL
    end
  end

  private

  def correct_prompt(description, old, replacement)
    corrected = connection.quote(description.sub(old, replacement))
    execute <<~SQL
      UPDATE prompts
      SET description = #{corrected}
      WHERE description = #{connection.quote(description)}
        AND NOT EXISTS (SELECT 1 FROM prompts WHERE description = #{corrected})
        AND id IN (
          SELECT story_prompts.prompt_id FROM story_prompts
          JOIN stories ON stories.id = story_prompts.story_id
          WHERE stories.title = 'Short Excerpt from an Essay on a Shakespearen play'
        )
    SQL
  end
end
