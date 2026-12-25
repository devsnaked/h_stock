defmodule Web.TrackingTest do
  @moduledoc """
  Acompanhamento em tempo real: quem entra em cada canal, o aviso ao
  vendedor quando o pedido sai, e a posição do entregador chegando ao
  cliente só enquanto o pedido está a caminho.
  """
  use Core.DataCase, async: false

  import Phoenix.ChannelTest
  import Core.Fixtures

  alias Core.Orders

  @endpoint Web.Endpoint

  setup do
    seller = user_fixture(name: "Joana")
    driver = driver_fixture(name: "Bruno Lima")
    product = product_fixture()

    {:ok, order} =
      Orders.register_order(
        %{
          items: [sale_item(product, 100)],
          customer_name: "Dona Rita",
          delivery_status: :pending,
          delivery_address: "Rua das Flores, 100",
          delivery_lat: Decimal.new("-23.55"),
          delivery_lon: Decimal.new("-46.63"),
          driver_id: driver.id
        },
        actor: seller
      )

    %{seller: seller, driver: driver, order: order, product: product}
  end

  defp socket_of(user) do
    {:ok, socket} =
      connect(Web.UserSocket, %{"token" => Web.UserSocket.token(user)})

    socket
  end

  defp anonymous do
    {:ok, socket} = connect(Web.UserSocket, %{})
    socket
  end

  describe "socket e canais" do
    test "token inválido não conecta; sem token é anônimo e só acompanha pedido", %{
      seller: seller,
      driver: driver
    } do
      assert :error = connect(Web.UserSocket, %{"token" => "falso"})

      socket = anonymous()
      assert {:error, _} = subscribe_and_join(socket, "user:#{seller.id}", %{})
      assert {:error, _} = subscribe_and_join(socket, "driver:#{driver.id}", %{})

      assert {:error, %{reason: "not_found"}} =
               subscribe_and_join(socket, "tracking:nao-existe-mesmo-de-jeito-nenhum", %{})
    end

    test "cada um entra só no próprio canal; funcionário não manda posição", %{
      seller: seller,
      driver: driver
    } do
      assert {:ok, _, _} = subscribe_and_join(socket_of(seller), "user:#{seller.id}", %{})
      assert {:error, _} = subscribe_and_join(socket_of(seller), "user:#{driver.id}", %{})
      assert {:error, _} = subscribe_and_join(socket_of(seller), "driver:#{seller.id}", %{})
      assert {:ok, _, _} = subscribe_and_join(socket_of(driver), "driver:#{driver.id}", %{})
    end

    test "usuário desativado não conecta, mesmo com token válido", %{seller: seller} do
      token = Web.UserSocket.token(seller)
      {:ok, _} = Core.Accounts.User.set_active(seller, false, authorize?: false)

      assert :error = connect(Web.UserSocket, %{"token" => token})
    end
  end

  describe "a entrega ao vivo" do
    test "saiu: o vendedor é avisado, o cliente vê o entregador andar, e a entrega corta a posição",
         %{seller: seller, driver: driver, order: order} do
      {:ok, _, _seller_channel} =
        subscribe_and_join(socket_of(seller), "user:#{seller.id}", %{})

      {:ok, order} = Orders.mark_out_for_delivery(order, actor: driver)
      assert is_binary(order.tracking_token)

      code = Orders.code(order)
      path = "/acompanhar/#{order.tracking_token}"

      assert_push "order_out_for_delivery", %{
        code: ^code,
        customerName: "Dona Rita",
        driverName: "Bruno Lima",
        trackingPath: ^path
      }

      {:ok, view, _client} =
        subscribe_and_join(anonymous(), "tracking:#{order.tracking_token}", %{})

      # O cliente vê o primeiro nome, o ponto de entrega e o estágio — e mais nada.
      assert %{stage: :on_the_way, driverName: "Bruno", destination: %{lat: -23.55}} = view
      refute Map.has_key?(view, :customerName)

      {:ok, _, driver_channel} = subscribe_and_join(socket_of(driver), "driver:#{driver.id}", %{})

      ref = push(driver_channel, "position", %{"lat" => -23.56, "lon" => -46.64, "accuracy" => 8})
      assert_reply ref, :ok
      assert_push "position", %{lat: -23.56, lon: -46.64, accuracy: 8.0}

      ref = push(driver_channel, "position", %{"lat" => 200, "lon" => -46.64})
      assert_reply ref, :error, %{reason: "invalid"}

      {:ok, _} = Orders.mark_delivered(order, actor: driver)
      assert_push "status", %{stage: :delivered, position: nil}

      ref = push(driver_channel, "position", %{"lat" => -23.57, "lon" => -46.65})
      assert_reply ref, :ok
      refute_push "position", _
    end

    test "pedido de outro entregador, ou que ainda não saiu, não recebe a posição", %{
      driver: driver,
      order: order,
      seller: seller,
      product: product
    } do
      {:ok, order} = Orders.mark_out_for_delivery(order, actor: driver)
      {:ok, _} = Orders.reopen_delivery(order, actor: seller)

      # Reaberto: o link continua o mesmo, mas o pedido voltou para a fila.
      {:ok, view, _} = subscribe_and_join(anonymous(), "tracking:#{order.tracking_token}", %{})
      assert %{stage: :preparing, position: nil} = view

      outro = driver_fixture()

      {:ok, alheio} =
        Orders.register_order(
          %{items: [sale_item(product, 100)], delivery_status: :pending, driver_id: outro.id},
          actor: seller
        )

      {:ok, alheio} = Orders.mark_out_for_delivery(alheio, actor: outro)
      {:ok, _, _} = subscribe_and_join(anonymous(), "tracking:#{alheio.tracking_token}", %{})

      {:ok, _, driver_channel} = subscribe_and_join(socket_of(driver), "driver:#{driver.id}", %{})
      ref = push(driver_channel, "position", %{"lat" => -23.56, "lon" => -46.64})
      assert_reply ref, :ok
      refute_push "position", _
    end

    test "quem registrou e marcou a saída não recebe aviso de si mesmo", %{
      seller: seller,
      order: order
    } do
      {:ok, _, _} = subscribe_and_join(socket_of(seller), "user:#{seller.id}", %{})
      {:ok, _} = Orders.mark_out_for_delivery(order, actor: seller)

      refute_push "order_out_for_delivery", _
    end
  end
end
