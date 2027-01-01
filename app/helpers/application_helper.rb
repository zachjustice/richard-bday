module ApplicationHelper
  def round_advance_label(current_round, total_rounds)
    current_round == total_rounds ? "Story Time" : "Next Round"
  end
end
