class AddExpiresOnToDeferredCompGrants < ActiveRecord::Migration[8.1]
  def change
    # Options lapse at the end of their term; until then vested ones can be exercised or sold.
    add_column :deferred_comp_grants, :expires_on, :date
  end
end
