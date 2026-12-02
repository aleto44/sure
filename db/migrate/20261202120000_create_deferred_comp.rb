class CreateDeferredComp < ActiveRecord::Migration[8.1]
  def change
    # Awards from an employer that pay out later: deferred cash, units of
    # private company equity (cashed out at that year's price when they vest)
    # and options on those units.
    create_table :deferred_comp_grants, id: :uuid do |t|
      t.references :family, type: :uuid, null: false, foreign_key: true
      t.string :kind, null: false
      t.string :name
      t.date :granted_on, null: false
      t.decimal :strike_price, precision: 19, scale: 4
      t.decimal :exercised_quantity, precision: 19, scale: 4, null: false, default: 0
      t.string :currency, null: false
      t.text :notes
      t.timestamps
    end

    # Each grant's schedule: how much vests on which day (units or options
    # for those kinds, an amount of money for cash). The grant's size is
    # the sum of its vestings.
    create_table :deferred_comp_vestings, id: :uuid do |t|
      t.references :grant, type: :uuid, null: false, foreign_key: { to_table: :deferred_comp_grants, on_delete: :cascade }
      t.date :vests_on, null: false
      t.decimal :quantity, precision: 19, scale: 4, null: false
      t.timestamps
    end

    # The company's price for one unit, as it sets it each year.
    create_table :deferred_comp_prices, id: :uuid do |t|
      t.references :family, type: :uuid, null: false, foreign_key: true
      t.date :effective_on, null: false
      t.decimal :price, precision: 19, scale: 4, null: false
      t.timestamps
      t.index %i[family_id effective_on], unique: true
    end

    # The asset account that carries vested, unexercised options into net worth.
    add_reference :families, :deferred_comp_account, type: :uuid, foreign_key: { to_table: :accounts, on_delete: :nullify }
  end
end
