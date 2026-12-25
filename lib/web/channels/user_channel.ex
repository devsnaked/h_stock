defmodule Web.UserChannel do
  @moduledoc """
  Avisos em tempo real para uma pessoa da equipe (`user:<id>`), só a própria.

  Hoje é um: o pedido que ela registrou saiu para entrega
  (`Core.Orders.Changes.NotifySeller`) — a tela mostra o toast com o botão de
  mandar o link ao cliente.
  """
  use Phoenix.Channel

  @impl true
  def join("user:" <> id, _params, %{assigns: %{user: %{id: id}}} = socket) do
    Phoenix.PubSub.subscribe(Core.PubSub, Core.Tracking.user_topic(id))
    {:ok, socket}
  end

  def join(_topic, _params, _socket), do: {:error, %{reason: "unauthorized"}}

  @impl true
  def handle_info({:order_out_for_delivery, payload}, socket) do
    push(socket, "order_out_for_delivery", %{
      orderId: payload.order_id,
      code: payload.code,
      customerName: payload.customer_name,
      driverName: payload.driver_name,
      trackingPath: payload.tracking_path
    })

    {:noreply, socket}
  end
end
