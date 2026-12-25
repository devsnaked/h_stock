defmodule Core.Notifications.PushSubscription do
  @moduledoc """
  Um aparelho (navegador) que aceitou receber notificações de alguém.

  É o que o navegador devolve do `pushManager.subscribe`: o `endpoint` no
  serviço de push dele (FCM, Mozilla, Apple) e as duas chaves com que a
  mensagem é cifrada (`p256dh`, `auth`). Ver `Core.Notifications.WebPush`.

  **O aparelho é a chave, não a pessoa.** O `endpoint` é único: o mesmo
  celular se inscrevendo de novo atualiza a linha em vez de duplicar, e um
  celular de balcão que passa para outra pessoa logada (que liga o switch)
  passa a avisar só a ela.

  Cada um mexe só nos próprios aparelhos; entregador também pode ligar —
  a regra é genérica, quem decide o que mandar é quem chama
  `Core.Notifications.notify_user/2`.
  """
  use Ash.Resource,
    otp_app: :h_stock,
    domain: Core.Notifications,
    data_layer: AshSqlite.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  sqlite do
    table "push_subscriptions"
    repo Core.Repo

    references do
      reference :user, on_delete: :delete
    end

    custom_indexes do
      index [:user_id]
    end
  end

  actions do
    defaults [:read]

    create :subscribe do
      description "Liga as notificações neste aparelho (ou o passa para quem está logado agora)."
      primary? true

      accept [:endpoint, :p256dh, :auth, :user_agent]

      upsert? true
      upsert_identity :unique_endpoint
      upsert_fields [:user_id, :p256dh, :auth, :user_agent]

      validate match(:endpoint, ~r/\Ahttps:\/\/[^\s\/]+\/\S*\z/) do
        message "precisa ser um endereço https"
      end

      validate Core.Notifications.Validations.PushKeys

      change relate_actor(:user)
    end

    destroy :unsubscribe do
      description "Desliga as notificações deste aparelho."
      primary? true
    end
  end

  policies do
    policy action_type(:create) do
      authorize_if actor_present()
    end

    # Ler e desligar só os próprios aparelhos. Na leitura isto vira filtro; no
    # destroy, o aparelho de outra pessoa simplesmente não é alcançado.
    policy action_type([:read, :destroy]) do
      authorize_if relates_to_actor_via(:user)
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :endpoint, :string do
      description "URL do serviço de push para este aparelho. Única."
      allow_nil? false
      public? true
      constraints max_length: 2048
    end

    attribute :p256dh, :string do
      description "Chave pública ECDH (P-256) do navegador, base64url."
      allow_nil? false
      public? true
    end

    attribute :auth, :string do
      description "Segredo de autenticação do navegador (16 bytes), base64url."
      allow_nil? false
      public? true
      sensitive? true
    end

    attribute :user_agent, :string do
      description "Só para reconhecer o aparelho; nada depende dele."
      public? true
      constraints trim?: true, max_length: 500
    end

    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :user, Core.Accounts.User do
      allow_nil? false
    end
  end

  identities do
    identity :unique_endpoint, [:endpoint]
  end
end
