defmodule Core.Inventory.ProductPayment do
  @moduledoc """
  Pagamento feito por um produto — ao fornecedor, pela mercadoria.

  Não é lote nem movimentação: não mexe em peso e não muda o custo de lote
  nenhum (o lucro da venda continua saindo do lote). É dinheiro que **saiu**
  da loja por causa daquele produto, e por isso é abatido do faturamento no
  painel (`Core.Analytics.sales/5`), pelo dia em que foi pago.

  Só o administrador registra e enxerga. A linha é imutável, como o log:
  pagamento lançado errado não se apaga — some do painel, e com ele a pergunta
  "quanto pagamos ao fornecedor neste mês?" ficaria sem resposta confiável.
  O registro escreve também no log de auditoria (`:product_payment_registered`).
  """
  use Ash.Resource,
    otp_app: :h_stock,
    domain: Core.Inventory,
    data_layer: AshSqlite.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  sqlite do
    table "product_payments"
    repo Core.Repo

    references do
      reference :product, on_delete: :delete
      reference :user, on_delete: :nilify
    end

    custom_indexes do
      # O painel soma por período; a tela do produto lista por produto.
      index [:paid_on]
      index [:product_id, :paid_on]
    end
  end

  actions do
    defaults [:read]

    read :for_product do
      description "Pagamentos de um produto, do mais recente para o mais antigo."

      argument :product_id, :uuid, allow_nil?: false

      filter expr(product_id == ^arg(:product_id))
      prepare build(sort: [paid_on: :desc, inserted_at: :desc], load: [:user])
    end

    create :register do
      description "Lança o pagamento de um produto, com o dia em que foi pago."
      primary? true

      accept [:amount, :paid_on, :note, :product_id]

      # Pagamento futuro é previsão, não pagamento: abateria do faturamento
      # um dinheiro que ainda não saiu.
      validate compare(:paid_on, less_than_or_equal_to: &Core.Clock.today/0) do
        message "a data do pagamento não pode ser no futuro"
      end

      change relate_actor(:user)

      # Pagamento e linha do log são uma escrita só.
      change Core.Changes.InTransaction
      change Core.Inventory.Changes.LogProductPayment
    end
  end

  policies do
    # Dinheiro pago a fornecedor é do administrador — quem lança e quem lê. O
    # visualizador lê, como lê tudo o que o admin lê.
    policy action_type(:read) do
      authorize_if actor_attribute_equals(:role, :admin)
      authorize_if actor_attribute_equals(:role, :viewer)
    end

    policy action_type(:create) do
      authorize_if actor_attribute_equals(:role, :admin)
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :amount, :decimal do
      description "Quanto foi pago, em reais."
      allow_nil? false
      public? true
      constraints greater_than: 0
    end

    attribute :paid_on, :date do
      description "Dia do pagamento, no calendário da loja. É por ele que o painel abate."
      allow_nil? false
      public? true
    end

    attribute :note, :string do
      description "Para quem, nota fiscal, forma de pagamento — o que ajudar a conferir."
      public? true
      constraints trim?: true, max_length: 300
    end

    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :product, Core.Inventory.Product do
      allow_nil? false
      attribute_writable? true
      public? true
    end

    belongs_to :user, Core.Accounts.User do
      description "Quem lançou o pagamento."
    end
  end
end
