defmodule Web.CustomerController do
  @moduledoc """
  Clientes: a lista (quem deve primeiro), a ficha de cada um e o cadastro.

  O que cada um deve sai dos pedidos que a pessoa alcança
  (`Core.Orders.customer_balances/2`, com o ator): o gestor vê a dívida da
  loja inteira; o funcionário comum, só a das vendas dele. Cadastrar e
  corrigir aqui é do gestor de pedidos (policy do `Customer`) — quem vende
  cadastra o cliente novo na própria venda.
  """
  use Web, :controller

  require Ash.Query

  alias Core.Orders
  alias Core.Orders.{Customer, Order}
  alias Web.Serializers

  @recent 10

  @doc """
  Os clientes para escolher (na venda, na edição e no filtro dos pedidos),
  cada um com o que deve. Quem deve vem primeiro — o vencido antes —, o
  resto em ordem alfabética.
  """
  def options(user) do
    balances = Orders.customer_balances(user)

    Customer
    |> Ash.read!(actor: user)
    |> Enum.map(&Serializers.customer(&1, balances[&1.id]))
    |> Enum.sort_by(&{&1.overdue_orders == 0, &1.open_orders == 0, Customer.key(&1.name)})
  end

  @situations ~w(devendo vencidos)

  @doc """
  A lista: busca por nome (sem caixa nem acento) ou telefone, e o recorte
  `situacao` (`devendo`, `vencidos`). Os totais do topo são da loja inteira
  (do que a pessoa alcança), não do recorte.
  """
  def index(conn, params) do
    user = actor(conn)
    customers = options(user)
    situacao = if params["situacao"] in @situations, do: params["situacao"]
    search = presence(params["busca"])
    owing = Enum.filter(customers, &(&1.open_orders > 0))
    overdue = Enum.filter(owing, &(&1.overdue_orders > 0))

    conn
    |> assign_prop(:customers, customers |> situation(situacao) |> search(search))
    |> assign_prop(:filters, %{situacao: situacao})
    |> assign_prop(:search, search || "")
    |> assign_prop(:totals, %{
      customers: length(customers),
      owing: length(owing),
      owed: owing |> Enum.map(& &1.owed) |> Enum.sum(),
      overdue_customers: length(overdue),
      overdue: overdue |> Enum.map(& &1.overdue) |> Enum.sum()
    })
    |> assign_prop(:can_manage, manages_orders?(user))
    |> render_inertia("Customers/Index")
  end

  defp situation(customers, "devendo"), do: Enum.filter(customers, &(&1.open_orders > 0))
  defp situation(customers, "vencidos"), do: Enum.filter(customers, &(&1.overdue_orders > 0))
  defp situation(customers, _all), do: customers

  defp search(customers, nil), do: customers

  defp search(customers, term) do
    key = Customer.key(term)
    digits = String.replace(term, ~r/\D/, "")

    Enum.filter(customers, fn customer ->
      String.contains?(Customer.key(customer.name), key) or
        (digits != "" and
           String.contains?(String.replace(customer.phone || "", ~r/\D/, ""), digits))
    end)
  end

  @doc """
  A ficha: contato, o que deve (e o vencido), os pedidos em aberto inteiros
  e os mais recentes. A lista completa é a de pedidos com `?cliente=`.
  """
  def show(conn, %{"id" => id}) do
    user = actor(conn)

    case fetch(Customer, id, actor: user) do
      {:ok, customer} ->
        orders =
          Order
          |> Ash.Query.filter(customer_id == ^customer.id)
          |> Ash.Query.sort(inserted_at: :desc)
          |> Ash.Query.load([:user, :driver, :items_count])
          |> Ash.read!(actor: user)

        balance = Orders.customer_balances(user)[customer.id]
        costs = sees_stock?(user)
        serialize = &Serializers.order(&1, costs: costs)
        completed = Enum.filter(orders, &(&1.status == :completed))

        open =
          orders
          |> Enum.filter(&(&1.status == :completed and &1.payment_due_on && is_nil(&1.paid_at)))
          |> Enum.sort_by(& &1.payment_due_on, Date)

        conn
        |> assign_prop(:customer, Serializers.customer(customer, balance))
        |> assign_prop(:stats, %{
          orders: length(completed),
          bought:
            completed
            |> Enum.map(& &1.total)
            |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
            |> Decimal.to_float(),
          last_order_at: List.first(completed) && List.first(completed).inserted_at
        })
        |> assign_prop(:open_orders, Enum.map(open, serialize))
        |> assign_prop(:recent_orders, orders |> Enum.take(@recent) |> Enum.map(serialize))
        |> assign_prop(:total_orders, length(orders))
        |> assign_prop(:can_manage, manages_orders?(user))
        |> assign_prop(:today, Date.to_iso8601(Core.Clock.today()))
        |> render_inertia("Customers/Show")

      :error ->
        not_found(conn, ~p"/clientes", "Cliente não encontrado.")
    end
  end

  def create(conn, params) do
    case Orders.create_customer(attrs(params), actor: actor(conn)) do
      {:ok, customer} ->
        conn
        |> put_flash(:info, "Cliente #{customer.name} cadastrado.")
        |> redirect(to: ~p"/clientes/#{customer.id}")

      {:error, error} ->
        fail(conn, error, ~p"/clientes")
    end
  end

  def update(conn, %{"id" => id} = params) do
    user = actor(conn)

    with {:ok, customer} <- fetch(Customer, id, actor: user),
         {:ok, customer} <- Orders.update_customer(customer, attrs(params), actor: user) do
      conn
      |> put_flash(:info, "Cliente #{customer.name} atualizado.")
      |> redirect(to: ~p"/clientes/#{customer.id}")
    else
      :error -> not_found(conn, ~p"/clientes", "Cliente não encontrado.")
      {:error, error} -> fail(conn, error, ~p"/clientes/#{id}")
    end
  end

  defp attrs(params) do
    %{
      name: presence(params["name"]),
      phone: presence(params["phone"]),
      note: presence(params["note"])
    }
  end

  defp presence(nil), do: nil

  defp presence(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp presence(value), do: value
end
