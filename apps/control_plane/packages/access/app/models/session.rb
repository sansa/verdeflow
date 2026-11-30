class Session < Access::Record
  belongs_to :user

  def active?
    created_at && created_at > 12.hours.ago
  end
end
