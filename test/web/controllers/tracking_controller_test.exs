defmodule Web.TrackingControllerTest do
  use Web.ConnCase, async: false

  import Inertia.Testing
  import Core.Fixtures

  alias Core.Orders

  setup do
    seller = user_fixture(name: "Joana")
    driver = driver_fixture(name: "Bruno Lima")

    {:ok, order} =
      Orders.register_order(
        %{
          items: [sale_item(product_fixture(), 100)],
          delivery_status: :pending,
          delivery_address: "Rua das Flores, 100",
          driver_id: driver.id
        },
        actor: seller
      )

    %{seller: seller, driver: driver, order: order}
  end

  describe "página pública" do
    test "abre sem login pelo token, sem vazar o link para o servidor de mapas", %{
      conn: conn,
      driver: driver,
      order: order
    } do
      {:ok, order} = Orders.mark_out_for_delivery(order, actor: driver)

      conn = get(conn, ~p"/acompanhar/#{order.tracking_token}")

      assert inertia_component(conn) == "Track"
      assert %{tracking: %{stage: :on_the_way, driverName: "Bruno"}} = inertia_props(conn)
      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]

      conn = get(build_conn(), ~p"/acompanhar/token-que-nao-existe-de-jeito-nenhum")
      assert %{tracking: nil} = inertia_props(conn)
    end

    test "o link só chega ao balcão, não ao entregador", %{
      conn: conn,
      seller: seller,
      driver: driver,
      order: order
    } do
      {:ok, order} = Orders.mark_out_for_delivery(order, actor: driver)

      seller_props = inertia_props(get(log_in(conn, seller), ~p"/pedidos/#{order.id}"))
      assert seller_props.order.trackingPath == "/acompanhar/#{order.tracking_token}"

      driver_props = inertia_props(get(log_in(build_conn(), driver), ~p"/pedidos/#{order.id}"))
      refute Map.has_key?(driver_props.order, :trackingPath)
      assert driver_props.delivering == true
    end
  end
end
