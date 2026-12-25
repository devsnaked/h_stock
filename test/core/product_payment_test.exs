defmodule Core.ProductPaymentTest do
  @moduledoc """
  Pagamento de produto: o admin lança o que pagou pela mercadoria, fica
  registrado, e o faturamento do painel abate o valor pelo dia do pagamento.
  """
  use Core.DataCase, async: true

  import Core.Fixtures

  alias Core.Analytics
  alias Core.Clock
  alias Core.Inventory
  alias Core.Orders

  defp pay(actor, product, amount, attrs \\ %{}) do
    Inventory.register_product_payment(
      Map.merge(
        %{product_id: product.id, amount: Decimal.new(amount), paid_on: Clock.today()},
        attrs
      ),
      actor: actor
    )
  end

  setup do
    %{
      admin: admin_fixture(),
      product: product_fixture(price_per_gram: "0.10", stock_grams: 10_000)
    }
  end

  describe "lançamento" do
    test "o admin lança, fica registrado com quem lançou e entra no log", %{
      admin: admin,
      product: product
    } do
      {:ok, payment} = pay(admin, product, "350.00", %{note: "NF 123"})

      assert [listed] = Inventory.list_product_payments!(product.id, actor: admin)
      assert listed.id == payment.id
      assert Decimal.equal?(listed.amount, "350.00")
      assert listed.user.id == admin.id

      [entry] =
        Core.Audit.Entry
        |> Ash.read!(authorize?: false)
        |> Enum.filter(&(&1.action == :product_payment_registered))

      assert entry.subject_id == product.id
      assert entry.summary =~ "R$ 350,00"
      assert entry.summary =~ "NF 123"
    end

    test "quem gerencia estoque, sem ser admin, não lança nem lê", %{
      admin: admin,
      product: product
    } do
      manager = user_fixture(can_manage_stock: true)
      {:ok, _} = pay(admin, product, "10")

      assert {:error, %Ash.Error.Forbidden{}} = pay(manager, product, "10")
      assert Inventory.list_product_payments!(product.id, actor: manager) == []
      assert [_only_the_admins] = Inventory.list_product_payments!(product.id, actor: admin)
    end

    test "pagamento no futuro e valor zerado são recusados", %{admin: admin, product: product} do
      assert {:error, error} = pay(admin, product, "10", %{paid_on: Date.add(Clock.today(), 1)})
      assert Exception.message(error) =~ "não pode ser no futuro"

      assert {:error, _error} = pay(admin, product, "0")
      assert Inventory.list_product_payments!(product.id, actor: admin) == []
    end
  end

  describe "faturamento" do
    test "abate os pagamentos do período, pelo dia do pagamento", %{
      admin: admin,
      product: product
    } do
      today = Clock.today()

      # R$ 100,00 vendidos hoje.
      {:ok, _order} = Orders.register_order(%{items: [sale_item(product, 1_000)]}, actor: admin)

      {:ok, _} = pay(admin, product, "30.10")
      {:ok, _} = pay(admin, product, "9.80")
      # Pago no mês passado: é de outro recorte.
      {:ok, _} = pay(admin, product, "500", %{paid_on: Date.add(today, -40)})

      totals = Analytics.sales(admin, today, today, false, true).totals

      assert totals.revenue == 100.0
      assert totals.payments == 39.9
      assert totals.net_revenue == 60.1

      month = Analytics.sales(admin, Date.add(today, -45), today, false, true).totals
      assert month.net_revenue == -439.9
    end

    test "sem a régua do admin, os totais não trazem pagamento nenhum", %{
      admin: admin,
      product: product
    } do
      {:ok, _} = pay(admin, product, "30")
      today = Clock.today()

      totals = Analytics.sales(admin, today, today, false, false).totals

      refute Map.has_key?(totals, :payments)
      refute Map.has_key?(totals, :net_revenue)
    end
  end
end
