class CreateMarketCloses < ActiveRecord::Migration[8.1]
  def change
    # Official closing prices of exchange-traded securities as the provider
    # reports them, kept only to work out each holding's change on the day.
    # Separate from security_prices so they never feed balance or holdings
    # history.
    create_table :market_closes, id: :uuid do |t|
      t.references :security, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.date :date, null: false
      t.decimal :price, precision: 19, scale: 4, null: false
      t.string :currency, null: false
      t.timestamps
      t.index %i[security_id date], unique: true
    end
  end
end
