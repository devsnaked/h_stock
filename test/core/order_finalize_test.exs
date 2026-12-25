defmodule Core.OrderFinalizeTest do
  use Core.DataCase, async: false

  import Core.Fixtures

  alias Core.Audit.Entry
  alias Core.Orders

  @pdf "%PDF-1.4\n%%EOF"

  setup do
    %{
      seller: user_fixture(),
      manager: user_fixture(can_manage_orders: true),
      product: product_fixture()
    }
  end

  defp sale(seller, product, attrs) do
    {:ok, order} =
      Orders.register_order(
        Map.merge(%{items: [sale_item(product, 100)], delivery_status: :not_required}, attrs),
        actor: seller
      )

    order
  end

  defp attach(order, manager) do
    {:ok, _} =
      Orders.attach_receipt(%{order_id: order.id, filename: "pix.pdf", content: @pdf},
        actor: manager
      )
  end

  defp message(result) do
    assert {:error, error} = result
    Exception.message(error)
  end

  test "Pix só finaliza com o comprovante anexado; fica no log com quem fechou", %{
    seller: seller,
    manager: manager,
    product: product
  } do
    order = sale(seller, product, %{payment_method: :pix})

    assert message(Orders.finalize_order(order, %{}, actor: manager)) =~ "anexe o comprovante"

    attach(order, manager)
    {:ok, order} = Orders.finalize_order(order, %{}, actor: manager)

    assert order.finalized_at
    assert order.finalized_by_id == manager.id

    [entry] =
      Entry
      |> Ash.read!(authorize?: false)
      |> Enum.filter(&(&1.action == :order_finalized))

    assert entry.user_id == manager.id
    assert entry.summary =~ "pago em Pix"
    assert entry.summary =~ "1 comprovante"
  end

  test "dinheiro também pede comprovante (a foto das notas)", %{
    seller: seller,
    manager: manager,
    product: product
  } do
    order = sale(seller, product, %{payment_method: :cash})

    assert message(Orders.finalize_order(order, %{}, actor: manager)) =~ "anexe o comprovante"

    attach(order, manager)
    assert {:ok, %{finalized_at: %DateTime{}}} = Orders.finalize_order(order, %{}, actor: manager)
  end

  test "entrega em aberto e venda a prazo sem quitar não finalizam", %{
    seller: seller,
    manager: manager,
    product: product
  } do
    delivery = sale(seller, product, %{payment_method: :cash, delivery_status: :pending})
    attach(delivery, manager)

    assert message(Orders.finalize_order(delivery, %{}, actor: manager)) =~
             "entrega ainda não terminou"

    {:ok, delivered} = Orders.mark_delivered(delivery, actor: seller)
    assert {:ok, _} = Orders.finalize_order(delivered, %{}, actor: manager)

    credit =
      sale(seller, product, %{
        payment_method: :pix,
        customer_name: "Zé",
        payment_due_on: Core.Clock.today()
      })

    half = credit |> Orders.balance_due() |> Decimal.div(2) |> Decimal.round(2)
    credit = pay(credit, actor: manager, amount: half)

    # Tem comprovante, mas a parcela não cobre a conta.
    assert message(Orders.finalize_order(credit, %{}, actor: manager)) =~
             "ainda não cobrem o restante"

    paid = pay(credit, actor: manager)
    assert {:ok, _} = Orders.finalize_order(paid, %{}, actor: manager)
  end

  test "quem vendeu não finaliza a própria venda; o entregador também não", %{
    seller: seller,
    manager: manager,
    product: product
  } do
    order = sale(seller, product, %{payment_method: :cash})
    attach(order, manager)

    assert {:error, %Ash.Error.Forbidden{}} = Orders.finalize_order(order, %{}, actor: seller)

    assert {:error, %Ash.Error.Forbidden{}} =
             Orders.finalize_order(order, %{}, actor: driver_fixture())

    assert {:ok, _} = Orders.finalize_order(order, %{}, actor: admin_fixture())
  end

  test "pedido antigo, sem forma de pagamento, a recebe na finalização", %{
    seller: seller,
    manager: manager,
    product: product
  } do
    order = sale(seller, product, %{})
    assert order.payment_method == nil

    assert message(Orders.finalize_order(order, %{}, actor: manager)) =~ "forma de pagamento"

    attach(order, manager)

    assert {:ok, %{payment_method: :cash}} =
             Orders.finalize_order(order, %{payment_method: :cash}, actor: manager)
  end

  test "finalizado não perde comprovante, não troca a forma de pagamento nem volta à fila", %{
    seller: seller,
    manager: manager,
    product: product
  } do
    driver = driver_fixture()

    order =
      sale(seller, product, %{
        payment_method: :pix,
        delivery_status: :pending,
        driver_id: driver.id
      })

    {:ok, order} = Orders.mark_delivered(order, actor: driver)
    attach(order, manager)
    {:ok, order} = Orders.finalize_order(order, %{}, actor: manager)

    [receipt] = Ash.read!(Core.Orders.PaymentReceipt, authorize?: false)
    assert message(Orders.remove_receipt(receipt, actor: manager)) =~ "não perde o comprovante"

    assert message(Orders.edit_order(order, %{payment_method: :cash}, actor: manager)) =~
             "não troca a forma de pagamento"

    assert message(Orders.reopen_delivery(order, actor: manager)) =~ "não volta para a fila"

    assert message(Orders.finalize_order(order, %{}, actor: manager)) =~ "já foi finalizado"

    # O resto do pedido continua corrigível.
    assert {:ok, %{note: "portão azul"}} =
             Orders.edit_order(order, %{note: "portão azul"}, actor: manager)
  end
end
