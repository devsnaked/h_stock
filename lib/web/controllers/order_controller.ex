defmodule Web.OrderController do
  @moduledoc """
  Pedidos. A policy do `Core.Orders.Order` já limita o que cada um enxerga
  (admin vê tudo, funcionário vê os seus), então aqui não há filtro por dono —
  um pedido de outra pessoa simplesmente não é encontrado.
  """
  use Web, :controller

  require Ash.Query

  alias Core.Inventory.Product
  alias Core.Orders
  alias Core.Orders.Order
  alias Web.Serializers

  # Vinte cabem numa rolada de polegar sem a lista virar um rolo infinito, e
  # é pouco o bastante para a página responder mesmo com um ano de vendas.
  @per_page 20

  @doc """
  A lista de pedidos, com os filtros todos na URL (português, como o resto
  das rotas): `entrega`, `situacao`, `pagamento`, `cliente`, `vendedor`,
  `entregador`, `produto`, `de`/`ate`, `busca` e `pagina`. Filtro
  desconhecido ou valor que não existe é ignorado, nunca vira erro: é link
  velho ou URL editada à mão.

  "Quem vendeu" só vale para quem alcança os pedidos da equipe — para o
  funcionário comum a policy já limita a lista aos dele, e o filtro seria
  uma pergunta sem resposta.
  """
  def index(conn, params) do
    user = actor(conn)
    # Ver a equipe inteira (e filtrar por quem vendeu): quem gerencia pedidos
    # e o visualizador.
    manages? = sees_orders?(user)
    customers = Web.CustomerController.options(user)
    filters = filters(params, manages?)
    search = presence(params["busca"])
    number = page_number(params["pagina"])

    query =
      Order
      |> delivery_filter(filters.entrega)
      |> status_filter(filters.situacao)
      |> payment_filter(filters.pagamento)
      |> customer_filter(filters.cliente)
      |> seller_filter(filters.vendedor)
      |> driver_filter(filters.entregador)
      |> product_filter(filters.produto)
      |> period_filter(filters)
      |> search_filter(search)

    page =
      query
      |> sort(filters.pagamento)
      |> Ash.Query.load([:user, :driver, :items_count])
      |> Ash.read!(
        actor: user,
        page: [limit: @per_page, offset: (number - 1) * @per_page, count: true]
      )

    conn
    |> assign_prop(
      :orders,
      Enum.map(page.results, &Serializers.order(&1, costs: sees_stock?(user)))
    )
    |> assign_prop(:filters, filters)
    |> assign_prop(:search, search || "")
    |> assign_prop(:today, Date.to_iso8601(Core.Clock.today()))
    |> assign_prop(:owed, owed(query, filters.pagamento, user))
    # O que a folha de filtros oferece. São listas curtas (equipe, catálogo,
    # clientes), e os nomes servem também para os chips dos filtros ligados.
    |> assign_prop(:options, %{
      customers: customers,
      sellers: if(manages?, do: sellers(), else: []),
      drivers: drivers(user),
      products: product_options(user)
    })
    |> assign_prop(:page, %{
      number: number,
      size: @per_page,
      count: page.count,
      pages: max(ceil((page.count || 0) / @per_page), 1)
    })
    |> render_inertia("Orders/Index")
  end

  @deliveries ~w(pendentes caminho entregues)
  @statuses ~w(concluidos a-finalizar finalizados cancelados)
  @payments ~w(a-vista pendente vencidos pagos)

  defp filters(params, manages?) do
    period =
      case params do
        %{"de" => _} ->
          {from, to} = date_range(params)
          %{de: Date.to_iso8601(from), ate: Date.to_iso8601(to)}

        _ ->
          %{de: nil, ate: nil}
      end

    Map.merge(period, %{
      entrega: one_of(params["entrega"], @deliveries),
      situacao: one_of(params["situacao"], @statuses),
      pagamento: one_of(params["pagamento"], @payments),
      cliente: uuid(params["cliente"]),
      vendedor: if(manages?, do: uuid(params["vendedor"])),
      entregador: uuid(params["entregador"]),
      produto: uuid(params["produto"])
    })
  end

  defp one_of(value, allowed), do: if(value in allowed, do: value)

  defp uuid(value) do
    case Ecto.UUID.cast(to_string(value)) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  # Página fora de faixa é URL editada à mão ou link velho: cai na primeira,
  # que é o que a pessoa consegue usar, em vez de uma tela de erro.
  defp page_number(value) do
    case Integer.parse(to_string(value)) do
      {number, _rest} when number > 0 -> number
      _other -> 1
    end
  end

  # Busca da lista: nome do cliente, endereço, observação, código do pedido e
  # quem registrou ou está entregando — é assim que a pergunta chega no balcão
  # ("o pedido da Dona Marta", "o A3F291", "o que o João levou").
  #
  # O código não é coluna: ele é derivado do id (`Core.Orders.code/1`), então
  # a comparação desfaz os hífens do uuid no próprio banco.
  defp search_filter(query, nil), do: query

  defp search_filter(query, term) do
    like = "%#{term}%"
    code = term |> String.replace("-", "") |> String.upcase()

    Ash.Query.filter(
      query,
      ilike(customer_name, ^like) or ilike(delivery_address, ^like) or
        ilike(note, ^like) or ilike(user.name, ^like) or ilike(driver.name, ^like) or
        fragment("upper(replace(cast(? as text), '-', '')) like ?", id, ^"#{code}%")
    )
  end

  # Filtro de entrega. Cancelado nunca entra nas fatias de entrega — o pedido
  # deixou de existir para a operação.
  defp delivery_filter(query, "pendentes") do
    Ash.Query.filter(query, status == :completed and delivery_status == :pending)
  end

  defp delivery_filter(query, "caminho") do
    Ash.Query.filter(query, status == :completed and delivery_status == :out_for_delivery)
  end

  defp delivery_filter(query, "entregues") do
    Ash.Query.filter(query, status == :completed and delivery_status == :delivered)
  end

  defp delivery_filter(query, _filter), do: query

  defp status_filter(query, "concluidos"), do: Ash.Query.filter(query, status == :completed)
  defp status_filter(query, "cancelados"), do: Ash.Query.filter(query, status == :cancelled)

  defp status_filter(query, "a-finalizar"),
    do: Ash.Query.filter(query, status == :completed and is_nil(finalized_at))

  defp status_filter(query, "finalizados"),
    do: Ash.Query.filter(query, status == :completed and not is_nil(finalized_at))

  defp status_filter(query, _status), do: query

  # Sem `?de=`/`?ate=` a lista mostra os pedidos de qualquer data, os mais
  # recentes primeiro.
  defp period_filter(query, %{de: nil}), do: query

  defp period_filter(query, %{de: from, ate: to}) do
    {start_at, end_at} = Core.Clock.range(Date.from_iso8601!(from), Date.from_iso8601!(to))
    Ash.Query.filter(query, inserted_at >= ^start_at and inserted_at < ^end_at)
  end

  # Pagamento. "Pendente" é o que ainda falta receber: venda a prazo,
  # valendo, sem baixa — os vencidos inclusos. À vista já foi paga no balcão,
  # e cancelado não deve nada. "Vencido" usa o dia da loja, como
  # `Core.Orders.overdue?/2`.
  defp payment_filter(query, "a-vista") do
    Ash.Query.filter(query, status == :completed and is_nil(payment_due_on))
  end

  defp payment_filter(query, "pendente") do
    Ash.Query.filter(
      query,
      status == :completed and not is_nil(payment_due_on) and is_nil(paid_at)
    )
  end

  defp payment_filter(query, "vencidos") do
    today = Core.Clock.today()

    Ash.Query.filter(
      query,
      status == :completed and not is_nil(payment_due_on) and is_nil(paid_at) and
        payment_due_on < ^today
    )
  end

  # Recebido é dinheiro que ficou: venda cancelada depois da baixa não conta,
  # como no painel.
  defp payment_filter(query, "pagos") do
    Ash.Query.filter(
      query,
      status == :completed and not is_nil(payment_due_on) and not is_nil(paid_at)
    )
  end

  defp payment_filter(query, _payment), do: query

  # Pelo cadastro, não pelo nome gravado no pedido: o cliente renomeado
  # continua com os pedidos de antes.
  defp customer_filter(query, nil), do: query
  defp customer_filter(query, id), do: Ash.Query.filter(query, customer_id == ^id)

  # Na cobrança ("a prazo em aberto" ou "vencidos"), quanto falta receber do
  # recorte inteiro, não só da página: com o filtro de cliente, é quanto
  # aquele cliente deve.
  defp owed(query, payment, user) when payment in ["pendente", "vencidos"] do
    orders =
      query
      |> Ash.Query.select([:total, :down_payment, :amount_received])
      |> Ash.read!(actor: user)

    %{orders: length(orders), total: orders |> Orders.sum_balance() |> Decimal.to_float()}
  end

  defp owed(_query, _payment, _user), do: nil

  defp seller_filter(query, nil), do: query
  defp seller_filter(query, id), do: Ash.Query.filter(query, user_id == ^id)

  defp driver_filter(query, nil), do: query
  defp driver_filter(query, id), do: Ash.Query.filter(query, driver_id == ^id)

  defp product_filter(query, nil), do: query
  defp product_filter(query, id), do: Ash.Query.filter(query, exists(items, product_id == ^id))

  # Na cobrança, a pergunta é "quem vence primeiro": a lista de pendentes e
  # de vencidos sai pelo vencimento, o mais atrasado no topo. O resto segue
  # do mais recente.
  defp sort(query, payment) when payment in ["pendente", "vencidos"],
    do: Ash.Query.sort(query, payment_due_on: :asc, inserted_at: :desc)

  defp sort(query, _payment), do: Ash.Query.sort(query, inserted_at: :desc)

  # Quem pode ter registrado pedido: a equipe do balcão. Só nome e id — é
  # para o filtro, e quem o vê já enxerga esses nomes nos pedidos.
  defp sellers do
    Core.Accounts.User
    |> Ash.Query.filter(role in [:admin, :employee])
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(authorize?: false)
    |> Enum.map(&%{id: &1.id, name: &1.name})
  end

  defp product_options(user) do
    Product
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(actor: user)
    |> Enum.map(&%{id: &1.id, name: &1.name})
  end

  @doc """
  Tela de montar pedido.

  Os produtos vêm com os lotes que ainda têm saldo (`open_batches`): a venda
  precisa dizer de qual lote sai a mercadoria, porque é o custo daquele lote
  que vira o lucro. O custo em si só acompanha quem gerencia estoque.
  """
  def new(conn, _params) do
    user = actor(conn)

    conn
    |> assign_prop(:products, sellable_products(user, manages_stock?(user)))
    # A venda já pode sair com entregador definido — a lista vai junto, e é
    # curta (só quem está ativo).
    |> assign_prop(:drivers, drivers(user))
    # Os clientes, para escolher de quem é a venda — com o que cada um já
    # deve, para o balcão ver antes de vender a prazo de novo.
    |> assign_prop(:customers, Web.CustomerController.options(user))
    # O vencimento da venda a prazo é escolhido num calendário que começa
    # hoje — o hoje da loja, não o do aparelho.
    |> assign_prop(:today, Date.to_iso8601(Core.Clock.today()))
    |> render_inertia("Orders/New")
  end

  # O que pode entrar num pedido: produto ativo, com os lotes que ainda têm
  # saldo. Na edição entram também os produtos que já estão no pedido (mesmo
  # esgotados ou desativados): é deles que sai a faixa de preço de cada linha.
  defp sellable_products(user, costs, also_ids \\ []) do
    Product
    |> Ash.Query.filter((active == true and stock_grams > 0) or id in ^also_ids)
    |> Ash.Query.sort(name: :asc)
    |> Ash.Query.load(:open_batches)
    |> Ash.read!(actor: user)
    |> Enum.map(&with_batches(&1, costs))
  end

  defp with_batches(product, costs) do
    product
    |> Serializers.product(costs: costs, min_price: true)
    |> Map.put(:batches, Enum.map(product.open_batches, &Serializers.batch(&1, costs: costs)))
  end

  def show(conn, %{"id" => id}) do
    user = actor(conn)
    admin? = admin_view?(user)
    receipts? = sees_orders?(user)

    load =
      [:user, :driver, :items, :finalized_by] ++
        if(admin?, do: [:edited_by], else: []) ++
        if(receipts?, do: [receipts: [:user]], else: [])

    case fetch(Order, id, actor: user, load: load) do
      {:ok, order} ->
        conn
        |> assign_prop(
          :order,
          Serializers.order(order,
            with_items: true,
            costs: sees_stock?(user),
            edits: admin?,
            receipts: receipts?,
            # Mandar o link é trabalho de quem vende: nem o entregador nem o
            # visualizador que só consulta o recebem.
            tracking: registers_orders?(user)
          )
        )
        # A lista de entregadores é cara à toa numa tela que quase sempre só
        # exibe o pedido: vai como função, então só é buscada quando a página
        # realmente pede (o diálogo de despacho).
        |> assign_prop(:drivers, fn -> drivers(user) end)
        |> assign_prop(:receipt_max_bytes, Core.Orders.PaymentReceipt.max_bytes())
        |> render_inertia("Orders/Show")

      :error ->
        not_found(conn, ~p"/pedidos", "Pedido não encontrado.")
    end
  end

  # Entregador nenhum na lista quando quem olha é o próprio entregador: ele
  # não redistribui pedido.
  defp drivers(%{role: :driver}), do: []

  defp drivers(user) do
    Core.Accounts.User
    |> Ash.Query.for_read(:drivers, %{}, actor: user)
    |> Ash.read!(actor: user)
    |> Enum.map(&Serializers.driver/1)
  end

  @doc """
  Manda o pedido pronto para um entregador.

  O pedido continua na fila (`:pending`) até alguém dizer que saiu: quem
  marca a saída é o entregador, do celular dele, na tela de entregas.
  """
  def assign_driver(conn, %{"id" => id} = params) do
    user = actor(conn)

    with {:ok, order} <- fetch(Order, id, actor: user),
         {:ok, order} <-
           Orders.assign_driver(order, params["driver_id"], actor: user, load: [:driver]) do
      conn
      |> put_flash(:info, "Pedido #{Orders.code(order)} enviado para #{order.driver.name}.")
      |> redirect(to: ~p"/pedidos/#{order.id}")
    else
      :error ->
        not_found(conn, ~p"/pedidos", "Pedido não encontrado.")

      {:error, error} ->
        fail(conn, error, ~p"/pedidos/#{id}")
    end
  end

  @doc """
  Candidatos de endereço para o mapa (`GET /pedidos/endereco?q=...`).

  Responde JSON cru — é a única chamada do app que não é uma página Inertia.
  A lista vem do `Core.Geocoding`; serviço fora do ar devolve lista vazia com
  `available: false`, e a tela segue registrando o pedido sem mapa.
  """
  def geocode(conn, params) do
    case Core.Geocoding.search(params["q"] || "") do
      {:ok, places} -> json(conn, %{available: true, results: places})
      {:error, :unavailable} -> json(conn, %{available: false, results: []})
    end
  end

  def create(conn, params) do
    with {:ok, items} <- build_items(params["items"]),
         {:ok, customer} <- customer(params),
         {:ok, due_on} <- payment_due_on(params),
         {:ok, down} <- down_payment(params),
         {:ok, method} <- payment_method(params["payment_method"]) do
      delivery? = params["needs_delivery"] != false

      attrs = %{
        items: items,
        customer_id: customer[:customer_id],
        customer_name: customer[:customer_name],
        note: presence(params["note"]),
        discount_type: params["discount_type"] || "none",
        discount_value: to_decimal(params["discount_value"]) || Decimal.new(0),
        delivery_status: if(delivery?, do: :pending, else: :not_required),
        # Retirada no balcão não guarda endereço: se a pessoa desligou a
        # entrega depois de digitar, o que vale é o último gesto dela.
        delivery_address: if(delivery?, do: presence(params["delivery_address"])),
        delivery_lat: if(delivery?, do: coordinate(params["delivery_lat"])),
        delivery_lon: if(delivery?, do: coordinate(params["delivery_lon"])),
        # Entregador escolhido na hora da venda. Sem entrega não há para
        # quem mandar, e o domínio recusaria a combinação.
        driver_id: if(delivery?, do: presence(params["driver_id"])),
        payment_due_on: due_on,
        down_payment: down,
        payment_method: method
      }

      case Orders.register_order(attrs, actor: actor(conn)) do
        {:ok, order} ->
          conn
          |> put_flash(:info, "Pedido #{Orders.code(order)} registrado.")
          |> redirect(to: ~p"/pedidos/#{order.id}")

        {:error, error} ->
          fail(conn, error, ~p"/pedidos/novo")
      end
    else
      {:error, error} -> fail(conn, error, ~p"/pedidos/novo")
    end
  end

  # Toda venda pela tela diz para quem foi: o cliente escolhido na lista
  # (`customer_id`) ou o nome de um cliente novo, que o domínio cadastra
  # junto com o pedido. No domínio só a venda a prazo exige — como a forma
  # de pagamento, que só a finalização exige.
  defp customer(params) do
    case {uuid(params["customer_id"]), presence(params["customer_name"])} do
      {nil, nil} -> {:error, [%{field: :customer_id, message: "escolha o cliente"}]}
      {nil, name} -> {:ok, %{customer_name: name}}
      {id, _name} -> {:ok, %{customer_id: id}}
    end
  end

  # À vista não leva data, mesmo que a pessoa tenha escolhido uma antes de
  # voltar atrás: vale o último gesto, como no endereço da retirada. A prazo
  # sem data é pergunta sem resposta — o domínio aceitaria (viraria à vista),
  # e a venda que devia ser cobrada sumiria da lista de cobrança.
  defp payment_due_on(%{"on_credit" => on_credit} = params) when on_credit in [true, "true"] do
    case Date.from_iso8601(to_string(params["payment_due_on"])) do
      {:ok, date} ->
        {:ok, date}

      {:error, _reason} ->
        {:error, [%{field: :payment_due_on, message: "escolha o dia do pagamento"}]}
    end
  end

  defp payment_due_on(_params), do: {:ok, nil}

  # A entrada só existe na venda a prazo, e vem em reais como foi digitada
  # ("50,00"). À vista vai zero, mesmo que a pessoa tenha digitado antes de
  # voltar atrás — o último gesto, como a data.
  defp down_payment(%{"on_credit" => on_credit} = params) when on_credit in [true, "true"] do
    case to_decimal(params["down_payment"]) do
      nil -> {:ok, Decimal.new(0)}
      %Decimal{} = value -> {:ok, value}
      :error -> {:error, [%{field: :down_payment, message: "informe um valor válido"}]}
    end
  end

  defp down_payment(_params), do: {:ok, Decimal.new(0)}

  @payment_methods %{"cash" => :cash, "pix" => :pix, "card" => :card, "transfer" => :transfer}

  # A forma de pagamento decide se a finalização pede comprovante; venda nova
  # sempre a informa. Pedido antigo, sem ela, recebe na finalização.
  defp payment_method(value) do
    case Map.fetch(@payment_methods, to_string(value || "")) do
      {:ok, method} -> {:ok, method}
      :error -> {:error, [%{field: :payment_method, message: "escolha a forma de pagamento"}]}
    end
  end

  @doc """
  Formulário de edição: cliente, observação, endereço, forma de pagamento e
  os itens.

  Os produtos vêm como na tela de novo pedido (lotes com saldo), para incluir
  linha nova. A linha que já estava no pedido mantém lote, preço e custo da
  venda; muda o peso.
  """
  def edit(conn, %{"id" => id}) do
    user = actor(conn)
    costs = manages_stock?(user)

    case fetch(Order, id, actor: user, load: [:items]) do
      {:ok, %{status: :cancelled} = order} ->
        conn
        |> put_flash(:error, "Pedido cancelado não pode ser editado.")
        |> redirect(to: ~p"/pedidos/#{order.id}")

      {:ok, order} ->
        conn
        |> assign_prop(:order, Serializers.order(order, with_items: true, costs: costs))
        |> assign_prop(:customers, Web.CustomerController.options(user))
        |> assign_prop(
          :products,
          sellable_products(user, costs, Enum.map(order.items, & &1.product_id))
        )
        |> assign_prop(:today, Date.to_iso8601(Core.Clock.today()))
        |> render_inertia("Orders/Edit")

      :error ->
        not_found(conn, ~p"/pedidos", "Pedido não encontrado.")
    end
  end

  def update(conn, %{"id" => id} = params) do
    user = actor(conn)

    with {:ok, order} <- fetch(Order, id, actor: user),
         {:ok, attrs} <- edit_attrs(order, params),
         {:ok, order} <- Orders.edit_order(order, attrs, actor: user) do
      conn
      |> put_flash(:info, "Pedido #{Orders.code(order)} atualizado.")
      |> redirect(to: ~p"/pedidos/#{order.id}")
    else
      :error ->
        not_found(conn, ~p"/pedidos", "Pedido não encontrado.")

      {:error, error} ->
        fail(conn, error, ~p"/pedidos/#{id}/editar")
    end
  end

  # Só vai para o domínio o que o pedido pode ter: retirada não tem
  # endereço, e venda já paga não troca de forma de pagamento nem de itens —
  # a tela nem mostra esses campos, e o domínio recusaria de qualquer jeito.
  defp edit_attrs(order, params) do
    attrs = Map.put(edit_customer(order, params), :note, presence(params["note"]))

    # A forma de pagamento só vai quando veio (e o pedido não está
    # finalizado — aí a tela nem mostra o campo, e o domínio recusaria).
    method =
      if Map.has_key?(params, "payment_method") and is_nil(order.finalized_at),
        do: payment_method(params["payment_method"]),
        else: {:ok, nil}

    with {:ok, method} <- method do
      attrs = if method, do: Map.put(attrs, :payment_method, method), else: attrs
      edit_attrs(order, params, attrs)
    end
  end

  # O mesmo cliente de antes não vai: mandá-lo reescreveria o nome gravado na
  # venda com o do cadastro de hoje. Sem cliente nenhum (pedido antigo, sem
  # nome), fica como está.
  defp edit_customer(order, params) do
    case customer(params) do
      {:ok, %{customer_id: id}} when id == order.customer_id -> %{}
      {:ok, customer} -> customer
      {:error, _none} -> %{}
    end
  end

  defp edit_attrs(order, params, attrs) do
    attrs =
      if order.delivery_status == :not_required do
        attrs
      else
        Map.merge(attrs, %{
          delivery_address: presence(params["delivery_address"]),
          delivery_lat: coordinate(params["delivery_lat"]),
          delivery_lon: coordinate(params["delivery_lon"])
        })
      end

    cond do
      order.paid_at != nil ->
        {:ok, attrs}

      Map.has_key?(params, "items") ->
        with {:ok, due_on} <- payment_due_on(params),
             {:ok, down} <- down_payment(params),
             {:ok, items} <- build_items(params["items"]) do
          {:ok, Map.merge(attrs, %{payment_due_on: due_on, down_payment: down, items: items})}
        end

      true ->
        with {:ok, due_on} <- payment_due_on(params),
             {:ok, down} <- down_payment(params),
             do: {:ok, Map.merge(attrs, %{payment_due_on: due_on, down_payment: down})}
    end
  end

  @doc """
  O gestor de pedidos fecha o pedido. As regras (entrega terminada, a prazo
  com baixa, comprovante salvo em dinheiro) são do domínio; pedido antigo sem
  forma de pagamento a recebe aqui.
  """
  def finalize(conn, %{"id" => id} = params) do
    user = actor(conn)

    with {:ok, order} <- fetch(Order, id, actor: user),
         {:ok, attrs} <- finalize_attrs(order, params),
         {:ok, order} <- Orders.finalize_order(order, attrs, actor: user) do
      conn
      |> put_flash(:info, "Pedido #{Orders.code(order)} finalizado.")
      |> redirect(to: ~p"/pedidos/#{order.id}")
    else
      :error ->
        not_found(conn, ~p"/pedidos", "Pedido não encontrado.")

      {:error, error} ->
        fail(conn, error, ~p"/pedidos/#{id}")
    end
  end

  defp finalize_attrs(%{payment_method: nil}, params) do
    with {:ok, method} <- payment_method(params["payment_method"]),
         do: {:ok, %{payment_method: method}}
  end

  defp finalize_attrs(_order, _params), do: {:ok, %{}}

  def cancel(conn, %{"id" => id} = params) do
    user = actor(conn)

    case fetch(Order, id, actor: user) do
      {:ok, order} ->
        case Orders.cancel_order(order, %{reason: presence(params["reason"])}, actor: user) do
          {:ok, order} ->
            conn
            |> put_flash(:info, "Pedido #{Orders.code(order)} cancelado e estoque devolvido.")
            |> redirect(to: ~p"/pedidos/#{order.id}")

          {:error, error} ->
            fail(conn, error, ~p"/pedidos/#{id}")
        end

      :error ->
        not_found(conn, ~p"/pedidos", "Pedido não encontrado.")
    end
  end

  @doc """
  Avança (ou desfaz) o estágio de entrega do pedido.

  As três operações moram na mesma action porque são o mesmo gesto na tela —
  um botão que muda de rótulo conforme o estágio.
  """
  def delivery(conn, %{"id" => id, "estagio" => stage}) do
    user = actor(conn)

    with {:ok, order} <- fetch(Order, id, actor: user),
         {:ok, action} <- delivery_action(stage),
         {:ok, order} <- apply(Orders, action, [order, [actor: user]]) do
      conn
      |> put_flash(:info, delivery_message(order))
      |> redirect(to: ~p"/pedidos/#{order.id}")
    else
      :error ->
        not_found(conn, ~p"/pedidos", "Pedido não encontrado.")

      {:error, :invalid_stage} ->
        not_found(conn, ~p"/pedidos/#{id}", "Estágio de entrega inválido.")

      {:error, error} ->
        fail(conn, error, ~p"/pedidos/#{id}")
    end
  end

  defp delivery_action("saiu"), do: {:ok, :mark_out_for_delivery}
  defp delivery_action("entregue"), do: {:ok, :mark_delivered}
  defp delivery_action("reabrir"), do: {:ok, :reopen_delivery}
  defp delivery_action(_stage), do: {:error, :invalid_stage}

  defp delivery_message(%{delivery_status: :out_for_delivery}), do: "Pedido saiu para entrega."
  defp delivery_message(%{delivery_status: :delivered}), do: "Entrega confirmada."
  defp delivery_message(_order), do: "Pedido voltou para a fila de entrega."

  # O carrinho chega como `[%{"product_id" => id, "batch_id" => id,
  # "quantity" => "1,5", "unit" => "kg", "at_cost" => false}]`. Na edição, a
  # linha que já estava no pedido vem como `%{"id" => item_id, "quantity",
  # "unit", "at_cost"}` — o lote e o custo dela são os da venda. Quem escolhe
  # o preço manda também `"price" => "55,00", "price_unit" => "kg"`. As
  # conversões (gramas, preço por grama) são feitas aqui; a faixa de preço, o
  # lote e quem pode escolher preço são do domínio.
  defp build_items(items) when is_list(items) and items != [] do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      grams = to_grams(item["quantity"], item["unit"])
      at_cost = item["at_cost"] in [true, "true"]
      price = to_price_per_gram(presence(item["price"]), item["price_unit"] || "g")

      case {grams, price, presence(item["id"]), presence(item["batch_id"])} do
        {_grams, :error, _id, _batch_id} ->
          {:halt, {:error, [%{field: :items, message: "informe um preço válido para cada item"}]}}

        {%Decimal{} = grams, price, id, _batch_id} when is_binary(id) ->
          {:cont, {:ok, [%{id: id, grams: grams, at_cost: at_cost, price_per_gram: price} | acc]}}

        {%Decimal{} = grams, price, nil, batch_id} when is_binary(batch_id) ->
          entry = %{
            product_id: item["product_id"],
            batch_id: batch_id,
            grams: grams,
            at_cost: at_cost,
            price_per_gram: price
          }

          {:cont, {:ok, [entry | acc]}}

        {%Decimal{}, _price, nil, nil} ->
          {:halt, {:error, [%{field: :items, message: "escolha o lote de cada item"}]}}

        _ ->
          {:halt, {:error, [%{field: :items, message: "informe um peso válido para cada item"}]}}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      error -> error
    end
  end

  defp build_items(_items),
    do: {:error, [%{field: :items, message: "adicione ao menos um produto"}]}

  # Coordenada que a tela mandou junto do endereço escolhido. Lixo aqui não é
  # erro de formulário: o pedido vale sem mapa, então o que não for número
  # simplesmente não é gravado.
  defp coordinate(value) do
    case to_decimal(presence(value)) do
      %Decimal{} = decimal -> decimal
      _other -> nil
    end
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
