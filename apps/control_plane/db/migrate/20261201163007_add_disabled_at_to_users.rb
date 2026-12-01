class AddDisabledAtToUsers < ActiveRecord::Migration[8.1]
  # A disabled account cannot sign in or use sessions or tokens. Accounts are
  # disabled rather than deleted so audit history keeps its actors.
  def change
    add_column :users, :disabled_at, :datetime
  end
end
