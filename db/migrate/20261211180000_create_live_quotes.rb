class CreateLiveQuotes < ActiveRecord::Migration[8.1]
  def change
    # Intraday stock/ETF quotes that fill in holding values between provider
    # (Plaid) updates. Kept apart from holdings, balances and security_prices so
    # they never change the provider's data or the account's history.
    create_table :live_quotes, id: :uuid do |t|
      t.references :security, type: :uuid, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.decimal :price, precision: 19, scale: 4, null: false
      t.decimal :previous_close, precision: 19, scale: 4
      t.string :currency, null: false
      t.datetime :quoted_at, null: false
      t.timestamps
    end

    add_column :families, :live_quotes_tiingo_key, :text
    add_column :families, :live_quotes_refreshed_at, :datetime
    add_column :families, :live_quotes_error, :string
  end
end
