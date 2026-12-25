defmodule Core.Orders.OrderItem do
  @moduledoc """
  Linha de um pedido.

  `product_name`, `price_per_gram`, `batch_label` e `cost_per_gram` são cópias
  do produto e do lote no momento da venda: o histórico precisa continuar
  verdadeiro mesmo depois de o produto mudar de preço, de nome, de o lote
  acabar ou de o produto ser desativado.

  É o par `price_per_gram` × `cost_per_gram` que dá o lucro da linha — por
  isso a venda diz de qual lote saiu a mercadoria.

  O preço cobrado (`price_per_gram`) fica na faixa do produto do dia da
  venda: do valor de custo ao preço de venda, que fica guardado em
  `list_price_per_gram`. Linha **pelo custo** (`at_cost`) é a que foi ao
  mínimo pelo atalho. Escolher o preço é de quem gerencia o estoque (ver a
  policy do pedido).
  """
  use Ash.Resource,
    otp_app: :h_stock,
    domain: Core.Orders,
    data_layer: AshSqlite.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  sqlite do
    table "order_items"
    repo Core.Repo

    # O SQLite só aceita coluna nova NOT NULL numa tabela com linhas se ela
    # vier com default — e os itens que já existem foram vendidos pelo preço.
    migration_defaults at_cost: "false"

    references do
      reference :order, on_delete: :delete
      reference :product, on_delete: :restrict
      reference :batch, on_delete: :restrict
    end
  end

  actions do
    defaults [:read]

    create :create do
      primary? true

      accept [
        :product_name,
        :grams,
        :price_per_gram,
        :total,
        :batch_label,
        :cost_per_gram,
        :total_cost,
        :product_id,
        :batch_id,
        :order_id,
        :at_cost,
        :list_price_per_gram
      ]
    end

    # As duas existem só para a edição do pedido (`Core.Orders.Changes.EditItems`),
    # que já acerta o estoque do lote na mesma transação. O custo da grama
    # continua o congelado na venda; muda o peso e, quando a linha passa a
    # (ou deixa de) ser vendida pelo custo ou ganha preço novo, o preço
    # cobrado e o preço de venda do dia contra o qual ele é medido.
    update :revise do
      accept [:grams, :price_per_gram, :at_cost, :total, :total_cost, :list_price_per_gram]
    end

    destroy :destroy do
      primary? true
    end
  end

  policies do
    # Visualizador enxerga, não age. Os itens nascem com o pedido: se ele pode
    # registrar (`can_register_orders`), cria os itens daquela venda.
    policy action_type([:update, :destroy]) do
      forbid_if actor_attribute_equals(:role, :viewer)
      authorize_if always()
    end

    policy [action_type(:create), actor_attribute_equals(:role, :viewer)] do
      authorize_if actor_attribute_equals(:can_register_orders, true)
    end

    # Mesma régua do pedido a que o item pertence: quem alcança o pedido
    # alcança o que tem dentro dele. O entregador entra por
    # `order.driver_id` — ele precisa conferir o que vai na sacola.
    policy action_type(:read) do
      authorize_if actor_attribute_equals(:role, :admin)
      authorize_if actor_attribute_equals(:role, :viewer)
      authorize_if actor_attribute_equals(:can_manage_orders, true)
      authorize_if expr(order.user_id == ^actor(:id))
      authorize_if expr(order.driver_id == ^actor(:id))
    end

    # Itens são criados junto do pedido, pela ação `:register`.
    policy action_type(:create) do
      authorize_if actor_present()
    end

    # Mudar ou tirar item só por dentro da edição do pedido, que já passou
    # pela régua dele e chama sem autorização própria. Direto, ninguém mexe:
    # item alterado sem o estoque acompanhar é o que não pode existir.
    policy action_type([:update, :destroy]) do
      forbid_if always()
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :product_name, :string do
      allow_nil? false
      public? true
    end

    attribute :grams, :decimal do
      allow_nil? false
      public? true
      constraints greater_than: 0
    end

    attribute :price_per_gram, :decimal do
      allow_nil? false
      public? true
      constraints min: 0
    end

    attribute :list_price_per_gram, :decimal do
      description """
      O preço de venda do produto (o máximo da faixa) no dia em que a linha
      entrou no pedido. Com o `price_per_gram`, diz quanto se deixou de
      faturar escolhendo preço abaixo dele. Vazio nas linhas de antes da faixa.
      """

      public? true
      constraints min: 0
    end

    attribute :at_cost, :boolean do
      description "Linha vendida pelo valor de custo do produto (o mínimo da faixa)."
      allow_nil? false
      default false
      public? true
    end

    attribute :total, :decimal do
      allow_nil? false
      public? true
      constraints min: 0
    end

    attribute :batch_label, :string do
      description "Nome do lote de onde a mercadoria saiu, congelado na venda."
      public? true
    end

    attribute :cost_per_gram, :decimal do
      description "Custo da grama no lote vendido."
      allow_nil? false
      public? true
      default Decimal.new(0)
      constraints min: 0
    end

    attribute :total_cost, :decimal do
      description "O que esta linha custou: `grams` × `cost_per_gram`."
      allow_nil? false
      public? true
      default Decimal.new(0)
      constraints min: 0
    end
  end

  relationships do
    belongs_to :order, Core.Orders.Order do
      allow_nil? false
      attribute_writable? true
    end

    belongs_to :product, Core.Inventory.Product do
      allow_nil? false
      attribute_writable? true
    end

    belongs_to :batch, Core.Inventory.Batch do
      description "Lote vendido. É para ele que a mercadoria volta no cancelamento."
      attribute_writable? true
    end
  end

  calculations do
    calculate :profit,
              :decimal,
              {Core.Calculations.Arithmetic, sub: [:total, :total_cost]} do
      description "Lucro bruto da linha, antes do desconto do pedido."
      public? true
    end
  end
end
