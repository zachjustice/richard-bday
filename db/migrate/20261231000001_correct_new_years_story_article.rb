class CorrectNewYearsStoryArticle < ActiveRecord::Migration[8.0]
  def change
    up_only do
      execute <<~SQL
        UPDATE stories
        SET text = replace(text, 'and whole lot less', 'and a whole lot less'),
            original_text = replace(original_text, 'and whole lot less', 'and a whole lot less')
        WHERE title = 'Happy New Years! The Story of 2026'
          AND (text LIKE '%and whole lot less%' OR original_text LIKE '%and whole lot less%')
      SQL
    end
  end
end
