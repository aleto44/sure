require "test_helper"

class Retirement::BaselineTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @family.accounts.where.not(accountable_type: %w[Depository Investment]).destroy_all
    @family.accounts.where(accountable_type: "Depository").where.not(id: accounts(:depository).id).destroy_all
    @family.accounts.where(accountable_type: "Investment").destroy_all
    @checking = accounts(:depository)
    @checking.update!(balance: 1000)
    @brokerage = investment("Brokerage", "brokerage", 20000)
    @roth = investment("Roth IRA", "roth_ira", 9000)
    @k401 = investment("401(k)", "401k", 30000)
    @hsa = investment("HSA", "hsa", 2500)
  end

  test "groups balances by how they're taxed" do
    baseline = Retirement::Baseline.new(@family).to_h

    assert_equal 21000, baseline[:brokerage]
    assert_equal 21000, baseline[:brokerage_basis] # no holdings: no gain assumed
    assert_equal 9000, baseline[:roth]
    assert_equal 30000, baseline[:traditional]
    assert_equal 2500, baseline[:hsa]
  end

  test "Roth money in from a traditional account is a conversion, anything else a contribution" do
    contribution = create_transaction(account: @roth, amount: -3000, date: Date.new(2024, 3, 1), name: "Contribution", kind: "funds_movement")
    from_checking = create_transaction(account: @checking, amount: 3000, date: Date.new(2024, 3, 1), name: "To Roth", kind: "funds_movement")
    Transfer.create!(inflow_transaction: contribution.entryable, outflow_transaction: from_checking.entryable, status: "confirmed")

    conversion = create_transaction(account: @roth, amount: -5000, date: Date.new(2025, 1, 10), name: "Conversion", kind: "funds_movement")
    from_ira = create_transaction(account: @k401, amount: 5000, date: Date.new(2025, 1, 10), name: "Conversion out", kind: "funds_movement")
    Transfer.create!(inflow_transaction: conversion.entryable, outflow_transaction: from_ira.entryable, status: "confirmed")

    create_transaction(account: @roth, amount: -40, date: Date.new(2025, 6, 1), name: "Dividend")

    baseline = Retirement::Baseline.new(@family).to_h

    assert_equal 3000, baseline[:roth_contributions]
    assert_equal [ { year: 2025, amount: 5000 } ], baseline[:roth_conversions]
  end

  test "reads regular pay, the bonus and raises from the paychecks" do
    paycheck = @family.categories.create!(name: "Paycheck (test)", color: "#4da568")
    today = Date.new(2026, 12, 5)
    date = Date.new(2023, 11, 15)
    while date <= today
      amount = date < Date.new(2025, 1, 1) ? 4000 : 4160
      create_transaction(account: @checking, date: date, amount: -amount, name: "PAYROLL", category: paycheck)
      date = date.day == 15 ? date.end_of_month : (date + 1.month).change(day: 15)
    end
    [ 2024, 2025, 2026 ].each do |year|
      create_transaction(account: @checking, date: Date.new(year, 3, 14), amount: -30000, name: "PAYROLL", category: paycheck)
    end

    baseline = Retirement::Baseline.new(@family, on: today).to_h

    assert_equal 24, baseline[:paychecks]
    assert_in_delta 24 * 4160, baseline[:take_home], 1
    assert_equal 30000, baseline[:bonus]
    assert_equal [ 2026, 2025, 2024 ], baseline[:bonus_years].map { |y| y[:year] }
    # 4000 -> 4160 over two years is 2% a year, less the assumed 3% inflation
    assert_in_delta(-1.0, baseline[:raise], 0.05)
  end

  private
    def investment(name, subtype, balance)
      @family.accounts.create!(owner: users(:family_admin), name: name, balance: balance, cash_balance: balance, currency: "USD",
                               accountable: Investment.new(subtype: subtype), status: "active")
    end
end
