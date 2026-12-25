defmodule Web.ViewerControllerTest do
  use Web.ConnCase, async: false

  import Inertia.Testing
  import Core.Fixtures

  alias Core.Orders

  setup %{conn: conn} do
    seller = user_fixture()
    product = product_fixture()

    {:ok, order} =
      Orders.register_order(
        %{
          items: [sale_item(product, 100)],
          delivery_status: :not_required,
          payment_method: :cash
        },
        actor: seller
      )

    viewer = user_fixture(role: :viewer)

    %{conn: log_in(conn, viewer), order: order, product: product, viewer: viewer}
  end

  test "abre as telas de consulta do admin, com os dados do admin", %{
    conn: conn,
    order: order,
    product: product
  } do
    assert %{user: %{readOnly: true, seesStock: true, seesOrders: true}} =
             inertia_props(get(conn, ~p"/pedidos"))

    assert inertia_component(get(conn, ~p"/usuarios")) == "Users/Index"
    assert inertia_component(get(conn, ~p"/auditoria")) == "Audit/Index"

    shown = inertia_props(get(conn, ~p"/pedidos/#{order.id}"))
    assert Map.has_key?(shown.order, :profit)
    assert Map.has_key?(shown.order, :receipts)
    assert Map.has_key?(shown.order, :editedAt)
    refute Map.has_key?(shown.order, :trackingPath)

    product_props = inertia_props(get(conn, ~p"/produtos/#{product.id}"))
    assert Map.has_key?(product_props, :payments)
    assert [_ | _] = product_props.movements

    {:ok, customer} = Orders.create_customer(%{name: "Seu Zé"}, actor: user_fixture(role: :admin))

    customers = inertia_props(get(conn, ~p"/clientes"))
    assert customers.canManage == false
    assert Enum.any?(customers.customers, &(&1.id == customer.id))

    assert %{customer: %{id: _}, canManage: false} =
             inertia_props(get(conn, ~p"/clientes/#{customer.id}"))
  end

  test "escrita e formulário voltam com o aviso, sem mudar nada", %{
    conn: conn,
    order: order,
    product: product,
    viewer: viewer
  } do
    {:ok, customer} = Orders.create_customer(%{name: "Seu Zé"}, actor: user_fixture(role: :admin))

    for refused <- [
          post(conn, ~p"/pedidos/#{order.id}/cancelar", %{}),
          post(conn, ~p"/produtos/#{product.id}/pagamentos", %{"amount" => "10,00"}),
          post(conn, ~p"/clientes", %{"name" => "Outro"}),
          put(conn, ~p"/clientes/#{customer.id}", %{"phone" => "11 99999-0000"}),
          get(conn, ~p"/pedidos/novo"),
          get(conn, ~p"/usuarios/novo"),
          get(conn, ~p"/pedidos/#{order.id}/editar")
        ] do
      assert redirected_to(refused)
      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "Perfil de visualização"
    end

    assert Ash.get!(Orders.Order, order.id, authorize?: false).status == :completed
    assert Ash.get!(Orders.Customer, customer.id, authorize?: false).phone == nil

    # O plug é só a mensagem: quem recusa é a policy.
    assert {:error, %Ash.Error.Forbidden{}} =
             Orders.update_customer(customer, %{phone: "11 99999-0000"}, actor: viewer)

    assert {:error, %Ash.Error.Forbidden{}} =
             Orders.create_customer(%{name: "Outro"}, actor: viewer)
  end

  test "a própria conta continua dele", %{conn: conn} do
    assert inertia_component(get(conn, ~p"/seguranca")) == "Security"
  end

  test "liberado para vender, abre a venda e registra — e só isso", %{
    order: order,
    product: product,
    viewer: viewer
  } do
    {:ok, viewer} =
      Core.Accounts.User.set_permissions(viewer, %{role: :viewer, can_register_orders: true},
        authorize?: false
      )

    conn = log_in(build_conn(), viewer)

    assert %{user: %{readOnly: true, registersOrders: true}} =
             inertia_props(get(conn, ~p"/pedidos/novo"))

    created =
      post(conn, ~p"/pedidos", %{
        "customer_name" => "Cliente Balcão",
        "payment_method" => "pix",
        "items" => [
          %{
            "product_id" => product.id,
            "batch_id" => batch_of(product).id,
            "quantity" => "100",
            "unit" => "g"
          }
        ]
      })

    assert %{id: id} = redirected_params(created)
    assert Ash.get!(Orders.Order, id, authorize?: false).user_id == viewer.id

    refused = post(conn, ~p"/pedidos/#{order.id}/cancelar", %{})
    assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "registra pedidos, mas não altera"
    assert Ash.get!(Orders.Order, order.id, authorize?: false).status == :completed
  end
end
