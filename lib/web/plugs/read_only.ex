defmodule Web.Plugs.ReadOnly do
  @moduledoc """
  Antecipa a negativa do visualizador (`role: :viewer`): ele consulta tudo e
  não altera nada.

  Requisição que escreve (qualquer método além de GET/HEAD) e tela de
  formulário (`.../novo`, `.../editar`) voltam com o aviso, em vez de uma
  tela de formulário que só erraria no fim. Quem garante de verdade são as
  policies do Ash — este plug é a mensagem decente.

  A exceção é a própria conta (`/seguranca`: senha, 2FA, aparelhos para
  notificação), que é dele como de qualquer um — e, para o visualizador que
  vende (`can_register_orders`), a tela da venda e o registro dela.
  """
  import Plug.Conn
  import Phoenix.Controller

  @own_account "/seguranca"

  def init(opts), do: opts

  def call(%{assigns: %{current_user: %{role: :viewer}}} = conn, _opts) do
    if allowed?(conn), do: conn, else: refuse(conn)
  end

  def call(conn, _opts), do: conn

  defp allowed?(%{request_path: @own_account <> _rest}), do: true

  @sells %{current_user: %{can_register_orders: true}}

  defp allowed?(%{method: "GET", path_info: ["pedidos", "novo"], assigns: @sells}), do: true
  defp allowed?(%{method: "POST", path_info: ["pedidos"], assigns: @sells}), do: true

  defp allowed?(%{method: method, path_info: path}) when method in ["GET", "HEAD"],
    do: List.last(path) not in ["novo", "editar"]

  defp allowed?(_conn), do: false

  defp refuse(conn) do
    message =
      if conn.assigns.current_user.can_register_orders,
        do: "Perfil de visualização: você consulta tudo e registra pedidos, mas não altera nada.",
        else: "Perfil de visualização: você consulta tudo, mas não altera nada."

    conn
    |> put_flash(:error, message)
    |> redirect(to: back(conn))
    |> halt()
  end

  # Volta para a tela de onde veio (o mesmo site), ou para o início.
  defp back(conn) do
    with [referer] <- get_req_header(conn, "referer"),
         %URI{path: path, host: host} when is_binary(path) <- URI.parse(referer),
         true <- host in [nil, conn.host] do
      path
    else
      _ -> "/"
    end
  end
end
