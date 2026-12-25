defmodule Core.Orders.Validations.ReceiptBeforeFinalize do
  @moduledoc """
  O pedido só se finaliza com comprovante anexado — qualquer forma de
  pagamento. Em dinheiro, a foto das notas é o comprovante.

  Conta os comprovantes no banco, sem ator: quem finaliza já passou pela
  policy, e a pergunta aqui é sobre o pedido, não sobre quem olha.
  """
  use Ash.Resource.Validation

  require Ash.Query

  @impl true
  def validate(changeset, _opts, _context) do
    if receipts?(changeset.data.id) do
      :ok
    else
      {:error, field: :receipts, message: "anexe o comprovante de pagamento antes de finalizar"}
    end
  end

  defp receipts?(order_id) do
    Core.Orders.PaymentReceipt
    |> Ash.Query.filter(order_id == ^order_id)
    |> Ash.exists?(authorize?: false)
  end
end
