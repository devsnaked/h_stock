defmodule Web.OrderReceiptController do
  @moduledoc """
  Comprovantes de pagamento do pedido: anexar, abrir e remover.

  Quem pode é a policy do `Core.Orders.PaymentReceipt` (admin ou
  `can_manage_orders`); para os outros o comprovante simplesmente não é
  encontrado. O arquivo chega como `multipart` no campo `file`; a prazo, o
  valor pago vem em `amount` ("200,00") e o domínio confere contra o que falta.
  """
  use Web, :controller

  alias Core.Orders
  alias Core.Orders.Order

  def create(conn, %{"id" => id} = params) do
    user = actor(conn)

    with {:ok, order} <- fetch(Order, id, actor: user),
         {:ok, content, filename} <- read_upload(params["file"]),
         {:ok, amount} <- amount(params["amount"]),
         {:ok, _receipt} <-
           Orders.attach_receipt(
             %{order_id: order.id, filename: filename, content: content, amount: amount},
             actor: user
           ) do
      conn
      |> put_flash(:info, attached_message(order, amount))
      |> redirect(to: ~p"/pedidos/#{order.id}")
    else
      :error ->
        not_found(conn, ~p"/pedidos", "Pedido não encontrado.")

      {:error, :no_file} ->
        conn
        |> put_flash(:error, "Escolha a foto ou o PDF do comprovante.")
        |> redirect(to: ~p"/pedidos/#{id}")

      {:error, :bad_amount} ->
        conn
        |> put_flash(:error, "Informe um valor pago válido.")
        |> redirect(to: ~p"/pedidos/#{id}")

      {:error, error} ->
        fail(conn, error, ~p"/pedidos/#{id}")
    end
  end

  @doc """
  Abre o arquivo no navegador (`inline`), com o tipo detectado na gravação.

  `nosniff` impede o navegador de "adivinhar" outro tipo, e o cache é privado:
  é documento de cliente, não pode parar num proxy.
  """
  def show(conn, %{"id" => id, "receipt_id" => receipt_id}) do
    case Orders.receipt_file(id, receipt_id, actor: actor(conn)) do
      {:ok, receipt} ->
        conn
        |> put_resp_content_type(receipt.content_type, nil)
        |> put_resp_header("content-disposition", disposition(receipt.filename))
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("cache-control", "private, max-age=300")
        |> send_resp(200, receipt.content)

      :error ->
        not_found(conn, ~p"/pedidos/#{id}", "Comprovante não encontrado.")
    end
  end

  def delete(conn, %{"id" => id, "receipt_id" => receipt_id}) do
    user = actor(conn)

    with {:ok, receipt} <- fetch(Orders.PaymentReceipt, receipt_id, actor: user),
         true <- receipt.order_id == id || :error,
         :ok <- Orders.remove_receipt(receipt, actor: user) do
      conn
      |> put_flash(:info, "Comprovante removido.")
      |> redirect(to: ~p"/pedidos/#{id}")
    else
      :error ->
        not_found(conn, ~p"/pedidos/#{id}", "Comprovante não encontrado.")

      {:error, error} ->
        fail(conn, error, ~p"/pedidos/#{id}")
    end
  end

  defp amount(value) do
    case to_decimal(value) do
      :error -> {:error, :bad_amount}
      amount -> {:ok, amount}
    end
  end

  defp attached_message(order, nil), do: "Comprovante anexado ao pedido #{Orders.code(order)}."

  defp attached_message(order, amount),
    do: "Pagamento de #{Core.Audit.money(amount)} lançado no pedido #{Orders.code(order)}."

  defp read_upload(%Plug.Upload{path: path, filename: filename}) do
    case File.read(path) do
      {:ok, content} -> {:ok, content, filename}
      {:error, _reason} -> {:error, :no_file}
    end
  end

  defp read_upload(_missing), do: {:error, :no_file}

  # `filename*` leva o nome com acento; `filename` é o fallback ASCII.
  defp disposition(filename) do
    ascii = String.replace(filename, ~r/[^A-Za-z0-9._ -]/, "_")

    ~s(inline; filename="#{ascii}"; filename*=UTF-8''#{URI.encode(filename, &URI.char_unreserved?/1)})
  end
end
