defmodule Web.DownPaymentControllerTest do
  @moduledoc "Pagamento dividido pela tela: entrada no registro e na edição do pedido."
  use Web.ConnCase, async: true

  import Inertia.Testing
  import Core.Fixtures

  alias Core.Orders.Order

  setup %{conn: conn} do
    employee = user_fixture()
    # 1 kg a 0,10/g: R$ 100,00.
    product = product_fixture(price_per_gram: "0.10", stock_grams: 5_000)

    %{conn: log_in(conn, employee), product: product}
  end

  defp venda(conn, product, params) do
    post(
      conn,
      ~p"/pedidos",
      Map.merge(
        %{
          "items" => [
            %{
              "product_id" => product.id,
              "batch_id" => batch_of(product).id,
              "quantity" => "1",
              "unit" => "kg"
            }
          ],
          "customer_name" => "Dona Marta",
          "payment_method" => "pix",
          "payment_due_on" => Date.to_iso8601(Date.add(Core.Clock.today(), 7))
        },
        params
      )
    )
  end

  test "a prazo com entrada: grava a entrada e a tela do pedido mostra o restante", %{
    conn: conn,
    product: product
  } do
    created = venda(conn, product, %{"on_credit" => true, "down_payment" => "40,00"})

    assert %{id: id} = redirected_params(created)
    assert Decimal.equal?(Ash.get!(Order, id, authorize?: false).down_payment, "40.00")

    shown = get(conn, ~p"/pedidos/#{id}")
    assert %{order: %{downPayment: 40.0, balanceDue: 60.0, total: 100.0}} = inertia_props(shown)
  end

  test "à vista não leva a entrada que ficou digitada", %{conn: conn, product: product} do
    created = venda(conn, product, %{"on_credit" => false, "down_payment" => "40,00"})

    assert %{id: id} = redirected_params(created)
    assert Decimal.equal?(Ash.get!(Order, id, authorize?: false).down_payment, 0)
  end

  test "entrada que cobre o total volta com o erro no campo e não vende", %{
    conn: conn,
    product: product
  } do
    refused = venda(conn, product, %{"on_credit" => true, "down_payment" => "100,00"})

    assert redirected_to(refused) == ~p"/pedidos/novo"
    assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "menor que o total"
    assert Ash.read!(Order, authorize?: false) == []
  end

  test "a edição corrige a entrada", %{conn: conn, product: product} do
    %{id: id} =
      redirected_params(venda(conn, product, %{"on_credit" => true, "down_payment" => "10,00"}))

    order = Ash.get!(Order, id, authorize?: false)

    updated =
      put(conn, ~p"/pedidos/#{id}", %{
        "customer_name" => order.customer_name,
        "on_credit" => true,
        "payment_due_on" => Date.to_iso8601(order.payment_due_on),
        "down_payment" => "25,50"
      })

    assert redirected_to(updated) == ~p"/pedidos/#{id}"
    assert Decimal.equal?(Ash.get!(Order, id, authorize?: false).down_payment, "25.50")
  end
end
