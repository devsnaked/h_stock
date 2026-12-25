defmodule Web.TrackingChannel do
  @moduledoc """
  O acompanhamento do cliente (`tracking:<token>`). Não exige login: o token
  do link é a autorização.

  Ao entrar, o canal passa a ouvir o pedido (mudança de estágio) e — **só
  enquanto ele está a caminho** — o entregador dele. Chegou, foi cancelado ou
  voltou para a fila: deixa de ouvir o entregador, e a posição para de sair.
  Ver `Core.Tracking`.
  """
  use Phoenix.Channel

  alias Core.Tracking
  alias Web.Serializers

  @impl true
  def join("tracking:" <> token, _params, socket) do
    case Tracking.order_by_token(token) do
      {:ok, order} ->
        Phoenix.PubSub.subscribe(Core.PubSub, Tracking.order_topic(order.id))

        socket =
          socket
          |> assign(:token, token)
          |> assign(:driver_id, nil)
          |> follow(order)

        {:ok, Serializers.tracking(Tracking.public_view(order)), socket}

      :error ->
        {:error, %{reason: "not_found"}}
    end
  end

  @impl true
  def handle_info({:position, position}, socket) do
    push(socket, "position", Serializers.tracking_position(position))
    {:noreply, socket}
  end

  def handle_info({:delivery_changed, _order_id}, socket) do
    case Tracking.order_by_token(socket.assigns.token) do
      {:ok, order} ->
        socket = follow(socket, order)
        push(socket, "status", Serializers.tracking(Tracking.public_view(order)))
        {:noreply, socket}

      :error ->
        {:stop, :normal, socket}
    end
  end

  # Ouve o entregador certo: o do pedido, e só enquanto está a caminho.
  defp follow(socket, order) do
    wanted = if Tracking.stage(order) == :on_the_way, do: order.driver_id
    current = socket.assigns.driver_id

    if wanted != current do
      if current, do: Phoenix.PubSub.unsubscribe(Core.PubSub, Tracking.driver_topic(current))
      if wanted, do: Phoenix.PubSub.subscribe(Core.PubSub, Tracking.driver_topic(wanted))
    end

    assign(socket, :driver_id, wanted)
  end
end
