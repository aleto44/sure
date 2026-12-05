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
    assert_equal 0, baseline[:k529_balance]

    investment("College", "529_plan", 6000)
    baseline = Retirement::Baseline.new(@family).to_h
    assert_equal 6000, baseline[:k529_balance]
    assert_equal 21000, baseline[:brokerage], "a 529 isn't spending money"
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
    assert_equal [ 2026, 2025, 2024 ], baseline[:bonus_years].map { |y| y[:year] }
    assert_equal [ 30000 ] * 3, baseline[:bonus_years].map { |y| y[:cash] }
    assert_equal 24 * 4000 + 30000, baseline[:pay_years].find { |y| y[:year] == 2024 }[:net]
    assert_not baseline[:pay_years].any? { |y| y[:year] == 2026 }, "the year in progress isn't history yet"
    # 4000 -> 4160 over two years is 2% a year, less the assumed 3% inflation
    assert_in_delta(-1.0, baseline[:raise], 0.05)
  end

  test "what each bucket holds, and the taxable account's yields" do
    bond = Security.create!(ticker: "BND", name: "Total Bond Market ETF")
    stock = Security.create!(ticker: "VTI", name: "Total Stock Market ETF")
    @brokerage.holdings.create!(security: bond, date: Date.current, qty: 10, price: 500, amount: 5000, currency: "USD")
    @brokerage.holdings.create!(security: stock, date: Date.current, qty: 10, price: 1000, amount: 10000, currency: "USD")
    create_transaction(account: @brokerage, amount: -300, date: Date.current - 30, name: "VTI DIVIDEND")
    create_transaction(account: @brokerage, amount: -42, date: Date.current - 20, name: "Interest earned")

    baseline = Retirement::Baseline.new(@family).to_h
    mix = baseline[:allocation][:brokerage]

    # 21,000 in all: 10,000 stocks, 5,000 bonds, 5,000 uninvested cash and 1,000 in checking
    assert_in_delta 10.0 / 21, mix[:stocks], 0.002
    assert_in_delta 5.0 / 21, mix[:bonds], 0.002
    assert_in_delta 6.0 / 21, mix[:cash], 0.002
    assert_equal({ stocks: 0.0, bonds: 0.0, cash: 1.0 }, baseline[:allocation][:hsa])
    assert_in_delta 300.0 / 21000 * 100, baseline[:dividend_yield], 0.01
    assert_in_delta 42.0 / 21000 * 100, baseline[:interest_yield], 0.01
  end

  test "spending by category leaves taxes out" do
    groceries = @family.categories.create!(name: "Groceries (test)", color: "#4da568")
    taxes = @family.categories.create!(name: "Federal Tax", color: "#db5a54")
    create_transaction(account: @checking, amount: 500, date: Date.current - 10, name: "Store", category: groceries)
    create_transaction(account: @checking, amount: 2000, date: Date.current - 10, name: "IRS", category: taxes)

    names = Retirement::Baseline.new(@family).to_h[:spending][:categories].map { |c| c[:name] }

    assert_includes names, "Groceries (test)"
    assert_not_includes names, "Federal Tax"
  end

  test "finds the rent the home would replace" do
    home = @family.categories.create!(name: "Home (test)", color: "#4da568")
    rent = @family.categories.create!(name: "Rent", color: "#4da568", parent: home)
    create_transaction(account: @checking, amount: 1200, date: Date.current - 10, name: "Landlord", category: rent)

    found = Retirement::Baseline.new(@family).to_h[:spending][:rent]

    assert_equal "Home (test)", found[:category]
    assert_operator found[:amount], :>, 0
  end

  private
    def investment(name, subtype, balance)
      @family.accounts.create!(owner: users(:family_admin), name: name, balance: balance, cash_balance: balance, currency: "USD",
                               accountable: Investment.new(subtype: subtype), status: "active")
    end
end
