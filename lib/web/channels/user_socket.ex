defmodule Web.UserSocket do
  @moduledoc """
  O WebSocket do app (`/socket`): avisos para a equipe, posição do
  entregador e o acompanhamento do cliente.

  Duas portas de entrada:

    * **com `token`** — pessoa da equipe logada. O token sai do
      `Web.Plugs.SetCurrentUser` só quando já existe `current_user` (depois
      da senha e do segundo fator), é assinado pelo endpoint e vale
      `@max_age`; a cada navegação o front recebe um novo. Usuário desativado
      não conecta, mesmo com token válido.
    * **sem token** — o cliente com o link de acompanhamento. Socket anônimo
      só entra em `tracking:<token>`: os outros canais exigem o usuário.

  Token inválido ou vencido recusa a conexão (não vira anônimo): quem mandou
  um token achava que estava logado, e conectar sem identidade esconderia o
  problema.
  """
  use Phoenix.Socket

  channel "user:*", Web.UserChannel
  channel "driver:*", Web.DriverChannel
  channel "tracking:*", Web.TrackingChannel

  @salt "user socket"
  @max_age 12 * 60 * 60

  @doc "Token para o front abrir o socket como `user`."
  def token(user), do: Phoenix.Token.sign(Web.Endpoint, @salt, user.id)

  @impl true
  def connect(%{"token" => token}, socket, _connect_info) when is_binary(token) do
    with {:ok, user_id} <- Phoenix.Token.verify(socket, @salt, token, max_age: @max_age),
         {:ok, %{active: true} = user} <-
           Ash.get(Core.Accounts.User, user_id, authorize?: false) do
      {:ok, assign(socket, :user, user)}
    else
      _invalid -> :error
    end
  end

  def connect(_params, socket, _connect_info), do: {:ok, assign(socket, :user, nil)}

  @impl true
  def id(%{assigns: %{user: %{id: id}}}), do: "user_socket:#{id}"
  def id(_socket), do: nil
end
