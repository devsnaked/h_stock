defmodule Core.Orders.PaymentReceipt do
  @moduledoc """
  Comprovante de pagamento anexado a um pedido: a foto ou o PDF que o cliente
  mandou (Pix, transferência, boleto pago).

  É de quem gerencia pedidos — admin ou `can_manage_orders` — anexar, abrir e
  remover. O funcionário comum vende, mas quem confere se o dinheiro entrou é
  o gestor; o entregador não chega aqui.

  **O arquivo mora no banco**, numa tabela à parte. O banco é o sistema
  inteiro (`docker-compose.prod.yml`): o `backup.sh` traz um arquivo só, o
  `restore-dev.sh` o devolve, e um comprovante em disco ficaria fora dos
  dois. O conteúdo (`content`) não entra nas leituras normais
  (`select_by_default? false`): listar comprovantes não carrega megabytes.
  Para abrir um, peça o campo (`Core.Orders.receipt_file/3`).

  **Quem diz o tipo são os bytes**, não o nome nem o que o navegador
  declarou: JPEG, PNG, WebP ou PDF, até `max_bytes/0`. É o que deixa servir o
  arquivo de volta com o `content-type` gravado sem abrir porta para HTML
  disfarçado de imagem. Ver `Core.Orders.Changes.ReadReceiptFile`.

  **A prazo, o comprovante traz o valor pago** (`amount`), que abate o
  restante do pedido; quando o restante zera, o pedido está quitado
  (`Core.Orders.Changes.SettleReceipt`). Vários comprovantes, várias
  parcelas. À vista, quitado ou cancelado, o comprovante vem sem valor — é
  só a prova. Ver `Core.Orders.Changes.CheckReceiptAmount`.

  Anexar e remover escrevem no log de auditoria, sob o pedido. A linha da
  remoção guarda nome, tipo e tamanho do que saiu — o arquivo em si não volta.
  Remover um comprovante com valor devolve o valor ao restante.
  """
  use Ash.Resource,
    otp_app: :h_stock,
    domain: Core.Orders,
    data_layer: AshSqlite.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  @max_bytes 5_000_000

  @doc "Tamanho máximo do arquivo, em bytes."
  def max_bytes, do: @max_bytes

  sqlite do
    table "order_receipts"
    repo Core.Repo

    references do
      reference :order, on_delete: :delete
      reference :user, on_delete: :nilify
    end

    custom_indexes do
      index [:order_id]
    end
  end

  actions do
    defaults [:read]

    create :attach do
      description """
      Anexa o arquivo ao pedido. Tipo e tamanho saem dos bytes; o valor, a
      prazo, abate o restante.
      """

      primary? true

      accept [:order_id, :filename, :content, :amount]

      change Core.Orders.Changes.ReadReceiptFile
      change Core.Orders.Changes.CheckReceiptAmount
      change relate_actor(:user)

      # Comprovante, abatimento e linhas do log são uma escrita só.
      change Core.Changes.InTransaction
      change {Core.Orders.Changes.LogReceipt, action: :order_receipt_attached}
      change {Core.Orders.Changes.SettleReceipt, sign: 1}
    end

    destroy :remove do
      description "Tira o comprovante do pedido (anexado errado, arquivo trocado)."
      primary? true
      require_atomic? false

      # O comprovante de um pedido finalizado é o que sustenta a finalização:
      # tirá-lo deixaria o pedido fechado sem a prova que o fechou.
      validate Core.Orders.Validations.OrderNotFinalized

      change Core.Changes.InTransaction
      change {Core.Orders.Changes.LogReceipt, action: :order_receipt_removed}
      change {Core.Orders.Changes.SettleReceipt, sign: -1}
    end
  end

  policies do
    # Conferir pagamento é de quem gerencia pedidos — a mesma régua que
    # alcança os pedidos da equipe. Entregador nunca tem a flag
    # (`NormalizePermissions`). O visualizador abre os comprovantes, mas não
    # anexa nem remove.
    policy action_type(:read) do
      authorize_if actor_attribute_equals(:role, :admin)
      authorize_if actor_attribute_equals(:role, :viewer)
      authorize_if actor_attribute_equals(:can_manage_orders, true)
    end

    policy action_type([:create, :destroy]) do
      authorize_if actor_attribute_equals(:role, :admin)
      authorize_if actor_attribute_equals(:can_manage_orders, true)
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :filename, :string do
      description "Nome do arquivo como veio do aparelho, só para reconhecer na lista."
      allow_nil? false
      public? true
      constraints trim?: true, max_length: 200
    end

    attribute :content_type, :string do
      description "Detectado pelos bytes do arquivo, nunca informado pelo navegador."
      allow_nil? false
      public? true
      writable? false
    end

    attribute :size, :integer do
      description "Tamanho em bytes."
      allow_nil? false
      public? true
      writable? false
    end

    attribute :content, :binary do
      allow_nil? false
      select_by_default? false
      sensitive? true
    end

    attribute :amount, :decimal do
      description """
      Quanto o cliente pagou com este comprovante, na venda a prazo. Vazio no
      comprovante que é só prova (à vista, ou pedido já quitado).
      """

      public? true
      constraints min: 0
    end

    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :order, Core.Orders.Order do
      allow_nil? false
      attribute_writable? true
      public? true
    end

    belongs_to :user, Core.Accounts.User do
      description "Quem anexou."
    end
  end
end
