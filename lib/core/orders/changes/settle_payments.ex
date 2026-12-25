defmodule Core.Orders.Changes.SettlePayments do
  @moduledoc """
  Lança no pedido a prazo o valor de um comprovante e dá (ou tira) a baixa.

  `amount_received` anda pelo valor do comprovante — `delta` positivo ao
  anexar, negativo ao remover — em vez de ser refeito pela soma dos
  comprovantes: as vendas quitadas antes de o comprovante ter valor receberam
  o restante na migração, sem comprovante nenhum que o some.

  Zerou o que falta: o pedido está pago agora, e a quitação vira linha
  `:order_paid` no log. Voltou a faltar (comprovante removido antes da
  finalização): em aberto de novo.
  """
  use Ash.Resource.Change

  alias Core.Orders

  @impl true
  def change(changeset, _opts, context) do
    order = changeset.data
    received = Decimal.add(order.amount_received, Ash.Changeset.get_argument(changeset, :delta))
    owed = Orders.balance_due(%{order | amount_received: received})

    changeset = Ash.Changeset.force_change_attribute(changeset, :amount_received, received)

    cond do
      Decimal.negative?(received) ->
        Ash.Changeset.add_error(changeset,
          field: :amount_received,
          message: "o recebido do pedido ficaria negativo"
        )

      is_nil(order.payment_due_on) ->
        changeset

      not Decimal.positive?(owed) and is_nil(order.paid_at) ->
        changeset
        |> Ash.Changeset.force_change_attribute(:paid_at, DateTime.utc_now())
        |> Core.Orders.Changes.LogOrderEvent.change([action: :order_paid], context)

      Decimal.positive?(owed) and order.paid_at != nil ->
        Ash.Changeset.force_change_attribute(changeset, :paid_at, nil)

      true ->
        changeset
    end
  end
end
