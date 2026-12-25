defmodule Web.Plugs.RequireAdmin do
  @moduledoc """
  Só admin passa — e o visualizador, que enxerga o que o admin enxerga (a
  equipe, a auditoria). O que o visualizador não pode fazer aqui (cadastrar,
  editar, desativar) o `Web.Plugs.ReadOnly` já recusou antes. As policies do
  Ash barrariam a operação de qualquer jeito; o plug existe para a pessoa
  receber um aviso em vez de uma tela de erro.
  """
  import Plug.Conn
  import Phoenix.Controller

  def init(opts), do: opts

  def call(%{assigns: %{current_user: %{role: role}}} = conn, _opts)
      when role in [:admin, :viewer],
      do: conn

  def call(conn, _opts) do
    conn
    |> put_flash(:error, "Essa área é só do administrador.")
    |> redirect(to: "/")
    |> halt()
  end
end
