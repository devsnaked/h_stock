defmodule Core.Orders.Changes.LogReceipt do
  @moduledoc """
  Registra no log de auditoria o comprovante anexado ao pedido ou tirado dele.

  A linha é do pedido — quem confere procura pelo código da venda — e guarda
  nome, tipo, tamanho do arquivo e, a prazo, o valor pago. Na remoção é tudo
  o que sobra dele: o arquivo não volta, mas fica dito quem tirou o quê, e
  quando.
  """
  use Ash.Resource.Change

  alias Core.Orders.Order

  @impl true
  def change(changeset, opts, context) do
    action = Keyword.fetch!(opts, :action)

    Ash.Changeset.after_action(changeset, fn _changeset, receipt ->
      order = Ash.get!(Order, receipt.order_id, authorize?: false)

      Core.Audit.record(action, order, context.actor,
        summary: summary(action, receipt),
        details: %{
          receipt_id: receipt.id,
          filename: receipt.filename,
          content_type: receipt.content_type,
          size: receipt.size,
          amount: receipt.amount && to_string(receipt.amount)
        }
      )

      {:ok, receipt}
    end)
  end

  defp summary(:order_receipt_attached, receipt),
    do: "Comprovante anexado: #{receipt.filename} (#{size(receipt.size)})#{amount(receipt)}"

  defp summary(:order_receipt_removed, receipt),
    do: "Comprovante removido: #{receipt.filename} (#{size(receipt.size)})#{amount(receipt)}"

  defp amount(%{amount: nil}), do: ""
  defp amount(%{amount: amount}), do: ", pagamento de #{Core.Audit.money(amount)}"

  defp size(bytes) when bytes >= 1_000_000,
    do: "#{:erlang.float_to_binary(bytes / 1_000_000, decimals: 1)} MB"

  defp size(bytes), do: "#{max(div(bytes, 1_000), 1)} KB"
end
