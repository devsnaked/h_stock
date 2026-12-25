defmodule Core.Orders.Customer do
  @moduledoc """
  Cliente da loja: quem compra, e — na venda a prazo — quem deve.

  O pedido aponta para o cliente (`Order.customer_id`) e guarda também o
  nome dele **como estava na venda** (`Order.customer_name`), como guarda o
  preço e o lote: renomear o cliente depois não reescreve o pedido antigo.

  O nome é a identidade na prática do balcão, então ele não se repete — e
  "Dona Márta", "dona marta" e "Dona Marta " são o mesmo nome (`key/1`,
  gravado em `key`, com índice único). Quem quiser dois clientes com o mesmo
  nome escreve o que os distingue ("João da padaria").

  Cadastrar o cliente acontece na própria venda, por quem vende: o nome novo
  digitado no pedido vira cliente na transação do registro
  (`Core.Orders.Changes.SetCustomer`). Aqui, criar e corrigir (nome,
  telefone, observação) são do gestor de pedidos. Não há destroy: cliente
  com pedido não some, e o pedido precisa de para onde apontar.

  Endereço não mora aqui: cada entrega tem o seu, no pedido.
  """
  use Ash.Resource,
    otp_app: :h_stock,
    domain: Core.Orders,
    data_layer: AshSqlite.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  sqlite do
    table "customers"
    repo Core.Repo

    references do
      reference :created_by, on_delete: :nilify
    end
  end

  actions do
    defaults [:read]

    create :create do
      description "Cadastra o cliente."
      primary? true

      accept [:name, :phone, :note]

      change Core.Orders.Changes.SetCustomerKey
      change relate_actor(:created_by, allow_nil?: true)
    end

    update :update do
      description "Corrige nome, telefone ou observação."
      primary? true
      require_atomic? false

      accept [:name, :phone, :note]

      change Core.Orders.Changes.SetCustomerKey
    end
  end

  policies do
    # Cliente é do balcão: o entregador não vende e não precisa da lista.
    policy action_type(:read) do
      forbid_if actor_attribute_equals(:role, :driver)
      authorize_if actor_present()
    end

    # Visualizador não cria nem altera (o cliente novo de uma venda dele entra
    # pelo registro do pedido, que tem a própria policy).
    policy action_type([:create, :update]) do
      forbid_if actor_attribute_equals(:role, :viewer)
      authorize_if actor_attribute_equals(:role, :admin)
      authorize_if actor_attribute_equals(:can_manage_orders, true)
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :name, :string do
      allow_nil? false
      public? true
      constraints trim?: true, max_length: 120
    end

    attribute :key, :string do
      description "O nome sem caixa, acento nem espaço repetido (`key/1`). Único."
      allow_nil? false
      writable? false
    end

    attribute :phone, :string do
      description "Para cobrar e combinar a entrega. Opcional."
      public? true
      constraints trim?: true, max_length: 40
    end

    attribute :note, :string do
      description "O que ajuda o balcão: ponto de referência, como prefere pagar."
      public? true
      constraints trim?: true, max_length: 500
    end

    create_timestamp :inserted_at
    update_timestamp :updated_at
  end

  relationships do
    belongs_to :created_by, Core.Accounts.User do
      description "Quem cadastrou (na venda, quem vendeu)."
    end

    has_many :orders, Core.Orders.Order
  end

  identities do
    identity :unique_key, [:key] do
      message "já existe um cliente com esse nome"
      field_names [:name]
    end
  end

  @doc """
  O nome como o balcão o reconhece: sem diferença de caixa, acento e espaço.
  É a chave do índice único e a da busca pelo nome digitado na venda.
  """
  @spec key(String.t()) :: String.t()
  def key(name) do
    name
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.split()
    |> Enum.join(" ")
    |> String.downcase()
  end
end
