defmodule Core.Orders.Validations.NothingReceived do
  @moduledoc """
  A venda a prazo que já recebeu parcela por comprovante não vira à vista: o
  valor recebido deixaria de ter conta onde abater, e à vista não tem
  restante.
  """
  use Ash.Resource.Validation

  @impl true
  def validate(changeset, _opts, _context) do
    if Decimal.positive?(changeset.data.amount_received) do
      {:error,
       field: :payment_due_on,
       message:
         "o pedido já recebeu #{Core.Audit.money(changeset.data.amount_received)} " <>
           "em comprovantes; não vira venda à vista"}
    else
      :ok
    end
  end
end
