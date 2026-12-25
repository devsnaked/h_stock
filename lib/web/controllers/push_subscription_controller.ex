defmodule Web.PushSubscriptionController do
  @moduledoc """
  O switch "Notificações neste aparelho" da tela de Segurança.

  O navegador faz a parte dele antes (permissão + `pushManager.subscribe`) e
  manda aqui o que recebeu; desligar manda o `endpoint` do aparelho. As duas
  voltam para `/seguranca`, que remonta o switch a partir dos aparelhos que a
  pessoa tem no servidor.
  """
  use Web, :controller

  require Ash.Query

  alias Core.Notifications
  alias Core.Notifications.PushSubscription
  alias Core.Notifications.WebPush

  def create(conn, params) do
    user = actor(conn)

    attrs = %{
      endpoint: params["endpoint"],
      p256dh: params["p256dh"],
      auth: params["auth"],
      user_agent: params["user_agent"]
    }

    with {:vapid, %{}} <- {:vapid, WebPush.vapid()},
         {:ok, _subscription} <- Notifications.subscribe_push(attrs, actor: user) do
      conn
      |> put_flash(:info, "Notificações ligadas neste aparelho.")
      |> redirect(to: ~p"/seguranca")
    else
      {:vapid, nil} ->
        conn
        |> put_flash(:error, "Este servidor não está configurado para enviar notificações.")
        |> redirect(to: ~p"/seguranca")

      {:error, error} ->
        fail(conn, error, ~p"/seguranca")
    end
  end

  # Desligar o que já não existe (outra aba desligou, o servidor apagou depois
  # de um 410) é sucesso: o resultado que a pessoa quer já é o atual.
  def delete(conn, params) do
    user = actor(conn)
    endpoint = params["endpoint"] || ""

    PushSubscription
    |> Ash.Query.filter(endpoint == ^endpoint)
    |> Ash.read!(actor: user)
    |> Enum.each(&Notifications.unsubscribe_push!(&1, actor: user))

    conn
    |> put_flash(:info, "Notificações desligadas neste aparelho.")
    |> redirect(to: ~p"/seguranca")
  end
end
