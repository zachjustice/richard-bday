class CorrectNewYearGreeting < ActiveRecord::Migration[8.1]
  def change
    up_only do
      execute <<~SQL
        UPDATE stories
        SET title = 'Happy New Year! The Story of 2026',
            text = replace(text, 'Happy New Years Everyone!', 'Happy New Year, everyone!'),
            original_text = replace(original_text, 'Happy New Years Everyone!', 'Happy New Year, everyone!')
        WHERE title = 'Happy New Years! The Story of 2026'
          AND NOT EXISTS (
            SELECT 1 FROM stories WHERE title = 'Happy New Year! The Story of 2026'
          )
      SQL
    end
  end
end
