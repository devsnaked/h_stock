defmodule Core.ViewerTest do
  @moduledoc """
  O visualizador enxerga tudo o que o admin enxerga e não faz nada — pelas
  policies, não pela tela.
  """
  use Core.DataCase, async: false

  import Core.Fixtures

  alias Core.Accounts.User
  alias Core.Inventory
  alias Core.Orders

  @pdf "%PDF-1.4\n%%EOF"

  setup do
    seller = user_fixture()
    manager = user_fixture(can_manage_orders: true)
    product = product_fixture()

    {:ok, order} =
      Orders.register_order(
        %{items: [sale_item(product, 100)], delivery_status: :not_required, payment_method: :pix},
        actor: seller
      )

    {:ok, receipt} =
      Orders.attach_receipt(%{order_id: order.id, filename: "pix.pdf", content: @pdf},
        actor: manager
      )

    {:ok, _} =
      Inventory.register_product_payment(
        %{product_id: product.id, amount: Decimal.new("10"), paid_on: Core.Clock.today()},
        actor: admin_fixture()
      )

    # Pedir flag de estoque ou de pedidos para o visualizador não adianta: o
    # domínio zera, como faz com o entregador.
    viewer = user_fixture(role: :viewer, can_manage_stock: true, can_manage_orders: true)

    %{
      viewer: viewer,
      seller: seller,
      manager: manager,
      product: product,
      order: order,
      receipt: receipt
    }
  end

  test "não carrega flag nenhuma", %{viewer: viewer} do
    refute viewer.can_manage_stock
    refute viewer.can_manage_orders

    assert Core.Accounts.Permissions.dashboard_sections(viewer) ==
             Core.Accounts.Permissions.dashboard_sections()
  end

  test "enxerga o que é do admin: pedidos da equipe, estoque, pagamentos, comprovantes, log e equipe",
       %{viewer: viewer, order: order, product: product, receipt: receipt, seller: seller} do
    assert [%{id: id}] = Orders.list_orders!(actor: viewer)
    assert id == order.id
    assert [_ | _] = Inventory.list_movements_for_product!(product.id, actor: viewer)
    assert [_] = Inventory.list_product_payments!(product.id, actor: viewer)
    assert {:ok, %{content: @pdf}} = Orders.receipt_file(order.id, receipt.id, actor: viewer)
    assert [_ | _] = Ash.read!(Core.Audit.Entry, actor: viewer)
    assert seller.id in Enum.map(User.list!(actor: viewer), & &1.id)
  end

  test "não faz nada: venda, estoque, produto, pagamento, comprovante, pedido, equipe",
       %{viewer: viewer, order: order, product: product, receipt: receipt, seller: seller} do
    forbidden = fn result -> assert {:error, %Ash.Error.Forbidden{}} = result end

    forbidden.(Orders.register_order(%{items: [sale_item(product, 100)]}, actor: viewer))
    forbidden.(Orders.cancel_order(order, %{}, actor: viewer))
    forbidden.(Orders.edit_order(order, %{note: "x"}, actor: viewer))
    forbidden.(Orders.finalize_order(order, %{}, actor: viewer))
    forbidden.(Orders.remove_receipt(receipt, actor: viewer))

    forbidden.(
      Orders.attach_receipt(%{order_id: order.id, filename: "a.pdf", content: @pdf},
        actor: viewer
      )
    )

    forbidden.(Inventory.add_stock(product, Decimal.new(100), Decimal.new("0.01"), actor: viewer))
    forbidden.(Inventory.update_product(product, %{name: "Outro"}, actor: viewer))

    forbidden.(
      Inventory.correct_batch_cost(batch_of(product), Decimal.new("0.01"), actor: viewer)
    )

    forbidden.(
      Inventory.register_product_payment(
        %{product_id: product.id, amount: Decimal.new("1"), paid_on: Core.Clock.today()},
        actor: viewer
      )
    )

    forbidden.(User.set_active(seller, false, actor: viewer))
    forbidden.(User.set_permissions(seller, %{can_manage_stock: true}, actor: viewer))
  end

  describe "visualizador que registra pedidos" do
    setup %{viewer: viewer} do
      {:ok, seller_viewer} =
        User.set_permissions(viewer, %{role: :viewer, can_register_orders: true},
          authorize?: false
        )

      %{viewer: seller_viewer}
    end

    test "vende, com baixa no lote, e a venda é dele", %{viewer: viewer, product: product} do
      before = Ash.get!(Core.Inventory.Product, product.id, authorize?: false).stock_grams

      assert {:ok, order} =
               Orders.register_order(
                 %{
                   items: [sale_item(product, 100)],
                   delivery_status: :pending,
                   payment_method: :pix
                 },
                 actor: viewer
               )

      assert order.user_id == viewer.id
      after_sale = Ash.get!(Core.Inventory.Product, product.id, authorize?: false).stock_grams
      assert Decimal.equal?(Decimal.sub(before, after_sale), 100)
    end

    test "só registra: nem a própria venda ele cancela ou edita, e o resto continua fechado",
         %{viewer: viewer, product: product} do
      {:ok, own} =
        Orders.register_order(
          %{items: [sale_item(product, 100)], delivery_status: :pending, payment_method: :pix},
          actor: viewer
        )

      assert {:error, %Ash.Error.Forbidden{}} = Orders.cancel_order(own, %{}, actor: viewer)

      assert {:error, %Ash.Error.Forbidden{}} =
               Orders.edit_order(own, %{note: "x"}, actor: viewer)

      assert {:error, %Ash.Error.Forbidden{}} =
               Inventory.add_stock(product, Decimal.new(100), Decimal.new("0.01"), actor: viewer)
    end

    test "a flag é só do visualizador: nos outros perfis ela não fica de pé", %{viewer: viewer} do
      for role <- [:employee, :driver, :admin] do
        {:ok, changed} = User.set_permissions(viewer, %{role: role}, authorize?: false)
        refute changed.can_register_orders
      end
    end
  end
end
