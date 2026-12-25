defmodule Core.Inventory.Changes.LogProductPayment do
  @moduledoc """
  Registra no log de auditoria o pagamento lançado para um produto.

  O pagamento não passa pelo histórico de estoque — não mexe em gramas —, mas
  é dinheiro que sai do faturamento, e o log guarda quem lançou, quanto e de
  qual dia.
  """
  use Ash.Resource.Change

  alias Core.Inventory.Product

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.after_action(changeset, fn _changeset, payment ->
      # O log é do produto, como o resto do estoque: quem confere procura pelo
      # que vende.
      product = Ash.get!(Product, payment.product_id, authorize?: false)

      Core.Audit.record(:product_payment_registered, product, context.actor,
        summary: summary(payment),
        details: %{
          payment_id: payment.id,
          amount: to_string(payment.amount),
          paid_on: Date.to_iso8601(payment.paid_on),
          note: payment.note
        }
      )

      {:ok, payment}
    end)
  end

  defp summary(payment) do
    [
      "Pagamento de #{Core.Audit.money(payment.amount)} lançado",
      "pago em #{Calendar.strftime(payment.paid_on, "%d/%m/%Y")}",
      payment.note
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" — ")
  end
end
