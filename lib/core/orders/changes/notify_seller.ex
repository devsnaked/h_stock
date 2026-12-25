defmodule Core.Orders.Changes.NotifySeller do
  @moduledoc """
  Pedido saiu: avisa quem o registrou, para mandar ao cliente o link de
  acompanhamento.

  Dois caminhos, o mesmo aviso: em tempo real para quem está com o app aberto
  (`Core.Tracking.user_topic/1`, que vira toast pelo `Web.UserChannel`) e
  notificação do celular para os aparelhos que a pessoa ativou
  (`Core.Notifications.notify_user/2`). Quem marcou a saída foi o próprio
  vendedor? Ele já sabe — não há aviso.

  Depois do commit, e sem poder derrubar nada: o pedido já saiu, e um aviso
  que falha não desfaz isso.
  """
  use Ash.Resource.Change

  alias Core.Orders

  @impl true
  def change(changeset, _opts, context) do
    actor_id = context.actor && context.actor.id

    Ash.Changeset.after_transaction(changeset, fn
      _changeset, {:ok, order} ->
        if order.user_id != actor_id, do: notify(order)
        {:ok, order}

      _changeset, error ->
        error
    end)
  end

  defp notify(order) do
    order = Ash.load!(order, :driver, authorize?: false)
    code = Orders.code(order)
    driver = order.driver && order.driver.name
    customer = order.customer_name

    Phoenix.PubSub.broadcast(
      Core.PubSub,
      Core.Tracking.user_topic(order.user_id),
      {:order_out_for_delivery,
       %{
         order_id: order.id,
         code: code,
         customer_name: customer,
         driver_name: driver,
         tracking_path: Core.Tracking.path(order)
       }}
    )

    Core.Notifications.notify_user(order.user_id, %{
      title: "Pedido #{code} saiu para entrega",
      body:
        [
          customer && "Cliente: #{customer}.",
          driver && "Com #{driver}.",
          "Envie o link de acompanhamento."
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" "),
      url: "/pedidos/#{order.id}",
      tag: "saiu-#{order.id}"
    })
  end
end
