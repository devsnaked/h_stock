defmodule Core.Analytics do
  @moduledoc """
  Os números da loja para o painel, **uma categoria por função**.

  A divisão não é estética: cada bloco do painel busca o próprio dado quando
  entra na tela (`inertia_optional` + `WhenVisible`), e é esta separação que
  permite isso. Cada função lê só os pedidos que a sua pergunta precisa, com
  as colunas que ela usa — o ranking de produtos carrega os itens, o quadro de
  entrega não; o resumo de vendas nem toca em produto.

  Tudo é lido **com o ator**, então a mesma função devolve a loja inteira para
  o admin e só os próprios pedidos para o funcionário comum, sem nenhum `if`
  aqui dentro. É a policy do `Core.Orders.Order` que decide.

  Custo e lucro só entram com `costs?`, a mesma régua de quem enxerga custo em
  qualquer outra tela.

  **Qual seção existe para quem é outra pergunta**, e ela não se responde aqui:
  é `Core.Accounts.Permissions`. Quem chama percorre as seções liberadas para o
  ator e só pede aquelas (é o que o `Web.DashboardController` faz), então uma
  seção sem permissão não chega a virar consulta. Chamada nova a este módulo —
  um relatório, uma API — precisa fazer o mesmo: aqui dentro não há filtro por
  seção.

  As contas são feitas em memória de propósito: um dia, uma semana ou um mês
  de uma loja cabem folgados, e escrever isto como agregação SQL custaria
  legibilidade sem devolver velocidade que faça diferença.
  """

  require Ash.Query

  # Quantos pedidos o mapa desenha, no máximo. Ver `map/3`.
  @map_limit 300

  alias Core.Clock
  alias Core.Inventory.Product
  alias Core.Inventory.ProductPayment
  alias Core.Orders
  alias Core.Orders.Order
  alias Core.Orders.PaymentReceipt

  @doc """
  Vendas do período: a série por dia, os totais e o que foi cancelado.

  Os dias sem venda entram zerados — um buraco no meio do gráfico é ruído; um
  zero é informação.

  Os totais separam o faturamento à vista do a prazo (o a prazo é venda, mas
  ainda não é dinheiro no caixa). A entrada de uma venda a prazo foi paga no
  balcão e por isso conta como à vista; a prazo é só o restante. Para o grupo
  do estoque vem também o que a faixa de preço custou: quanto se deixou de
  faturar vendendo abaixo do preço de venda (contra o preço de venda do dia,
  guardado no item) e quanto saiu pelo valor de custo. É a única leitura daqui
  que carrega os itens, e só para quem vê o custo.

  Com `payments?` (o administrador) os totais trazem também o que foi pago
  pelos produtos no período (`Core.Inventory.ProductPayment`, pelo dia do
  pagamento) e o faturamento já com esse valor abatido (`net_revenue`). A loja
  inteira paga fornecedor, então o abatimento só faz sentido para quem vê as
  vendas da loja inteira — é a mesma régua da policy do pagamento.
  """
  def sales(actor, from, to, costs?, payments?) do
    orders =
      orders(
        actor,
        from,
        to,
        [:status, :total, :cost_total, :discount_total, :payment_due_on, :down_payment],
        load: if(costs?, do: [:items], else: [])
      )

    sold = Enum.filter(orders, &(&1.status == :completed))
    by_day = Enum.group_by(sold, &local_date(&1.inserted_at))

    daily =
      from
      |> Date.range(to)
      |> Enum.map(fn date ->
        day = Map.get(by_day, date, [])

        base = %{
          date: Date.to_iso8601(date),
          orders: length(day),
          revenue: sum(day, & &1.total),
          discount: sum(day, & &1.discount_total)
        }

        with_costs(base, costs?, fn ->
          %{cost: sum(day, & &1.cost_total), profit: sum(day, &profit_of/1)}
        end)
      end)

    cancelled = Enum.filter(orders, &(&1.status == :cancelled))
    revenue = sum(sold, & &1.total)

    %{
      daily: daily,
      totals:
        %{
          orders: length(sold),
          revenue: revenue,
          discount: sum(sold, & &1.discount_total),
          ticket: if(sold == [], do: 0.0, else: revenue / length(sold)),
          cash: sum(sold, &cash_of/1),
          credit: sold |> Enum.reject(&is_nil(&1.payment_due_on)) |> sum(&Orders.financed/1)
        }
        |> with_costs(costs?, fn ->
          %{
            cost: sum(sold, & &1.cost_total),
            profit: sum(sold, &profit_of/1),
            pricing: pricing(Enum.flat_map(sold, & &1.items))
          }
        end)
        |> with_payments(payments?, fn -> product_payments(actor, from, to, sold) end),
      cancellations: %{count: length(cancelled), total: sum(cancelled, & &1.total)}
    }
  end

  defp with_payments(totals, false, _fun), do: totals
  defp with_payments(totals, true, fun), do: Map.merge(totals, fun.())

  # Pagamentos de produto pelo dia em que foram pagos — a data é da loja, e o
  # recorte do painel também. As duas somas ficam em `Decimal` até o fim: o
  # faturamento líquido é dinheiro, e subtração em ponto flutuante não é.
  defp product_payments(actor, from, to, sold) do
    paid =
      ProductPayment
      |> Ash.Query.filter(paid_on >= ^from and paid_on <= ^to)
      |> Ash.Query.select([:id, :amount])
      |> Ash.read!(actor: actor)

    payments = Enum.reduce(paid, Decimal.new(0), &Decimal.add(&1.amount, &2))
    revenue = Enum.reduce(sold, Decimal.new(0), &Decimal.add(&1.total, &2))

    %{payments: number(payments), net_revenue: number(Decimal.sub(revenue, payments))}
  end

  # O que a faixa de preço custou no período. "Abaixo do preço" é a diferença
  # para o preço de venda do dia, linha a linha; a linha pelo custo é contada
  # **só** no quadro dela, senão as duas leituras somadas cobrariam o mesmo
  # item duas vezes. Linha de antes da faixa não tem preço de venda guardado e
  # fica de fora (não há com o que comparar).
  defp pricing(items) do
    at_cost = Enum.filter(items, & &1.at_cost)

    below =
      Enum.filter(items, fn item ->
        item.list_price_per_gram != nil and
          Decimal.lt?(item.price_per_gram, item.list_price_per_gram) and
          not item.at_cost
      end)

    %{
      below_list: %{
        items: length(below),
        amount:
          sum(below, fn item ->
            item.grams
            |> Decimal.mult(Decimal.sub(item.list_price_per_gram, item.price_per_gram))
            |> Decimal.round(2)
          end)
      },
      at_cost: %{items: length(at_cost), total: sum(at_cost, & &1.total)}
    }
  end

  # O que entrou no caixa na hora da venda: tudo, à vista; a entrada, a prazo.
  defp cash_of(%{payment_due_on: nil, total: total}), do: total
  defp cash_of(order), do: order.down_payment

  @doc """
  Vendas a prazo: o que os clientes devem **agora** e como o prazo andou no
  período.

  O que está em aberto não depende do recorte — a conta que venceu mês passado
  continua sendo dinheiro na rua hoje, como a fila de entrega. O período
  responde outras perguntas: quanto da venda foi a prazo, e quanto entrou de
  pagamento (pela data em que entrou, não pela data da venda).

  Em aberto, vencido e a vencer são o que **ainda falta** de cada venda
  (`Orders.balance_due/1`): a entrada e as parcelas já recebidas não são
  dívida de ninguém. O vendido a prazo do período é o que ficou para depois
  no dia da venda (`Orders.financed/1`). O recebido são os valores dos
  comprovantes anexados no período.
  """
  def receivables(actor, from, to) do
    today = Clock.today()
    week_end = Date.add(today, 6)

    open =
      Order
      |> Ash.Query.filter(status == :completed and not is_nil(payment_due_on) and is_nil(paid_at))
      |> Ash.Query.select([
        :id,
        :customer_name,
        :total,
        :down_payment,
        :amount_received,
        :status,
        :payment_due_on,
        :paid_at
      ])
      |> Ash.Query.sort(payment_due_on: :asc, inserted_at: :asc)
      |> Ash.read!(actor: actor)

    overdue = Enum.filter(open, &Orders.overdue?(&1, today))

    due_soon =
      Enum.filter(open, fn order ->
        Date.compare(order.payment_due_on, today) != :lt and
          Date.compare(order.payment_due_on, week_end) != :gt
      end)

    sold =
      actor
      |> orders(from, to, [:status, :total, :down_payment, :payment_due_on])
      |> Enum.filter(&(&1.status == :completed))

    on_credit = Enum.filter(sold, &(&1.payment_due_on != nil))
    received = received(actor, from, to)

    revenue = sum(sold, & &1.total)
    credit = sum(on_credit, &Orders.financed/1)

    %{
      open: tally(open),
      overdue: tally(overdue),
      # Os próximos sete dias, hoje incluído: é a cobrança da semana.
      due_soon: tally(due_soon),
      period: %{
        orders: length(on_credit),
        total: credit,
        # Fração do faturamento do período que foi vendida a prazo.
        share: if(revenue == 0, do: 0.0, else: credit / revenue),
        received: %{
          orders: received |> Enum.uniq_by(& &1.order_id) |> length(),
          total: sum(received, & &1.amount)
        },
        # Parcelas pagas depois do dia combinado — a pontualidade de quem
        # compra a prazo.
        received_late: Enum.count(received, & &1.late?)
      },
      # O que está em aberto, pelo mês do vencimento: quanto entra quando.
      schedule:
        open
        |> Enum.group_by(&Calendar.strftime(&1.payment_due_on, "%Y-%m"))
        |> Enum.map(fn {month, orders} -> Map.put(tally(orders), :month, month) end)
        |> Enum.sort_by(& &1.month),
      # Os mais atrasados primeiro: é a lista de quem cobrar.
      overdue_orders:
        overdue
        |> Enum.take(5)
        |> Enum.map(fn order ->
          %{
            id: order.id,
            code: Orders.code(order),
            customer_name: order.customer_name,
            total: number(Orders.balance_due(order)),
            payment_due_on: Date.to_iso8601(order.payment_due_on),
            days_late: Date.diff(today, order.payment_due_on)
          }
        end)
    }
  end

  defp tally(orders), do: %{orders: length(orders), total: sum(orders, &Orders.balance_due/1)}

  # Parcelas recebidas no período: os comprovantes com valor, pela data em que
  # foram anexados. O comprovante é lido sem ator — a policy dele é do gestor
  # de pedidos — e só conta o de pedido que o ator alcança: a mesma régua de
  # quem vê os pedidos, aplicada na leitura deles.
  defp received(actor, from, to) do
    {start_at, end_at} = Clock.range(from, to)

    receipts =
      PaymentReceipt
      |> Ash.Query.filter(
        not is_nil(amount) and inserted_at >= ^start_at and inserted_at < ^end_at
      )
      |> Ash.Query.select([:id, :order_id, :amount, :inserted_at])
      |> Ash.read!(authorize?: false)

    ids = receipts |> Enum.map(& &1.order_id) |> Enum.uniq()

    due_on =
      Order
      |> Ash.Query.filter(id in ^ids and status == :completed)
      |> Ash.Query.select([:id, :payment_due_on])
      |> Ash.read!(actor: actor)
      |> Map.new(&{&1.id, &1.payment_due_on})

    for receipt <- receipts, Map.has_key?(due_on, receipt.order_id) do
      due = Map.fetch!(due_on, receipt.order_id)

      %{
        order_id: receipt.order_id,
        amount: receipt.amount,
        late?: due != nil and Date.after?(local_date(receipt.inserted_at), due)
      }
    end
  end

  @doc """
  Pedidos por hora do dia. Responde "a que horas a loja vende?", que é o
  número que decide escala de gente no balcão.
  """
  def hours(actor, from, to) do
    by_hour =
      actor
      |> orders(from, to, [:status, :total])
      |> Enum.filter(&(&1.status == :completed))
      |> Enum.group_by(&local_hour(&1.inserted_at))

    Enum.map(0..23, fn hour ->
      slot = Map.get(by_hour, hour, [])

      %{hour: hour, orders: length(slot), revenue: sum(slot, & &1.total)}
    end)
  end

  @doc """
  Os dez produtos que mais renderam no período, com peso vendido — o ranking
  que diz o que repor primeiro. É a única categoria que carrega os itens.

  O faturamento daqui é **o mesmo do pedido**: o desconto é rateado pelas
  linhas, na proporção do que cada uma valia, e o arredondamento fica na
  última. Sem isso o ranking somaria o preço de tabela e não fecharia com o
  total do período — e o lucro contaria desconto como se fosse margem.
  """
  def products(actor, from, to, costs?) do
    actor
    |> orders(from, to, [:status, :subtotal, :discount_total, :total], load: [:items])
    |> Enum.filter(&(&1.status == :completed))
    |> Enum.flat_map(&net_items/1)
    |> Enum.group_by(& &1.product_name)
    |> Enum.map(fn {name, items} ->
      base = %{
        name: name,
        grams: sum(items, & &1.grams),
        revenue: sum(items, & &1.total),
        orders: items |> Enum.map(& &1.order_id) |> Enum.uniq() |> length()
      }

      with_costs(base, costs?, fn ->
        %{profit: sum(items, &Decimal.sub(&1.total, &1.total_cost))}
      end)
    end)
    |> Enum.sort_by(& &1.revenue, :desc)
    |> Enum.take(10)
  end

  # Rateia o desconto do pedido pelas linhas, na proporção do peso de cada uma
  # no subtotal (todas as linhas de um pedido saem com o mesmo abatimento: o
  # desconto é do pedido, não de um produto). A sobra do arredondamento vai
  # para a última linha, para a soma fechar exatamente com o total do pedido.
  defp net_items(%{items: []}), do: []

  # Subtotal zero (tudo vendido a preço zero) não tem proporção a ratear.
  # `Decimal` não casa com `== 0` num guard: a conferência é aqui dentro.
  defp net_items(order) do
    if Decimal.eq?(order.subtotal, 0), do: order.items, else: prorate(order)
  end

  defp prorate(order) do
    factor = Decimal.div(order.total, order.subtotal)
    last = length(order.items) - 1

    {items, _left} =
      order.items
      |> Enum.with_index()
      |> Enum.map_reduce(order.total, fn {item, index}, left ->
        total =
          if index == last do
            left
          else
            item.total |> Decimal.mult(factor) |> Decimal.round(2)
          end

        {Map.put(item, :total, total), Decimal.sub(left, total)}
      end)

    items
  end

  @doc "Quanto cada pessoa do balcão registrou no período."
  def team(actor, from, to) do
    actor
    |> orders(from, to, [:status, :total, :user_id], load: [:user])
    |> Enum.filter(&(&1.status == :completed))
    |> Enum.group_by(&name_of(&1.user))
    |> Enum.map(fn {name, sold} ->
      %{name: name, orders: length(sold), revenue: sum(sold, & &1.total)}
    end)
    |> Enum.sort_by(& &1.revenue, :desc)
  end

  @doc """
  Entrega: o que está na rua **agora** e como foi no período — quantos em cada
  estágio, quantos sem entregador, quanto tempo leva do registro à porta do
  cliente, e o mesmo por entregador.

  A fila de agora não depende do recorte de tempo: um pedido de ontem que
  ainda não chegou continua sendo problema hoje.
  """
  def delivery(actor, from, to) do
    orders =
      actor
      |> orders(from, to, [:status, :delivery_status, :delivered_at, :driver_id], load: [:driver])
      |> Enum.filter(&(&1.status == :completed))

    to_deliver = Enum.filter(orders, &(&1.delivery_status != :not_required))
    delivered = Enum.filter(to_deliver, &(&1.delivery_status == :delivered))

    %{
      now: queue(actor),
      summary: %{
        pending: count_by(to_deliver, :pending),
        out_for_delivery: count_by(to_deliver, :out_for_delivery),
        delivered: length(delivered),
        pickup: Enum.count(orders, &(&1.delivery_status == :not_required)),
        # Fila sem dono: é o número que mostra pedido pronto parado no balcão.
        unassigned:
          Enum.count(to_deliver, &(&1.driver_id == nil and &1.delivery_status != :delivered)),
        average_minutes: average_minutes(delivered)
      },
      drivers: drivers(to_deliver)
    }
  end

  # A rua agora: o que já foi vendido e ainda não chegou — separado em parado
  # no balcão e a caminho, cada um com o seu filtro na lista de pedidos — e o
  # que foi confirmado hoje. São contagens no banco — não passam pela lista do
  # período, justamente porque não são do período.
  defp queue(actor) do
    {day_start, day_end} = Clock.today_range()
    queue = Ash.Query.for_read(Order, :to_deliver, %{}, actor: actor)

    %{
      pending: queue |> Ash.Query.filter(delivery_status == :pending) |> Ash.count!(),
      out_for_delivery:
        queue |> Ash.Query.filter(delivery_status == :out_for_delivery) |> Ash.count!(),
      delivered_today:
        Order
        |> Ash.Query.filter(
          status == :completed and delivery_status == :delivered and
            delivered_at >= ^day_start and delivered_at < ^day_end
        )
        |> Ash.count!(actor: actor)
    }
  end

  defp drivers(orders) do
    orders
    |> Enum.filter(&(&1.driver_id != nil))
    |> Enum.group_by(&name_of(&1.driver))
    |> Enum.map(fn {name, assigned} ->
      delivered = Enum.filter(assigned, &(&1.delivery_status == :delivered))

      %{
        name: name,
        assigned: length(assigned),
        delivered: length(delivered),
        on_the_way: count_by(assigned, :out_for_delivery),
        average_minutes: average_minutes(delivered)
      }
    end)
    |> Enum.sort_by(& &1.delivered, :desc)
  end

  @doc """
  Estoque **agora** — é a única categoria que não olha o período: saldo é do
  momento em que se pergunta, não do intervalo escolhido.
  """
  def stock(actor, costs?) do
    products =
      Product
      |> Ash.Query.filter(active == true)
      |> Ash.Query.load(:stock_cost_value)
      |> Ash.Query.sort(name: :asc)
      |> Ash.read!(actor: actor)

    low = Enum.filter(products, &(not Decimal.gt?(&1.stock_grams, &1.min_stock_grams)))

    base = %{
      active: length(products),
      low: length(low),
      low_products:
        low
        |> Enum.take(5)
        |> Enum.map(&%{id: &1.id, name: &1.name, stock_grams: number(&1.stock_grams)})
    }

    with_costs(base, costs?, fn ->
      %{
        value: sum(products, &(&1.stock_cost_value || Decimal.new(0))),
        # Os cinco produtos com mais dinheiro parado: é neles que uma compra
        # errada dói.
        top_value:
          products
          |> Enum.map(&%{name: &1.name, value: number(&1.stock_cost_value || Decimal.new(0))})
          |> Enum.sort_by(& &1.value, :desc)
          |> Enum.take(5)
      }
    end)
  end

  @doc """
  Os últimos pedidos do período — a única seção que devolve registros, e não
  contas: quem chama serializa (`Web.Serializers.order/2`, que é onde custo e
  lucro param para quem não é do grupo do estoque).

  Oito é o que caberia numa rolada de polegar; para a lista inteira a tela
  manda para `/pedidos` com o mesmo recorte.
  """
  def recent(actor, from, to) do
    {start_at, end_at} = Clock.range(from, to)

    Order
    |> Ash.Query.filter(inserted_at >= ^start_at and inserted_at < ^end_at)
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.Query.limit(8)
    |> Ash.Query.load([:user, :driver, :items_count])
    |> Ash.read!(actor: actor)
  end

  @doc """
  Os pedidos do período que têm ponto no mapa.

  É a única categoria que devolve o pedido inteiro em vez de números: o mapa
  não resume nada: cada ponto é um pedido, e o balão precisa dizer de quem é,
  quanto foi e em que pé está a entrega. Vem serializado por quem chama, com a
  mesma régua de custo das outras telas.

  Só entra pedido com coordenada — endereço escrito à mão e não encontrado no
  mapa não vira ponto, e pedido de retirada no balcão não tem endereço nenhum.
  O teto de #{@map_limit} é do desenho da tela, não do banco: mais pontos que
  isso viram uma mancha, e o período menor é a resposta certa.
  """
  def map(actor, from, to) do
    {start_at, end_at} = Clock.range(from, to)

    Order
    |> Ash.Query.filter(inserted_at >= ^start_at and inserted_at < ^end_at)
    |> Ash.Query.filter(not is_nil(delivery_lat) and not is_nil(delivery_lon))
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.Query.limit(@map_limit)
    |> Ash.Query.load([:user, :driver])
    |> Ash.read!(actor: actor)
  end

  # `select` em vez de trazer a linha inteira: o painel lê muitos pedidos e
  # nenhum deles precisa de observação, endereço ou coordenada.
  defp orders(actor, from, to, fields, opts \\ []) do
    {start_at, end_at} = Clock.range(from, to)

    Order
    |> Ash.Query.filter(inserted_at >= ^start_at and inserted_at < ^end_at)
    |> Ash.Query.select([:id, :inserted_at | fields])
    |> Ash.Query.load(Keyword.get(opts, :load, []))
    |> Ash.read!(actor: actor)
  end

  defp with_costs(base, false, _fun), do: base
  defp with_costs(base, true, fun), do: Map.merge(base, fun.())

  defp profit_of(order), do: Decimal.sub(order.total, order.cost_total)

  defp count_by(orders, status), do: Enum.count(orders, &(&1.delivery_status == status))

  # Média em minutos do registro até a entrega. `nil` quando ainda não houve
  # entrega nenhuma — a tela mostra um traço em vez de "0 min", que mentiria.
  defp average_minutes([]), do: nil

  defp average_minutes(orders) do
    minutes =
      Enum.map(orders, fn order ->
        DateTime.diff(order.delivered_at, order.inserted_at, :minute)
      end)

    round(Enum.sum(minutes) / length(minutes))
  end

  defp sum(records, fun) do
    records
    |> Enum.reduce(Decimal.new(0), &Decimal.add(fun.(&1), &2))
    |> number()
  end

  defp number(%Decimal{} = decimal), do: Decimal.to_float(decimal)

  defp name_of(%{name: name}), do: name
  defp name_of(_other), do: "—"

  defp local_date(datetime), do: datetime |> shift() |> DateTime.to_date()
  defp local_hour(datetime), do: datetime |> shift() |> Map.fetch!(:hour)

  # O gráfico é do dia da loja: uma venda das 21h em São Paulo não pode
  # aparecer no dia seguinte só porque o banco guarda UTC.
  defp shift(datetime), do: DateTime.shift_zone!(datetime, Clock.timezone())
end
