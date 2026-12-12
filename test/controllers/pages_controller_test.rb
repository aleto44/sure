require "test_helper"

class PagesControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    sign_in @user = users(:family_admin)
    @intro_user = users(:intro_user)
    @family = @user.family
  end

  test "dashboard" do
    get root_path
    assert_response :ok
  end

  test "dashboard renders the net worth chart as drag-selectable, opting it out of card drag-and-drop" do
    get root_path

    assert_response :ok
    assert_select "#netWorthChart[data-time-series-chart-selectable-value='true'][draggable='false']"
  end

  test "dashboard has no chat sidebar or toggle when the assistant type is mcp_only" do
    get root_path
    assert_select "#chat-container", count: 1
    assert_select "[data-action='app-layout#toggleRightSidebar']", count: 1

    @family.update!(assistant_type: "mcp_only")
    get root_path

    assert_response :ok
    assert_select "#chat-container", count: 0
    assert_select "[data-action='app-layout#toggleRightSidebar']", count: 0
    assert_select "a[href='#{chats_path}']", count: 0
  end

  test "inactive user's existing session is revoked" do
    session_record = @user.sessions.order(:created_at).last
    @user.update_column(:active, false)

    get root_path

    assert_redirected_to new_session_path
    assert_not Session.exists?(session_record.id)
  end

  test "update_preferences persists dashboard section layout height" do
    patch "/dashboard/preferences", params: {
      preferences: { dashboard_section_layout: { net_worth_chart: { height: "compact" } } }
    }, as: :json

    assert_response :ok
    assert_equal "compact", @user.reload.dashboard_section_height("net_worth_chart")
  end

  test "update_preferences saves the preview Sankey grouping and ignores unknown ones" do
    patch "/dashboard/preferences", params: { preferences: { cashflow_sankey_group_by: "account" } }, as: :json
    assert_response :success
    assert_equal "account", @user.reload.cashflow_sankey_group_by

    patch "/dashboard/preferences", params: { preferences: { cashflow_sankey_group_by: "merchant" } }, as: :json
    assert_equal "account", @user.reload.cashflow_sankey_group_by
  end

  test "update_preferences persists dashboard section width" do
    patch "/dashboard/preferences", params: {
      preferences: { dashboard_section_layout: { cashflow_sankey: { col_span: "single" } } }
    }, as: :json

    assert_response :ok
    assert_equal "single", @user.reload.dashboard_section_width("cashflow_sankey")
  end

  test "the Customize button is an icon named for screen readers" do
    get root_path

    assert_select "a[href='#{root_path(customize: true)}']", count: 2 do |links|
      links.each do |link|
        assert_equal I18n.t("pages.dashboard.customize.start"), link["aria-label"]
        assert_empty link.text.strip
      end
    end
  end

  test "dashboard leaves hidden sections out" do
    @user.update_dashboard_section_hidden("net_worth_chart", true)

    get root_path

    assert_response :ok
    assert_select "section[data-section-key='net_worth_chart']", count: 0
    assert_select "section[data-section-key='balance_sheet']"
    assert_select "form[action='#{dashboard_section_hidden_path("balance_sheet")}']", count: 0
  end

  test "customize mode offers hiding shown sections and re-adding hidden ones" do
    @user.update_dashboard_section_hidden("net_worth_chart", true)

    get root_path(customize: true)

    assert_response :ok
    assert_select "section[data-section-key='balance_sheet'] form[action='#{dashboard_section_hidden_path("balance_sheet")}'] input[name='hidden'][value='true']"
    assert_select "form[action='#{dashboard_section_hidden_path("net_worth_chart")}'] input[name='hidden'][value='false']"
    assert_select "button", text: I18n.t("pages.dashboard.net_worth_chart.title")
  end

  test "customize mode does not offer back a hidden section with nothing to show" do
    @user.update_dashboard_section_hidden("investment_summary", true)
    InvestmentStatement.any_instance.stubs(:investment_accounts).returns(Account.none)

    get root_path(customize: true)

    assert_response :ok
    assert_select "form[action='#{dashboard_section_hidden_path("investment_summary")}']", count: 0
  end

  test "customize mode offers back a hidden insights feed only while it has insights" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    @user.update_dashboard_section_hidden("insights_feed", true)

    get root_path(customize: true)
    assert_select "form[action='#{dashboard_section_hidden_path("insights_feed")}']"

    @family.insights.update_all(status: "dismissed")

    get root_path(customize: true)
    assert_select "form[action='#{dashboard_section_hidden_path("insights_feed")}']", count: 0
  end

  # A user who never reordered has only the default order saved, which leaves
  # out widgets like money_flow that render after it.
  test "update_preferences keeps a hidden widget's place when the saved order never listed it" do
    @user.update_dashboard_section_hidden("money_flow", true)

    patch "/dashboard/preferences", params: {
      preferences: { section_order: %w[cashflow_sankey outflows_donut net_worth_chart balance_sheet spending_trend investment_summary] }
    }, as: :json

    assert_response :ok
    assert_equal %w[cashflow_sankey outflows_donut net_worth_chart balance_sheet money_flow spending_trend investment_summary],
      @user.reload.dashboard_section_order
  end

  test "update_section_hidden hides and re-adds a section" do
    patch dashboard_section_hidden_path("net_worth_chart"), params: { hidden: true }

    assert_redirected_to root_path(customize: true, hidden_section: "net_worth_chart")
    assert_equal %w[net_worth_chart], @user.reload.dashboard_hidden_sections

    patch dashboard_section_hidden_path("net_worth_chart"), params: { hidden: false }

    assert_redirected_to root_path(customize: true, shown_section: "net_worth_chart")

    assert_equal [], @user.reload.dashboard_hidden_sections
  end

  test "update_section_hidden keeps the dashboard's view params and focuses the changed widget" do
    view_params = {
      start_date: "2026-08-01", end_date: "2026-08-31",
      money_flow_account_ids: [ accounts(:depository).id ],
      spending_category_ids: [ categories(:food_and_drink).id ]
    }

    patch dashboard_section_hidden_path("net_worth_chart"), params: view_params.merge(hidden: true)

    assert_redirected_to root_path(view_params.merge(customize: true, hidden_section: "net_worth_chart"))
  end

  test "customize mode carries the dashboard's view params through its links and buttons" do
    get root_path(customize: true, start_date: "2026-08-01", end_date: "2026-08-31")

    assert_select "a[href='#{root_path(start_date: "2026-08-01", end_date: "2026-08-31")}']", text: I18n.t("pages.dashboard.customize.done")
    assert_select "form[action='#{dashboard_section_hidden_path("balance_sheet")}'] input[name='start_date'][value='2026-08-01']"
  end

  test "customize mode carries the spending trend category filter through its links and buttons" do
    category = categories(:food_and_drink)
    get root_path(customize: true, spending_category_ids: [ category.id ])

    assert_select "a[href='#{root_path(spending_category_ids: [ category.id ])}']", text: I18n.t("pages.dashboard.customize.done")
    assert_select "form[action='#{dashboard_section_hidden_path("balance_sheet")}'] input[name='spending_category_ids[]'][value='#{category.id}']"
  end

  test "each dashboard control keeps the other widgets' filters and the range" do
    account = accounts(:depository)
    category = categories(:food_and_drink)
    view_params = {
      start_date: "2026-08-01", end_date: "2026-08-31",
      money_flow_account_ids: [ account.id ],
      spending_category_ids: [ category.id ]
    }

    get root_path(view_params)
    assert_response :ok

    # Applying money flow's account filter keeps the spending trend's filter
    # (and the custom range); its own accounts come from the checkboxes.
    assert_select "#money-flow-section form input[type='hidden'][name='spending_category_ids[]'][value='#{category.id}']"
    assert_select "#money-flow-section form input[type='hidden'][name='start_date'][value='2026-08-01']"
    assert_select "#money-flow-section form input[type='hidden'][name='money_flow_account_ids[]']", count: 0

    # ...and the other way round.
    assert_select "#spending-trend-section form input[type='hidden'][name='money_flow_account_ids[]'][value='#{account.id}']"
    assert_select "#spending-trend-section form input[type='hidden'][name='spending_category_ids[]']", count: 0

    # The custom range form keeps every widget's filters.
    assert_select "form#range-bar-custom input[type='hidden'][name='money_flow_account_ids[]'][value='#{account.id}']"
    assert_select "form#range-bar-custom input[type='hidden'][name='spending_category_ids[]'][value='#{category.id}']"

    # Picking a preset range keeps every widget's filters but drops the custom range.
    period_link = dashboard_link_params("a[href*='period=last_90_days']")
    assert_equal [ account.id ], period_link["money_flow_account_ids"]
    assert_equal [ category.id ], period_link["spending_category_ids"]
    assert_nil period_link["start_date"]
    assert_nil period_link["end_date"]
  end

  test "customize mode focuses the widget that was just added back, or its re-add button once hidden" do
    @user.update_dashboard_section_hidden("net_worth_chart", true)

    get root_path(customize: true, hidden_section: "net_worth_chart")
    assert_select "form[action='#{dashboard_section_hidden_path("net_worth_chart")}'] button[autofocus]"

    get root_path(customize: true, shown_section: "balance_sheet")
    assert_select "section[data-section-key='balance_sheet'][autofocus]"
  end

  test "dashboard points to Customize when every widget is hidden" do
    PagesController::DASHBOARD_SECTION_LAYOUTS.each_key { |key| @user.update_dashboard_section_hidden(key, true) }

    get root_path

    assert_response :ok
    assert_select "section[data-section-key]", count: 0
    assert_select "p", text: I18n.t("pages.dashboard.customize.all_hidden_title")
  end

  test "dashboard skips the data queries of hidden widgets" do
    %w[cashflow_sankey outflows_donut money_flow spending_trend].each { |key| @user.update_dashboard_section_hidden(key, true) }
    IncomeStatement.any_instance.expects(:income_totals).never
    IncomeStatement.any_instance.expects(:expense_totals).never
    IncomeStatement.any_instance.expects(:net_category_totals).never
    IncomeStatement.any_instance.expects(:daily_expense_series).never
    IncomeStatement.any_instance.expects(:daily_expense_category_ids).never
    PagesController.any_instance.expects(:build_money_flow_data).never
    PagesController.any_instance.expects(:build_spending_trend_data).never

    get root_path, params: { spending_category_ids: [ categories(:food_and_drink).id ] }

    assert_response :ok
    assert_select "section[data-section-key='net_worth_chart']"
  end

  test "update_section_hidden rejects unknown sections" do
    patch dashboard_section_hidden_path("not_a_widget"), params: { hidden: true }

    assert_response :not_found
    assert_equal [], @user.reload.dashboard_hidden_sections
  end

  test "update_preferences ignores malformed dashboard_section_layout without erroring" do
    assert_no_changes -> { @user.reload.dashboard_section_height("net_worth_chart") } do
      patch "/dashboard/preferences", params: {
        preferences: { dashboard_section_layout: "not-a-hash" }
      }, as: :json
    end

    assert_response :ok
  end

  test "dashboard memoizes income statement period totals while rendering" do
    income_statement = IncomeStatement.new(@family)
    IncomeStatement.stubs(:new).returns(income_statement)

    fake_expense_period_total = IncomeStatement::PeriodTotal.new(
      classification: "expense",
      total: 0,
      currency: @family.currency,
      category_totals: []
    )

    fake_income_period_total = IncomeStatement::PeriodTotal.new(
      classification: "income",
      total: 0,
      currency: @family.currency,
      category_totals: []
    )

    income_statement.expects(:build_period_total)
      .with(classification: "expense", period: kind_of(Period), tag_ids: nil)
      .once
      .returns(fake_expense_period_total)

    income_statement.expects(:build_period_total)
      .with(classification: "income", period: kind_of(Period), tag_ids: nil)
      .once
      .returns(fake_income_period_total)

    get root_path

    assert_response :ok
  end

  test "intro page requires guest role" do
    get intro_path

    assert_redirected_to root_path
    assert_equal "Intro is only available to guest users.", flash[:alert]
  end

  test "intro page is accessible for guest users" do
    sign_in @intro_user

    get intro_path

    assert_response :ok
  end

  test "dashboard renders sankey chart with subcategories" do
    # Create parent category with subcategory
    parent_category = @family.categories.create!(name: "Shopping", color: "#FF5733")
    subcategory = @family.categories.create!(name: "Groceries", parent: parent_category, color: "#33FF57")

    # Create transactions using helper
    create_transaction(account: @family.accounts.first, name: "General shopping", amount: 100, category: parent_category)
    create_transaction(account: @family.accounts.first, name: "Grocery store", amount: 50, category: subcategory)

    get root_path
    assert_response :ok
    assert_select "[data-controller='sankey-chart']"
  end

  test "dashboard renders sankey chart zoom controls and stable node ids" do
    parent_category = @family.categories.create!(name: "Shopping", color: "#FF5733")
    subcategory = @family.categories.create!(name: "Groceries", parent: parent_category, color: "#33FF57")

    create_transaction(account: @family.accounts.first, name: "General shopping", amount: 100, category: parent_category)
    create_transaction(account: @family.accounts.first, name: "Grocery store", amount: 50, category: subcategory)

    get root_path

    assert_response :ok
    assert_select "[data-sankey-chart-target='zoomOutButton'][hidden]", count: 2

    chart = css_select("[data-controller='sankey-chart']").first
    sankey_data = JSON.parse(chart["data-sankey-chart-data-value"])

    assert_includes sankey_data.fetch("nodes").map { |node| node.fetch("id") }, "cash_flow_node"
    assert sankey_data.fetch("nodes").any? { |node| node.fetch("id").start_with?("expense_") }
  end

  test "dashboard sankey sends income subcategories straight to cash flow, without their parent" do
    income = @family.categories.create!(name: "Earnings", color: "#33FF57")
    salary = @family.categories.create!(name: "Salary", parent: income, color: "#33FF57")
    interest = @family.categories.create!(name: "Interest", parent: income, color: "#33FF57")
    create_transaction(account: @family.accounts.first, name: "Payday", amount: -1000, category: salary)
    create_transaction(account: @family.accounts.first, name: "Bank interest", amount: -20, category: interest)
    create_transaction(account: @family.accounts.first, name: "Odd job", amount: -5, category: income)

    get root_path
    assert_response :ok

    data = JSON.parse(css_select("[data-controller='sankey-chart']").first["data-sankey-chart-data-value"])
    nodes = data.fetch("nodes")
    flows_to_cash_flow = data.fetch("links").select { |link| nodes[link.fetch("target")].fetch("id") == "cash_flow_node" }
      .to_h { |link| [ nodes[link.fetch("source")].fetch("name"), link.fetch("value") ] }

    assert_equal 1000.0, flows_to_cash_flow.fetch("Salary")
    assert_equal 20.0, flows_to_cash_flow.fetch("Interest")
    assert_equal 5.0, flows_to_cash_flow.fetch("Earnings"), "only what's filed on the parent itself"
  end

  test "dashboard sankey shows investment contributions as invested when they are not spending" do
    @family.update!(investment_contributions_as_spending: false)
    category = @family.categories.create!(name: "Shopping", color: "#FF5733")
    income_category = @family.categories.create!(name: "Salary", color: "#33FF57")
    create_transaction(account: @family.accounts.first, name: "Payday", amount: -1000, category: income_category)
    create_transaction(account: @family.accounts.first, name: "Shopping trip", amount: 100, category: category)
    create_transaction(account: @family.accounts.first, name: "To ISA", amount: 400, category: nil, kind: "investment_contribution")

    get root_path
    assert_response :ok

    chart = css_select("[data-controller='sankey-chart']").first
    nodes = JSON.parse(chart["data-sankey-chart-data-value"]).fetch("nodes").index_by { |node| node.fetch("id") }

    assert_equal 400.0, nodes.fetch("invested_node").fetch("value")
    assert_equal I18n.t("pages.dashboard.cashflow_preview.node_labels.invested"), nodes.fetch("invested_node").fetch("name")
    assert nodes.keys.none? { |id| id.start_with?("expense_") && nodes[id].fetch("value") == 400.0 }
  end

  test "dashboard sankey balances a deficit when outflows exceed income" do
    @family.update!(investment_contributions_as_spending: false)
    category = @family.categories.create!(name: "Shopping", color: "#FF5733")
    income_category = @family.categories.create!(name: "Salary", color: "#33FF57")
    create_transaction(account: @family.accounts.first, name: "Payday", amount: -1000, category: income_category)
    create_transaction(account: @family.accounts.first, name: "Shopping trip", amount: 700, category: category)
    create_transaction(account: @family.accounts.first, name: "To ISA", amount: 500, category: nil, kind: "investment_contribution")

    get root_path
    assert_response :ok

    data = JSON.parse(css_select("[data-controller='sankey-chart']").first["data-sankey-chart-data-value"])
    nodes = data.fetch("nodes")
    index = nodes.each_with_index.to_h { |node, i| [ node.fetch("id"), i ] }
    links = data.fetch("links")
    center = index.fetch("cash_flow_node")

    assert_not index.key?("surplus_node")
    deficit = nodes[index.fetch("deficit_node")]
    assert_equal I18n.t("pages.dashboard.cashflow_preview.node_labels.deficit"), deficit.fetch("name")
    inflow = links.select { |link| link.fetch("target") == center }.sum { |link| link.fetch("value") }
    outflow = links.select { |link| link.fetch("source") == center }.sum { |link| link.fetch("value") }
    assert_in_delta outflow, inflow, 0.01, "the Cash Flow node must balance"
    assert links.any? { |link| link.fetch("source") == index.fetch("deficit_node") && link.fetch("target") == center },
      "the deficit flows into Cash Flow"
    assert_operator deficit.fetch("value"), :>=, 200.0, "at least the 200 by which this month's new outflows exceed the payday"
    capacity = nodes[center].fetch("value")
    assert_in_delta (500 / capacity * 100).round(1), nodes[index.fetch("invested_node")].fetch("percentage"), 0.05,
      "invested is a share of the Cash Flow node, which outflows size when they exceed income"
  end

  test "dashboard sankey nodes carry a stable filter_value, including opposite-direction subcategories" do
    parent_category = @family.categories.create!(name: "Shopping", color: "#FF5733")
    subcategory = @family.categories.create!(name: "Rebate Program", parent: parent_category, color: "#33FF57")

    # Parent nets as an expense; the subcategory nets as income (more refunded than spent),
    # which routes it into the "opposite_subs" branch as its own standalone node.
    create_transaction(account: @family.accounts.first, name: "Shopping trip", amount: 100, category: parent_category)
    create_transaction(account: @family.accounts.first, name: "Rebate refund", amount: -30, category: subcategory)

    get root_path
    assert_response :ok

    chart = css_select("[data-controller='sankey-chart']").first
    sankey_data = JSON.parse(chart["data-sankey-chart-data-value"])
    nodes = sankey_data.fetch("nodes")

    opposite_node = nodes.find { |node| node.fetch("id").start_with?("income_sub_") }
    assert_not_nil opposite_node, "expected an opposite-direction subcategory node"
    assert_equal subcategory.name, opposite_node["filter_value"]

    parent_node = nodes.find { |node| node.fetch("id") == "expense_#{parent_category.id}" }
    assert_equal parent_category.name, parent_node["filter_value"]
  end

  test "dashboard renders money flow widget" do
    get root_path

    assert_response :ok
    assert_select "[data-controller='bar-chart']"
  end

  test "dashboard money flow widget shows one bar per month of the dashboard range, scoped to the picked accounts" do
    # Dedicated account (rather than @family.accounts.first) so fixture
    # transactions on other accounts can't skew the computed totals.
    account = @family.accounts.create!(name: "Money Flow Test Checking", currency: @family.currency, balance: 0, accountable: Depository.new)
    first_month = 3.months.ago.beginning_of_month.to_date
    last_month = 1.month.ago.beginning_of_month.to_date
    create_transaction(account: account, name: "Groceries", amount: 50, date: last_month + 1.day)
    create_transaction(account: account, name: "Paycheck", amount: -200, date: last_month + 2.days)

    get root_path, params: {
      start_date: (first_month + 14.days).iso8601, end_date: last_month.end_of_month.iso8601,
      money_flow_account_ids: [ account.id ]
    }

    assert_response :ok
    bars = money_flow_bars

    assert_equal 3, bars.size
    # The first month is clipped to the range, so the bars add up to it.
    assert_equal (first_month + 14.days).iso8601, bars.first["start_date"]
    assert bars.first["partial"]
    assert_equal last_month.iso8601, bars.last["start_date"]
    assert_equal 50.0, bars.last["expense"]
    assert_equal 200.0, bars.last["income"]
    assert_not bars.last["partial"]
  end

  test "money flow summary shows a month's totals and the categories behind them" do
    account = @family.accounts.create!(name: "Money Flow Summary Checking", currency: @family.currency, balance: 0, accountable: Depository.new)
    month = 1.month.ago.beginning_of_month.to_date
    food = @family.categories.create!(name: "Money Flow Food")
    create_transaction(account: account, name: "Groceries", amount: 50, date: month + 1.day, category: food)
    create_transaction(account: account, name: "Paycheck", amount: -200, date: month + 2.days)

    get dashboard_money_flow_path, params: {
      start_date: month.iso8601, end_date: month.end_of_month.iso8601, month: 1, money_flow_account_ids: [ account.id ]
    }

    assert_response :ok
    assert_select "turbo-frame#money_flow_summary" do
      assert_select "p", text: I18n.l(month, format: :month_year).capitalize
      assert_select "*", text: money_text(150)
      assert_select "a[href*='#{CGI.escape("q[categories][]")}=Money+Flow+Food']", text: /#{Regexp.escape(money_text(50))}/
      assert_select "button", text: I18n.t("pages.dashboard.money_flow_summary.whole_range")
    end
  end

  test "dashboard money flow widget ignores account ids not accessible to the current user" do
    other_family = Family.create!(name: "Other Family", currency: "USD")
    other_account = other_family.accounts.create!(name: "Other Family Checking", currency: "USD", balance: 0, accountable: Depository.new)
    create_transaction(account: other_account, name: "Not mine", amount: 999)

    get root_path
    default_bars = money_flow_bars

    get root_path, params: { money_flow_account_ids: [ other_account.id ] }

    assert_response :ok
    filtered_bars = money_flow_bars

    # An id outside the current user's accessible accounts is dropped entirely
    # (money_flow_account_ids_param intersects against accessible ids), so the
    # widget falls back to its unfiltered "all accessible accounts" state
    # rather than scoping to a foreign account or erroring.
    assert_equal default_bars, filtered_bars
  end

  test "dashboard money flow widget excludes accounts ineligible for cashflow totals from its account filter" do
    excluded_account = @family.accounts.create!(
      name: "Excluded From Reports",
      currency: @family.currency,
      balance: 0,
      exclude_from_reports: true,
      accountable: Depository.new
    )

    get root_path

    assert_response :ok
    assert_select "input[type='checkbox'][value=?]", excluded_account.id.to_s, count: 0
  end

  test "dashboard money flow widget ignores account ids excluded from cashflow totals" do
    excluded_account = @family.accounts.create!(
      name: "Excluded From Reports",
      currency: @family.currency,
      balance: 0,
      exclude_from_reports: true,
      accountable: Depository.new
    )
    create_transaction(account: excluded_account, name: "Not counted", amount: 999)

    get root_path
    default_bars = money_flow_bars

    get root_path, params: { money_flow_account_ids: [ excluded_account.id ] }

    assert_response :ok
    filtered_bars = money_flow_bars

    # An account excluded from reports is visible/accessible but not eligible
    # for cashflow totals, so selecting only it must fall back to the
    # unfiltered state instead of silently computing to zero.
    assert_equal default_bars, filtered_bars
  end

  test "dashboard money flow income/expense links exclude pending transactions" do
    get root_path

    assert_response :ok
    assert_select "a[href*='q%5Btypes%5D%5B%5D=income'][href*='q%5Bstatus%5D%5B%5D=confirmed']"
    assert_select "a[href*='q%5Btypes%5D%5B%5D=expense'][href*='q%5Bstatus%5D%5B%5D=confirmed']"
  end

  test "dashboard money flow income/expense links stay scoped to eligible accounts by default" do
    excluded_account = @family.accounts.create!(
      name: "Excluded From Reports",
      currency: @family.currency,
      balance: 0,
      exclude_from_reports: true,
      accountable: Depository.new
    )

    get root_path

    assert_response :ok
    income_href = css_select("a[href*='q%5Btypes%5D%5B%5D=income']").first["href"]
    expense_href = css_select("a[href*='q%5Btypes%5D%5B%5D=expense']").first["href"]

    # The default (unfiltered) state must still pin the drill-down links to
    # the eligible accounts backing the displayed totals, not the broader
    # accessible-accounts set transactions_path defaults to when account_ids
    # is absent.
    assert_includes income_href, "q%5Baccount_ids%5D%5B%5D="
    assert_not_includes income_href, excluded_account.id.to_s
    assert_includes expense_href, "q%5Baccount_ids%5D%5B%5D="
    assert_not_includes expense_href, excluded_account.id.to_s
  end

  test "dashboard money flow income/expense links omit account_ids when the default selection matches all accessible accounts" do
    # Plain @family fixture: every account is owned outright by family_admin,
    # none excluded from reports or tax-advantaged, so the widget's eligible
    # accounts exactly match Current.user.accessible_accounts (see #2955).
    get root_path

    assert_response :ok
    income_href = css_select("a[href*='q%5Btypes%5D%5B%5D=income']").first["href"]
    expense_href = css_select("a[href*='q%5Btypes%5D%5B%5D=expense']").first["href"]

    # With nothing to scope down from the transactions page's own default,
    # the link should skip enumerating every account id so the URL stays
    # short (long q[account_ids][] lists break forward-auth proxies in front
    # of self-hosted deployments, see #2955).
    assert_not_includes income_href, "q%5Baccount_ids%5D"
    assert_not_includes expense_href, "q%5Baccount_ids%5D"
  end

  test "dashboard money flow income/expense links keep account_ids when a subset of accounts is explicitly selected" do
    account = @family.accounts.first

    get root_path, params: { money_flow_account_ids: [ account.id ] }

    assert_response :ok
    income_href = css_select("a[href*='q%5Btypes%5D%5B%5D=income']").first["href"]
    expense_href = css_select("a[href*='q%5Btypes%5D%5B%5D=expense']").first["href"]

    # A deliberate, narrower selection never matches the full
    # accessible-accounts set, so the links must keep scoping to it instead
    # of silently falling back to "all accounts".
    assert_includes income_href, "q%5Baccount_ids%5D%5B%5D=#{account.id}"
    assert_includes expense_href, "q%5Baccount_ids%5D%5B%5D=#{account.id}"

    account_filter = "q%5Baccount_ids%5D%5B%5D="
    assert_equal 1, income_href.scan(account_filter).length
    assert_equal 1, expense_href.scan(account_filter).length
  end

  test "dashboard mounts the release highlight when the deployed release is unseen" do
    @user.update!(preferences: {})

    get root_path

    assert_response :ok
    assert_select "[data-controller='release-highlight'][data-release-highlight-tag-value=?]", Sure.version.to_release_tag
  end

  test "dashboard omits the release highlight once the deployed release was seen" do
    @user.mark_release_seen!(Sure.version.to_release_tag)

    get root_path

    assert_response :ok
    assert_select "[data-controller='release-highlight']", count: 0
  end

  test "changelog" do
    VCR.use_cassette("git_repository_provider/fetch_latest_release_notes") do
      get changelog_path
      assert_response :ok
      assert_select "[data-breadcrumbs]", text: /What's new/
    end
  end

  test "changelog with nil release notes" do
    # Mock the GitHub provider to return nil (simulating API failure or no releases)
    github_provider = mock
    github_provider.expects(:fetch_latest_release_notes).returns(nil)
    Provider::Registry.stubs(:get_provider).with(:github).returns(github_provider)

    get changelog_path
    assert_response :ok
    assert_select "h2", text: "Release notes unavailable"
    assert_select "a[href='https://github.com/we-promise/sure/releases']"
  end

  test "changelog with incomplete release notes" do
    # Mock the GitHub provider to return incomplete data (missing some fields)
    github_provider = mock
    incomplete_data = {
      avatar: nil,
      username: "maybe-finance",
      name: "Test Release",
      published_at: nil,
      body: nil
    }
    github_provider.expects(:fetch_latest_release_notes).returns(incomplete_data)
    Provider::Registry.stubs(:get_provider).with(:github).returns(github_provider)

    get changelog_path
    assert_response :ok
    assert_select "h2", text: "Test Release"
    # Should not crash even with nil values
  end

  test "feedback" do
    get feedback_path
    assert_response :ok
    assert_select "[data-breadcrumbs]", text: /Feedback/
  end

  test "dashboard renders spending trend widget" do
    get root_path

    assert_response :ok
    assert_select "#spending-trend-section"
  end

  test "dashboard spending trend stacks the range's spending by its top categories" do
    account, selected_month, previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    groceries = @family.categories.create!(name: "Spending Filter Groceries", parent: food)
    rent = @family.categories.create!(name: "Spending Filter Rent")
    create_transaction(account: account, name: "Groceries", amount: 40, date: selected_month, category: groceries)
    create_transaction(account: account, name: "Rent", amount: 500, date: selected_month + 9.days, category: rent)
    create_transaction(account: account, name: "Rent before", amount: 400, date: previous_month + 3.days, category: rent)

    get root_path, params: month_range(selected_month).merge(spending_category_ids: [ food.id, rent.id ])
    assert_response :ok

    data = spending_trend_chart_data
    # A month is shown by day; a subcategory counts towards its parent.
    assert_equal selected_month.end_of_month.day, data["buckets"].size
    assert_equal [ "Spending Filter Rent", "Spending Filter Food" ], data["series"].map { |s| s["name"] }
    assert_equal [ 0.0, 40.0 ], data["buckets"][0]["values"]
    assert_equal [ 500.0, 0.0 ], data["buckets"][9]["values"]
    assert_in_delta 540.0 / selected_month.end_of_month.day, data["average"], 0.01
    # Each bar opens its own day's spending.
    assert_includes data["buckets"][9]["href"], "start_date%5D=#{(selected_month + 9.days).iso8601}"
    # Compared with the same number of days before the range.
    assert_select "#spending-trend-section p", text: money_text(400)
    assert_select "#spending-trend-section p", text: "+35%"
  end

  test "dashboard spending trend groups a longer range by week, then by month" do
    get root_path, params: { period: "last_90_days" }
    assert_select "#spending-trend-section p", text: I18n.t("pages.dashboard.spending_trend.average.week")

    get root_path, params: { period: "last_365_days" }
    assert_select "#spending-trend-section p", text: I18n.t("pages.dashboard.spending_trend.average.month")
  end

  test "dashboard spending trend category filter narrows both months and the header totals" do
    account, selected_month, previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    rent = @family.categories.create!(name: "Spending Filter Rent")

    create_transaction(account: account, name: "Food now", amount: 30, date: selected_month, category: food)
    create_transaction(account: account, name: "Rent now", amount: 500, date: selected_month + 1.day, category: rent)
    create_transaction(account: account, name: "Food before", amount: 20, date: previous_month, category: food)
    create_transaction(account: account, name: "Rent before", amount: 500, date: previous_month + 1.day, category: rent)

    get root_path, params: month_range(selected_month).merge(spending_category_ids: [ food.id ])
    assert_response :ok

    assert_equal 30.0, spending_total
    assert_select "#spending-trend-section p", text: money_text(30)
    assert_select "#spending-trend-section p", text: money_text(20)
    assert_select "#spending-trend-section p", text: "+50%"
    assert_select "#spending-trend-section button", text: I18n.t("pages.dashboard.spending_trend.filter_categories", count: 1)
  end

  test "dashboard spending trend category filter includes a picked parent's subcategories" do
    account, selected_month, _previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    groceries = @family.categories.create!(name: "Spending Filter Groceries", parent: food)
    rent = @family.categories.create!(name: "Spending Filter Rent")

    create_transaction(account: account, name: "Food", amount: 10, date: selected_month, category: food)
    create_transaction(account: account, name: "Groceries", amount: 40, date: selected_month, category: groceries)
    create_transaction(account: account, name: "Rent", amount: 500, date: selected_month, category: rent)

    get root_path, params: month_range(selected_month).merge(spending_category_ids: [ food.id ])
    assert_equal 50.0, spending_total
    assert_select "#spending-trend-section input[name='spending_category_ids[]'][value='#{groceries.id}'][checked]"
    # Food's only subcategory: Food itself isn't counted on top of it.
    assert_select "#spending-trend-section button", text: I18n.t("pages.dashboard.spending_trend.filter_categories", count: 1)

    # A subcategory on its own counts only itself.
    get root_path, params: month_range(selected_month).merge(spending_category_ids: [ groceries.id ])
    assert_equal 40.0, spending_total
  end

  test "dashboard spending trend category filter offers the categories the chart is drawn from" do
    account, selected_month, previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    groceries = @family.categories.create!(name: "Spending Filter Groceries", parent: food)
    rent = @family.categories.create!(name: "Spending Filter Rent")
    unused = @family.categories.create!(name: "Spending Filter Unused")
    salary = @family.categories.create!(name: "Spending Filter Salary")

    create_transaction(account: account, name: "Groceries", amount: 40, date: selected_month, category: groceries)
    create_transaction(account: account, name: "Rent before", amount: 500, date: previous_month, category: rent)
    create_transaction(account: account, name: "No category", amount: 5, date: selected_month)
    create_transaction(account: account, name: "Paycheck", amount: -900, date: selected_month, category: salary)

    get root_path, params: month_range(selected_month)
    assert_response :ok

    offered = spending_trend_category_values
    # Spending in either month, plus the parent that keeps a subcategory's
    # place in the list, with Uncategorized first.
    assert_equal Category::UNCATEGORIZED_FILTER_VALUE, offered.first
    assert_includes offered, groceries.id
    assert_includes offered, food.id
    assert_includes offered, rent.id
    # Income and categories with no spending play no part in the chart.
    assert_not_includes offered, salary.id
    assert_not_includes offered, unused.id
    assert_select "#spending-trend-section input[name='spending_category_ids[]']:not([checked])", count: 0
    assert_select "#spending-trend-section button", text: I18n.t("pages.dashboard.spending_trend.filter_categories_all")
  end

  test "dashboard spending trend treats picking every offered category as unfiltered" do
    account, selected_month, previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    create_transaction(account: account, name: "Food", amount: 30, date: selected_month, category: food)
    create_transaction(account: account, name: "No category", amount: 5, date: previous_month)

    get root_path, params: month_range(selected_month)
    unfiltered = spending_trend_chart_data
    every_option = spending_trend_category_values

    get root_path, params: month_range(selected_month).merge(spending_category_ids: every_option)

    assert_equal unfiltered, spending_trend_chart_data
    assert_select "#spending-trend-section button", text: I18n.t("pages.dashboard.spending_trend.filter_categories_all")
    # Nothing is pinned, so another range's categories aren't left out.
    assert_nil dashboard_link_params("a[href*='period=last_90_days']")["spending_category_ids"]
  end

  test "dashboard spending trend filters uncategorized spending" do
    account, selected_month, _previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    create_transaction(account: account, name: "Food", amount: 30, date: selected_month, category: food)
    create_transaction(account: account, name: "No category", amount: 5, date: selected_month)

    get root_path, params: month_range(selected_month).merge(spending_category_ids: [ Category::UNCATEGORIZED_FILTER_VALUE ])

    assert_equal 5.0, spending_total
  end

  test "dashboard spending trend keeps a picked category with no spending in the range" do
    account, selected_month, _previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    rent = @family.categories.create!(name: "Spending Filter Rent")
    create_transaction(account: account, name: "Food", amount: 30, date: selected_month, category: food)
    create_transaction(account: account, name: "Rent", amount: 500, date: selected_month, category: rent)

    # A picked category keeps its option (and the filter) in a range where it
    # has no spending, rather than the filter silently resetting.
    get root_path, params: month_range(selected_month - 6.months).merge(spending_category_ids: [ food.id ])
    assert_includes spending_trend_category_values, food.id
    assert_select "#spending-trend-section button", text: I18n.t("pages.dashboard.spending_trend.filter_categories", count: 1)
  end

  test "dashboard spending trend ignores unknown and other families' category ids" do
    account, selected_month, _previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    create_transaction(account: account, name: "Food", amount: 30, date: selected_month, category: food)
    create_transaction(account: account, name: "No category", amount: 5, date: selected_month)

    other_family = Family.create!(name: "Other Family", currency: "USD")
    other_category = other_family.categories.create!(name: "Not mine")

    get root_path, params: month_range(selected_month)
    unfiltered = spending_trend_chart_data

    get root_path, params: month_range(selected_month).merge(spending_category_ids: [ other_category.id, "not-a-uuid", SecureRandom.uuid ])

    assert_response :ok
    assert_equal unfiltered, spending_trend_chart_data
    assert_not_includes spending_trend_category_values, other_category.id
    assert_select "#spending-trend-section button", text: I18n.t("pages.dashboard.spending_trend.filter_categories_all")
  end

  test "dashboard spending trend lists a category group whole, so picking one subcategory stays narrow" do
    account, selected_month, _previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    groceries = @family.categories.create!(name: "Spending Filter Groceries", parent: food)
    dining = @family.categories.create!(name: "Spending Filter Dining", parent: food)
    create_transaction(account: account, name: "Groceries", amount: 40, date: selected_month, category: groceries)

    get root_path, params: month_range(selected_month)
    # A sibling with no spending is still listed, so the parent/subcategory
    # cascade sees every child of Food...
    assert_includes spending_trend_category_values, dining.id

    get root_path, params: month_range(selected_month).merge(spending_category_ids: [ groceries.id ])

    # ...and picking Groceries alone leaves Food (and so Dining) unpicked,
    # instead of the cascade checking Food and widening the filter.
    assert_select "#spending-trend-section input[name='spending_category_ids[]'][value='#{groceries.id}'][checked]"
    assert_select "#spending-trend-section input[name='spending_category_ids[]'][value='#{food.id}']:not([checked])"
    assert_select "#spending-trend-section input[name='spending_category_ids[]'][value='#{dining.id}']:not([checked])"
    assert_select "#spending-trend-section button", text: I18n.t("pages.dashboard.spending_trend.filter_categories", count: 1)
  end

  test "dashboard controls drop a spending selection that covers every category" do
    account, selected_month, previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    create_transaction(account: account, name: "Food", amount: 30, date: selected_month, category: food)
    create_transaction(account: account, name: "No category", amount: 5, date: previous_month)

    get root_path, params: month_range(selected_month).merge(spending_category_ids: [ food.id, Category::UNCATEGORIZED_FILTER_VALUE ])
    assert_response :ok

    # Every category with spending is picked, which is the unfiltered state,
    # so no other control re-sends today's list.
    assert_select "input[type='hidden'][name='spending_category_ids[]']", count: 0
    assert_nil dashboard_link_params("a[href*='period=last_90_days']")["spending_category_ids"]
  end

  test "dashboard widget controls advance the address bar so their state survives a refresh" do
    get root_path

    assert_select "#money-flow-section form[data-turbo-frame='dashboard_sections'][data-turbo-action='advance']"
    assert_select "#spending-trend-section form[data-turbo-frame='dashboard_sections'][data-turbo-action='advance']"
    assert_select "a[href*='period=last_90_days'][data-turbo-frame='dashboard_sections'][data-turbo-action='advance']"
    assert_select "form#range-bar-custom[data-turbo-frame='dashboard_sections'][data-turbo-action='advance']"
  end

  test "dashboard drops unknown spending category ids while the spending widget is hidden, without its queries" do
    @user.update_dashboard_section_hidden("spending_trend", true)
    other_family = Family.create!(name: "Other Family", currency: "USD")
    other_category = other_family.categories.create!(name: "Not mine")
    mine = categories(:food_and_drink)
    IncomeStatement.any_instance.expects(:daily_expense_category_ids).never

    get root_path, params: { spending_category_ids: [ other_category.id, mine.id ] }

    assert_response :ok
    assert_equal [ mine.id ], dashboard_link_params("a[href*='period=last_90_days']")["spending_category_ids"]
  end

  test "hiding the spending widget drops a selection that covers every category" do
    account, selected_month, previous_month = spending_trend_filter_setup
    food = @family.categories.create!(name: "Spending Filter Food")
    create_transaction(account: account, name: "Food", amount: 30, date: selected_month, category: food)
    create_transaction(account: account, name: "No category", amount: 5, date: previous_month)

    patch dashboard_section_hidden_path("spending_trend"), params: month_range(selected_month).merge(
      hidden: true, spending_category_ids: [ food.id, Category::UNCATEGORIZED_FILTER_VALUE ]
    )

    assert_redirected_to root_path(month_range(selected_month).merge(customize: true, hidden_section: "spending_trend"))
  end

  test "dashboard hides the experimental Sankey comparison unless the user opts in" do
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))

    get root_path

    assert_response :ok
    assert_select "section[data-section-key='cashflow_sankey']"
    assert_select "#cashflow-preview", count: 0
    assert_cashflow_preview_opt_in checked: false
  end

  test "dashboard renders the experimental Sankey comparison once the user opts in" do
    @user.update!(preferences: (@user.preferences || {}).merge(
      "preview_features_enabled" => true,
      "cashflow_preview_enabled" => true
    ))

    get root_path

    assert_response :ok
    assert_select "#cashflow-preview"
    assert_cashflow_preview_opt_in checked: true
  end

  test "dashboard hides the Sankey comparison opt-in without preview features" do
    @user.update!(preferences: (@user.preferences || {}).merge(
      "preview_features_enabled" => false,
      "cashflow_preview_enabled" => true
    ))

    get root_path

    assert_response :ok
    assert_select "#cashflow-preview", count: 0
    assert_select "input[name='preferences[cashflow_preview_enabled]']", count: 0
  end

  test "update_preferences persists the Sankey comparison opt-in" do
    patch "/dashboard/preferences", params: { preferences: { cashflow_preview_enabled: true } }, as: :json
    assert_response :ok
    assert_equal true, @user.reload.cashflow_preview_enabled?

    patch "/dashboard/preferences", params: { preferences: { cashflow_preview_enabled: false } }, as: :json
    assert_response :ok
    assert_equal false, @user.reload.cashflow_preview_enabled?
  end

  test "an html Sankey comparison toggle redirects back to the dashboard" do
    patch "/dashboard/preferences",
      params: { preferences: { cashflow_preview_enabled: "1" } },
      headers: { "HTTP_REFERER" => root_url(period: "last_30_days") }

    assert_redirected_to root_url(period: "last_30_days")
    assert_equal true, @user.reload.cashflow_preview_enabled?

    patch "/dashboard/preferences",
      params: { preferences: { cashflow_preview_enabled: "0" } },
      headers: { "HTTP_REFERER" => root_url(period: "last_30_days") }

    assert_redirected_to root_url(period: "last_30_days")
    assert_equal false, @user.reload.cashflow_preview_enabled?
  end

  private
    def assert_cashflow_preview_opt_in(checked:)
      assert_select "form[action='#{dashboard_preferences_path}'][data-controller='auto-submit-form']" do
        assert_select "label[for='cashflow_preview_enabled']", text: /#{Regexp.escape(I18n.t("pages.dashboard.cashflow_preview.opt_in_title"))}/
        assert_select "input[type=checkbox][name='preferences[cashflow_preview_enabled]'][role=switch][data-auto-submit-form-target=auto]" do |inputs|
          assert_equal 1, inputs.size
          if checked
            assert inputs.first["checked"].present?
          else
            assert_nil inputs.first["checked"]
          end
        end
      end
    end

    def money_flow_bars
      JSON.parse(css_select("[data-controller='bar-chart']").first["data-bar-chart-data-value"])
    end

    def spending_trend_chart_data
      JSON.parse(css_select("[data-controller='spending-bars']").first["data-spending-bars-data-value"])
    end

    def spending_total
      spending_trend_chart_data.fetch("buckets").sum { |bucket| bucket.fetch("total") }
    end

    # The dashboard range covering exactly that calendar month.
    def month_range(month)
      { start_date: month.iso8601, end_date: month.end_of_month.iso8601 }
    end

    def dashboard_link_params(selector)
      Rack::Utils.parse_nested_query(URI.parse(css_select(selector).first["href"]).query)
    end

    def spending_trend_category_values
      css_select("#spending-trend-section input[name='spending_category_ids[]']").map { |input| input["value"] }
    end

    # A dedicated account, a fully past month, and the start of the
    # same-length period before it (what the widget compares against), so
    # fixture transactions (dated relative to today) stay out of the totals.
    def spending_trend_filter_setup
      account = @family.accounts.create!(name: "Spending Filter Checking", currency: @family.currency, balance: 0, accountable: Depository.new)
      month = 2.months.ago.beginning_of_month.to_date
      [ account, month, month - month.end_of_month.day.days ]
    end


    def money_text(amount)
      ApplicationController.helpers.format_money(Money.new(amount, @family.currency))
    end
end
