class Holding::CurrentForInvestmentAccounts
  # Accounts with provider holdings take the ones written within 36 hours of
  # the account's latest sync (a position the provider stopped reporting, i.e.
  # one that was sold, stops being written and drops out), and of those each
  # security's newest snapshot. Matching the latest sync *day* exactly counted
  # a position twice when one day wrote two snapshots (syncs either side of
  # midnight), and dropped one whose re-sync changed nothing (an unchanged row
  # isn't rewritten).
  #
  # The other accounts take each security's newest holding in the account's
  # own currency.
  #
  # Accounts gain rows for every security every day, so nothing here may read
  # an account's whole history or repeat work per holding. latest_syncs is
  # worked out once per account, reading only provider holdings. The other
  # accounts look up the newest row per security in the unique index on
  # (account_id, security_id, date, currency): that costs one short lookup per
  # known security, however long the history is, where a DISTINCT ON would read
  # and sort all of it. The two halves are one IN list, so the outer query
  # fetches the chosen rows by id; joined with OR it scans the whole table.
  CURRENT_HOLDINGS_SQL = <<~SQL.squish.freeze
    holdings.id IN (
      WITH latest_syncs AS (
        SELECT provider_holdings.account_id, MAX(provider_holdings.updated_at) - INTERVAL '36 hours' AS cutoff
        FROM holdings provider_holdings
        WHERE provider_holdings.account_id IN (:account_ids)
          AND provider_holdings.account_provider_id IS NOT NULL
        GROUP BY provider_holdings.account_id
      )
      (
        SELECT DISTINCT ON (synced_holdings.account_id, synced_holdings.security_id, synced_holdings.currency) synced_holdings.id
        FROM holdings synced_holdings
        INNER JOIN latest_syncs ON latest_syncs.account_id = synced_holdings.account_id
        WHERE synced_holdings.account_provider_id IS NOT NULL
          AND synced_holdings.updated_at >= latest_syncs.cutoff
        ORDER BY synced_holdings.account_id, synced_holdings.security_id, synced_holdings.currency, synced_holdings.date DESC
      )
      UNION ALL
      (
        SELECT latest_holdings.id
        FROM accounts
        CROSS JOIN securities
        CROSS JOIN LATERAL (
          SELECT account_holdings.id
          FROM holdings account_holdings
          WHERE account_holdings.account_id = accounts.id
            AND account_holdings.security_id = securities.id
            AND account_holdings.currency = accounts.currency
          ORDER BY account_holdings.date DESC
          LIMIT 1
        ) latest_holdings
        WHERE accounts.id IN (:account_ids)
          AND NOT EXISTS (SELECT 1 FROM latest_syncs WHERE latest_syncs.account_id = accounts.id)
      )
    )
  SQL

  def initialize(account_ids)
    @account_ids = account_ids
  end

  def relation
    return Holding.none if account_ids.empty?

    Holding
      .where(account_id: account_ids)
      .where.not(qty: 0)
      .where(CURRENT_HOLDINGS_SQL, account_ids: account_ids)
  end

  private
    attr_reader :account_ids
end
