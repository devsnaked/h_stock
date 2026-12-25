defmodule Core.Orders.Changes.CheckReceiptAmount do
  @moduledoc """
  Confere o valor do comprovante contra o que o pedido ainda deve.

  Venda a prazo com restante: o comprovante diz quanto entrou — maior que
  zero e no máximo o que falta (`Core.Orders.balance_due/1`), arredondado em
  centavos. Pedido à vista, quitado ou cancelado não tem o que abater: o
  comprovante é só a prova do pagamento, e vem sem valor.
  """
  use Ash.Resource.Change

  alias Core.Orders

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &check/1)
  end

  defp check(changeset) do
    amount = Ash.Changeset.get_attribute(changeset, :amount)
    order_id = Ash.Changeset.get_attribute(changeset, :order_id)

    case order_id && Ash.get(Orders.Order, order_id, authorize?: false) do
      {:ok, order} -> check(changeset, order, amount)
      # Pedido inexistente: a referência do banco recusa adiante.
      _missing -> changeset
    end
  end

  defp check(changeset, order, amount) do
    owed = Orders.balance_due(order)

    owing? =
      order.status == :completed and order.payment_due_on != nil and Decimal.positive?(owed)

    cond do
      owing? and is_nil(amount) ->
        error(changeset, "informe o valor pago (falta #{Core.Audit.money(owed)})")

      owing? and not Decimal.positive?(Decimal.round(amount, 2)) ->
        error(changeset, "o valor pago precisa ser maior que zero")

      owing? and Decimal.gt?(Decimal.round(amount, 2), owed) ->
        error(changeset, "o valor passa do que falta receber (#{Core.Audit.money(owed)})")

      owing? ->
        Ash.Changeset.force_change_attribute(changeset, :amount, Decimal.round(amount, 2))

      is_nil(amount) ->
        changeset

      true ->
        error(changeset, "este pedido não tem o que receber; anexe o comprovante sem valor")
    end
  end

  defp error(changeset, message),
    do: Ash.Changeset.add_error(changeset, field: :amount, message: message)
end
