defmodule Core.Orders.Validations.PaidBeforeFinalize do
  @moduledoc """
  Venda a prazo só se finaliza quitada: finalizado é pedido fechado, e conta
  em aberto não está fechada. Quem quita são os comprovantes com valor. À
  vista já foi paga no balcão.
  """
  use Ash.Resource.Validation

  @impl true
  def validate(changeset, _opts, _context) do
    order = changeset.data

    if order.payment_due_on && is_nil(order.paid_at) do
      {:error,
       field: :paid_at,
       message:
         "os comprovantes ainda não cobrem o restante " <>
           "(falta #{Core.Audit.money(Core.Orders.balance_due(order))})"}
    else
      :ok
    end
  end
end
