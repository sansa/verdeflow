class Current < ActiveSupport::CurrentAttributes
  attribute :session, :user, :personal_access_token
end
