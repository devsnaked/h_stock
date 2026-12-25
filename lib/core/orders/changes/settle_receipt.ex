defmodule Core.Orders.Changes.SettleReceipt do
  @moduledoc """
  Leva o valor do comprovante para o pedido (`Order.settle_payments`): soma
  ao anexar (`sign: 1`), subtrai ao remover (`sign: -1`). Comprovante sem
  valor não mexe no pedido.

  Vem **depois** do log do comprovante: a linha "comprovante anexado" precede
  a de "quitado", que é a ordem em que as coisas aconteceram. Roda na mesma
  transação — comprovante com valor que não abateu é o que isto impede.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, opts, context) do
    sign = Keyword.fetch!(opts, :sign)

    Ash.Changeset.after_action(changeset, fn _changeset, receipt ->
      case receipt.amount do
        nil -> {:ok, receipt}
        amount -> settle(receipt, Decimal.mult(amount, sign), context.actor)
      end
    end)
  end

  defp settle(receipt, delta, actor) do
    order = Ash.get!(Core.Orders.Order, receipt.order_id, authorize?: false)

    order
    |> Ash.Changeset.for_update(:settle_payments, %{delta: delta},
      actor: actor,
      authorize?: false
    )
    |> Ash.update()
    |> case do
      {:ok, _order} -> {:ok, receipt}
      {:error, error} -> {:error, error}
    end
  end
end
