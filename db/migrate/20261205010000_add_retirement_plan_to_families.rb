class AddRetirementPlanToFamilies < ActiveRecord::Migration[8.1]
  def change
    add_column :families, :retirement_plan, :jsonb, default: {}, null: false
  end
end
