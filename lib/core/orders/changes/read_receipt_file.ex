defmodule Core.Orders.Changes.ReadReceiptFile do
  @moduledoc """
  Confere o arquivo do comprovante e grava o que se sabe dele.

  O tipo sai da assinatura dos primeiros bytes — JPEG, PNG, WebP ou PDF —,
  nunca do nome nem do `content-type` que o navegador declarou: é com o tipo
  gravado aqui que o arquivo volta para a tela, e um HTML renomeado para
  `.jpg` não pode voltar como página. O tamanho tem teto
  (`Core.Orders.PaymentReceipt.max_bytes/0`) porque o arquivo mora no banco.

  O nome é só para reconhecer na lista: perde o caminho que alguns
  navegadores mandam e caracteres de controle; vazio vira "comprovante".
  """
  use Ash.Resource.Change

  alias Core.Orders.PaymentReceipt

  @impl true
  def change(changeset, _opts, _context) do
    content = Ash.Changeset.get_attribute(changeset, :content)

    cond do
      not is_binary(content) or content == "" ->
        Ash.Changeset.add_error(changeset, field: :content, message: "escolha um arquivo")

      byte_size(content) > PaymentReceipt.max_bytes() ->
        Ash.Changeset.add_error(changeset,
          field: :content,
          message: "o arquivo passa de #{div(PaymentReceipt.max_bytes(), 1_000_000)} MB"
        )

      true ->
        case type(content) do
          nil ->
            Ash.Changeset.add_error(changeset,
              field: :content,
              message: "envie uma foto (JPG, PNG ou WebP) ou um PDF"
            )

          type ->
            changeset
            |> Ash.Changeset.force_change_attribute(:content_type, type)
            |> Ash.Changeset.force_change_attribute(:size, byte_size(content))
            |> Ash.Changeset.force_change_attribute(
              :filename,
              filename(Ash.Changeset.get_attribute(changeset, :filename))
            )
        end
    end
  end

  defp type(<<0xFF, 0xD8, 0xFF, _::binary>>), do: "image/jpeg"
  defp type(<<0x89, "PNG\r\n", 0x1A, "\n", _::binary>>), do: "image/png"
  defp type(<<"RIFF", _size::binary-size(4), "WEBP", _::binary>>), do: "image/webp"
  defp type(<<"%PDF-", _::binary>>), do: "application/pdf"
  defp type(_content), do: nil

  defp filename(name) when is_binary(name) do
    name
    |> String.split(["/", "\\"])
    |> List.last()
    |> String.replace(~r/[\x00-\x1F\x7F]/u, "")
    |> String.trim()
    |> String.slice(0, 200)
    |> case do
      "" -> "comprovante"
      clean -> clean
    end
  end

  defp filename(_name), do: "comprovante"
end
