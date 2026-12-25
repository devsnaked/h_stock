defmodule Web.ProductPaymentControllerTest do
  @moduledoc "Aba de pagamentos do produto e o abatimento no faturamento do painel."
  use Web.ConnCase, async: true

  import Inertia.Testing
  import Core.Fixtures

  alias Core.Inventory
  alias Core.Inventory.ProductPayment
  alias Core.Orders

  setup do
    %{product: product_fixture(price_per_gram: "0.10", stock_grams: 10_000)}
  end

  describe "aba de pagamentos" do
    test "o admin lança em reais e volta para a aba", %{conn: conn, product: product} do
      admin = admin_fixture()
      yesterday = Date.add(Core.Clock.today(), -1)

      conn =
        conn
        |> log_in(admin)
        |> post(~p"/produtos/#{product.id}/pagamentos", %{
          "amount" => "1234,56",
          "paid_on" => Date.to_iso8601(yesterday),
          "note" => "Fornecedor Silva"
        })

      assert redirected_to(conn) == ~p"/produtos/#{product.id}?aba=pagamentos"

      assert [payment] = Ash.read!(ProductPayment, authorize?: false)
      assert Decimal.equal?(payment.amount, "1234.56")
      assert payment.paid_on == yesterday
      assert payment.note == "Fornecedor Silva"

      shown = get(recycle(conn) |> log_in(admin), ~p"/produtos/#{product.id}")

      assert %{payments: [%{amount: 1234.56, userName: name}], today: _} = inertia_props(shown)
      assert name == admin.name
    end

    test "sem dia, vale hoje; sem valor, volta com o erro", %{conn: conn, product: product} do
      conn = log_in(conn, admin_fixture())

      post(conn, ~p"/produtos/#{product.id}/pagamentos", %{"amount" => "50,00"})
      assert [%{paid_on: paid_on}] = Ash.read!(ProductPayment, authorize?: false)
      assert paid_on == Core.Clock.today()

      refused = post(conn, ~p"/produtos/#{product.id}/pagamentos", %{"amount" => ""})
      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "valor pago"
      assert length(Ash.read!(ProductPayment, authorize?: false)) == 1
    end

    test "quem gerencia estoque não lança, e a aba nem vira prop", %{conn: conn, product: product} do
      conn = log_in(conn, user_fixture(can_manage_stock: true))

      refused = post(conn, ~p"/produtos/#{product.id}/pagamentos", %{"amount" => "50,00"})
      assert Phoenix.Flash.get(refused.assigns.flash, :error)
      assert Ash.read!(ProductPayment, authorize?: false) == []

      props = inertia_props(get(conn, ~p"/produtos/#{product.id}"))
      refute Map.has_key?(props, :payments)
    end
  end

  describe "listagem do estoque" do
    test "o card do admin traz o custo da compra e o que já se pagou", %{
      conn: conn,
      product: product
    } do
      admin = admin_fixture()
      # A venda baixa o saldo, mas não o custo da compra: o que se deve ao
      # fornecedor é pelo que entrou, não pelo que sobrou.
      {:ok, _} = Orders.register_order(%{items: [sale_item(product, 1_000)]}, actor: admin)

      for amount <- ["35", "15.50"] do
        {:ok, _} =
          Inventory.register_product_payment(
            %{product_id: product.id, amount: Decimal.new(amount), paid_on: Core.Clock.today()},
            actor: admin
          )
      end

      unpaid = product_fixture(stock_grams: 500, cost_per_gram: "0.04")

      %{products: listed} = inertia_props(get(log_in(conn, admin), ~p"/produtos"))
      by_id = Map.new(listed, &{&1.id, &1})

      assert %{purchasedCost: 200.0, paidTotal: 50.5} = by_id[product.id]
      assert %{purchasedCost: 20.0, paidTotal: +0.0} = by_id[unpaid.id]
    end

    test "quem gerencia estoque sem ser admin não recebe nenhum dos dois", %{conn: conn} do
      conn = log_in(conn, user_fixture(can_manage_stock: true))

      %{products: [listed]} = inertia_props(get(conn, ~p"/produtos"))
      refute Map.has_key?(listed, :purchasedCost)
      refute Map.has_key?(listed, :paidTotal)
    end
  end

  describe "painel" do
    test "o faturamento do admin vem com os pagamentos abatidos", %{conn: conn, product: product} do
      admin = admin_fixture()
      {:ok, _} = Orders.register_order(%{items: [sale_item(product, 1_000)]}, actor: admin)

      {:ok, _} =
        Inventory.register_product_payment(
          %{product_id: product.id, amount: Decimal.new("35"), paid_on: Core.Clock.today()},
          actor: admin
        )

      props = inertia_props(get_partial(log_in(conn, admin), ~p"/", "Dashboard", ["sales"]))

      assert props.sales.totals.revenue == 100.0
      assert props.sales.totals.payments == 35.0
      assert props.sales.totals.netRevenue == 65.0
    end

    test "quem vê vendas sem ser admin não recebe pagamento nenhum", %{
      conn: conn,
      product: product
    } do
      admin = admin_fixture()

      {:ok, _} =
        Inventory.register_product_payment(
          %{product_id: product.id, amount: Decimal.new("35"), paid_on: Core.Clock.today()},
          actor: admin
        )

      employee = user_fixture(can_view_dashboard: true, dashboard_sections: [:sales])
      {:ok, _} = Orders.register_order(%{items: [sale_item(product, 1_000)]}, actor: employee)

      props = inertia_props(get_partial(log_in(conn, employee), ~p"/", "Dashboard", ["sales"]))

      assert props.sales.totals.revenue == 100.0
      refute Map.has_key?(props.sales.totals, :payments)
      refute Map.has_key?(props.sales.totals, :netRevenue)
    end
  end
end
