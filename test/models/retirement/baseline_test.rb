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

  private
    def investment(name, subtype, balance)
      @family.accounts.create!(owner: users(:family_admin), name: name, balance: balance, cash_balance: balance, currency: "USD",
                               accountable: Investment.new(subtype: subtype), status: "active")
    end
end
