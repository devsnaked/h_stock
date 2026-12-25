defmodule Core.Orders.Changes.BroadcastDelivery do
  @moduledoc """
  Avisa quem acompanha o pedido em tempo real (a página do cliente) que o
  estágio da entrega mudou: saiu, chegou, voltou para a fila, foi cancelado.

  Só depois de gravado (`after_transaction` com sucesso): a página relê o
  pedido ao receber o aviso, e ler antes do commit mostraria o estágio velho.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_transaction(changeset, fn
      _changeset, {:ok, order} ->
        Phoenix.PubSub.broadcast(
          Core.PubSub,
          Core.Tracking.order_topic(order.id),
          {:delivery_changed, order.id}
        )

        {:ok, order}

      _changeset, error ->
        error
    end)
  end
end
