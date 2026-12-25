defmodule Web.CustomerControllerTest do
  use Web.ConnCase, async: true

  import Inertia.Testing
  import Core.Fixtures

  alias Core.Orders

  setup do
    product = product_fixture(stock_grams: 10_000)
    seller = user_fixture(name: "Joana")
    manager = user_fixture(can_manage_orders: true)
    today = Core.Clock.today()

    sell = fn actor, attrs ->
      {:ok, order} =
        Orders.register_order(Map.merge(%{items: [sale_item(product, 100)]}, attrs),
          actor: actor
        )

      order
    end

    ana = sell.(seller, %{customer_name: "Ana Lúcia", payment_due_on: Date.add(today, 3)})
    late = sell.(user_fixture(), %{customer_name: "Bruno", payment_due_on: Date.add(today, 1)})
    _lia = sell.(seller, %{customer_name: "Lia"})

    Core.Repo.query!("update orders set payment_due_on = ? where id = ?", [
      Date.to_iso8601(Date.add(today, -4)),
      late.id
    ])

    %{seller: seller, manager: manager, ana: ana, late: late}
  end

  defp names(props), do: Enum.map(props.customers, & &1.name)

  describe "lista" do
    test "quem deve primeiro (o vencido antes), com os totais e o recorte", %{
      conn: conn,
      manager: manager
    } do
      conn = log_in(conn, manager)
      props = inertia_props(get(conn, ~p"/clientes"))

      assert names(props) == ["Bruno", "Ana Lúcia", "Lia"]
      assert %{customers: 3, owing: 2, overdueCustomers: 1} = props.totals
      assert props.canManage

      assert names(inertia_props(get(conn, ~p"/clientes?situacao=devendo"))) == [
               "Bruno",
               "Ana Lúcia"
             ]

      assert names(inertia_props(get(conn, ~p"/clientes?situacao=vencidos"))) == ["Bruno"]
      assert names(inertia_props(get(conn, ~p"/clientes?busca=LUCIA"))) == ["Ana Lúcia"]
      assert length(inertia_props(get(conn, ~p"/clientes?situacao=talvez")).customers) == 3
    end

    test "quem vende vê só a dívida das vendas dele", %{conn: conn, seller: seller} do
      props = inertia_props(get(log_in(conn, seller), ~p"/clientes"))

      # Bruno foi venda de outra pessoa: aparece, mas sem dívida.
      assert %{owing: 1, overdueCustomers: 0} = props.totals
      refute props.canManage
    end

    test "o entregador não entra", %{conn: conn} do
      conn = get(log_in(conn, driver_fixture()), ~p"/clientes")
      assert redirected_to(conn) == ~p"/entregas"
    end
  end

  describe "ficha" do
    test "o que deve, os pedidos em aberto e os recentes", %{
      conn: conn,
      manager: manager,
      late: late
    } do
      props = inertia_props(get(log_in(conn, manager), ~p"/clientes/#{late.customer_id}"))

      assert %{name: "Bruno", openOrders: 1, overdueOrders: 1} = props.customer
      assert [%{id: id}] = props.openOrders
      assert id == late.id
      assert props.totalOrders == 1
      assert props.stats.orders == 1
    end

    test "cliente que não existe volta para a lista", %{conn: conn, manager: manager} do
      conn = get(log_in(conn, manager), ~p"/clientes/#{Ecto.UUID.generate()}")
      assert redirected_to(conn) == ~p"/clientes"
    end
  end

  describe "cadastro" do
    test "o gestor cadastra e corrige; nome repetido volta com o motivo", %{
      conn: conn,
      manager: manager,
      ana: ana
    } do
      conn = log_in(conn, manager)

      created = post(conn, ~p"/clientes", %{"name" => "Caio", "phone" => "(11) 98888-7777"})
      assert %{id: id} = redirected_params(created)
      assert Orders.get_customer!(id, authorize?: false).phone == "(11) 98888-7777"

      refused = post(conn, ~p"/clientes", %{"name" => "ana lucia"})
      assert redirected_to(refused) == ~p"/clientes"
      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "já existe um cliente"

      updated =
        put(conn, ~p"/clientes/#{ana.customer_id}", %{"name" => "Ana L.", "note" => "portão azul"})

      assert redirected_to(updated) == ~p"/clientes/#{ana.customer_id}"

      assert %{name: "Ana L.", note: "portão azul"} =
               Orders.get_customer!(ana.customer_id, authorize?: false)
    end

    test "quem só vende não cadastra por aqui", %{conn: conn, seller: seller} do
      conn = post(log_in(conn, seller), ~p"/clientes", %{"name" => "Caio"})

      assert redirected_to(conn) == ~p"/clientes"

      assert Orders.list_customers!(authorize?: false) |> Enum.map(& &1.name) |> Enum.sort() ==
               ["Ana Lúcia", "Bruno", "Lia"]
    end
  end

  describe "venda pela tela" do
    test "sem cliente volta com o motivo; com o da lista, liga a ele", %{
      conn: conn,
      seller: seller,
      ana: ana
    } do
      conn = log_in(conn, seller)
      product = product_fixture(stock_grams: 1_000)

      item = %{
        "product_id" => product.id,
        "batch_id" => batch_of(product).id,
        "quantity" => "100",
        "unit" => "g"
      }

      refused = post(conn, ~p"/pedidos", %{"payment_method" => "pix", "items" => [item]})
      assert redirected_to(refused) == ~p"/pedidos/novo"
      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "escolha o cliente"

      created =
        post(conn, ~p"/pedidos", %{
          "payment_method" => "pix",
          "customer_id" => ana.customer_id,
          "items" => [item]
        })

      assert %{id: id} = redirected_params(created)
      assert Ash.get!(Orders.Order, id, authorize?: false).customer_id == ana.customer_id
    end
  end
end
