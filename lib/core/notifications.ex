defmodule Core.Notifications do
  @moduledoc """
  Notificações no celular (Web Push).

  Cada aparelho que a pessoa liga na tela de Segurança vira uma
  `Core.Notifications.PushSubscription`. `notify_user/2` manda a mesma
  mensagem para todos os aparelhos de alguém — hoje, o "pedido saiu para
  entrega" para quem o registrou (`Core.Orders.Changes.NotifySeller`).

  **Sem chaves VAPID no ambiente, não há push** (`notify_user/2` não faz
  nada, e a tela diz que o servidor não envia notificações). O aviso dentro
  do app continua existindo por outro caminho.

  No iPhone, o navegador só recebe push com o site adicionado à Tela de
  Início (PWA); no Safari aberto direto, a API nem existe.
  """
  use Ash.Domain, otp_app: :h_stock

  require Logger
  require Ash.Query

  alias Core.Notifications.PushSubscription
  alias Core.Notifications.WebPush

  resources do
    resource PushSubscription do
      define :subscribe_push, action: :subscribe
      define :unsubscribe_push, action: :unsubscribe
      define :list_push_subscriptions, action: :read
    end
  end

  @type message :: %{title: String.t(), body: String.t(), url: String.t(), tag: String.t()}

  @doc """
  Envia `message` como notificação para todos os aparelhos de `user_id`.

  Devolve `:ok` na hora e nunca levanta: o envio roda numa tarefa
  supervisionada, fora de quem chamou (que já terminou o que tinha de fazer —
  um aviso que falha não desfaz nada). Inscrição que o serviço de push diz não
  existir mais (404/410) é apagada; outros erros vão para o log e a inscrição
  fica.

  Sem chaves VAPID configuradas, não faz nada.

  Em teste, `config :h_stock, :web_push_async, false` faz o envio no próprio
  processo, para o resultado ser observável sem esperar.
  """
  @spec notify_user(String.t(), message()) :: :ok
  def notify_user(user_id, message) do
    case WebPush.vapid() do
      nil ->
        :ok

      vapid ->
        run(fn -> deliver_all(user_id, message, vapid) end)
    end
  end

  defp run(fun) do
    if Application.get_env(:h_stock, :web_push_async, true) do
      Task.Supervisor.start_child(Core.Notifications.TaskSupervisor, fun)
    else
      fun.()
    end

    :ok
  end

  defp deliver_all(user_id, message, vapid) do
    payload = Jason.encode!(Map.take(message, [:title, :body, :url, :tag]))

    PushSubscription
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.read!(authorize?: false)
    |> Enum.each(&deliver(&1, payload, vapid))
  end

  defp deliver(subscription, payload, vapid) do
    case WebPush.deliver(subscription, payload, vapid) do
      :ok ->
        :ok

      :gone ->
        # O aparelho desinscreveu (ou a pessoa limpou os dados do site): a
        # inscrição não volta a valer, e insistir só gastaria uma requisição
        # por aviso.
        _ = Ash.destroy(subscription, action: :unsubscribe, authorize?: false)

      {:error, reason} ->
        Logger.warning(
          "Push para #{URI.parse(subscription.endpoint).host} falhou: #{inspect(reason)}"
        )
    end
  end
end
