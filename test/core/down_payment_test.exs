defmodule Core.DownPaymentTest do
  @moduledoc """
  Pagamento dividido: a venda a prazo com uma entrada paga na hora e o
  restante no dia combinado.
  """
  use Core.DataCase, async: true

  import Core.Fixtures

  alias Core.Analytics
  alias Core.Clock
  alias Core.Inventory.Product
  alias Core.Orders

  # 1 kg a 0,10/g: R$ 100,00 de total.
  defp a_prazo(actor, product, down, grams \\ 1_000) do
    Orders.register_order(
      %{
        items: [sale_item(product, grams)],
        customer_name: "Dona Marta",
        payment_due_on: Date.add(Clock.today(), 10),
        down_payment: down
      },
      actor: actor
    )
  end

  defp stock_of(product), do: Ash.get!(Product, product.id, authorize?: false).stock_grams

  setup do
    %{
      admin: admin_fixture(),
      product: product_fixture(price_per_gram: "0.10", stock_grams: 10_000)
    }
  end

  describe "registro" do
    test "a entrada fica no pedido e o restante é o que vence", %{admin: admin, product: product} do
      {:ok, order} = a_prazo(admin, product, Decimal.new("40"))

      assert Decimal.equal?(order.total, "100.00")
      assert Decimal.equal?(order.down_payment, "40.00")
      assert Decimal.equal?(Orders.balance_due(order), "60.00")
      assert order.paid_at == nil
    end

    test "entrada igual ao total é recusada e o estoque não sai", %{
      admin: admin,
      product: product
    } do
      assert {:error, error} = a_prazo(admin, product, Decimal.new("100"))

      assert Exception.message(error) =~ "a entrada precisa ser menor que o total"
      assert Decimal.equal?(stock_of(product), 10_000)
    end

    test "na venda à vista não existe entrada", %{admin: admin, product: product} do
      {:ok, order} =
        Orders.register_order(
          %{items: [sale_item(product, 1_000)], down_payment: Decimal.new("30")},
          actor: admin
        )

      assert Decimal.equal?(order.down_payment, 0)
      assert Decimal.equal?(Orders.balance_due(order), order.total)
    end
  end

  describe "quitação" do
    test "os comprovantes recebem o restante, e o log diz quanto", %{
      admin: admin,
      product: product
    } do
      {:ok, order} = a_prazo(admin, product, Decimal.new("25"))
      paid = pay(order, actor: admin)

      assert paid.paid_at
      assert Decimal.equal?(paid.amount_received, "75.00")

      [entry] =
        Core.Audit.Entry
        |> Ash.read!(authorize?: false)
        |> Enum.filter(&(&1.action == :order_paid))

      assert entry.summary =~ "R$ 75,00"
      assert entry.summary =~ "entrada de R$ 25,00"
    end
  end

  describe "edição" do
    test "tirar peso até o total ficar abaixo da entrada é recusado e nada muda", %{
      admin: admin,
      product: product
    } do
      {:ok, order} = a_prazo(admin, product, Decimal.new("80"))
      order = Ash.load!(order, :items, authorize?: false)
      [item] = order.items

      assert {:error, error} =
               Orders.edit_order(order, %{items: [%{id: item.id, grams: Decimal.new(500)}]},
                 actor: admin
               )

      assert Exception.message(error) =~ "a entrada precisa ser menor que o total"
      assert Decimal.equal?(stock_of(product), 9_000)
    end

    test "a entrada se corrige enquanto a conta está aberta", %{admin: admin, product: product} do
      {:ok, order} = a_prazo(admin, product, Decimal.new("10"))
      {:ok, order} = Orders.edit_order(order, %{down_payment: Decimal.new("35")}, actor: admin)

      assert Decimal.equal?(Orders.balance_due(order), "65.00")
    end

    test "conta paga não troca a entrada", %{admin: admin, product: product} do
      {:ok, order} = a_prazo(admin, product, Decimal.new("10"))
      order = pay(order, actor: admin)

      assert {:error, error} =
               Orders.edit_order(order, %{down_payment: Decimal.new("35")}, actor: admin)

      assert Exception.message(error) =~ "a entrada não muda mais"
    end
  end

  describe "painel" do
    test "a entrada é caixa; a receber e vencido contam o que falta, recebido as parcelas", %{
      admin: admin,
      product: product
    } do
      today = Clock.today()

      # À vista: R$ 50,00 no caixa.
      {:ok, _cash} =
        Orders.register_order(%{items: [sale_item(product, 500)]}, actor: admin)

      # A prazo de R$ 100,00 com R$ 30,00 de entrada e R$ 20,00 já recebidos.
      {:ok, open} = a_prazo(admin, product, Decimal.new("30"))
      pay(open, actor: admin, amount: "20")

      # A prazo de R$ 100,00 com R$ 40,00 de entrada, já quitado.
      {:ok, paid} = a_prazo(admin, product, Decimal.new("40"))
      pay(paid, actor: admin)

      sales = Analytics.sales(admin, today, today, false, false)

      assert sales.totals.revenue == 250.0
      assert sales.totals.cash == 120.0
      # O vendido a prazo é o do dia da venda: não encolhe com o que se recebe.
      assert sales.totals.credit == 130.0

      receivables = Analytics.receivables(admin, today, today)

      assert receivables.open == %{orders: 1, total: 50.0}
      assert receivables.period.total == 130.0
      assert receivables.period.received == %{orders: 2, total: 80.0}
      assert receivables.period.received_late == 0
    end
  end
end
