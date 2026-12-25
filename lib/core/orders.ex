defmodule Core.Orders do
  @moduledoc """
  Pedidos registrados pelos funcionários.

  Um pedido é uma **venda**: ao ser registrado, ele já dá baixa no lote
  escolhido de cada item (e o cancelamento devolve ao mesmo lote). Preço e
  nome do produto, nome e custo do lote ficam gravados no item — mudar o
  preço do produto depois não reescreve o histórico, e o lucro do pedido
  continua sendo o daquele dia.

  O desconto é um só, no pedido inteiro, em porcentagem ou em reais.

  A venda pode ser **à vista** (paga no balcão) ou **a prazo**: nasce com o
  dia combinado (`payment_due_on`) e fica em aberto até os comprovantes de
  pagamento cobrirem o que falta. A prazo, o pagamento se divide: uma
  entrada paga na hora (`down_payment`), as parcelas que cada comprovante
  traz (`amount_received`) e o que ainda falta (`balance_due/1`). Ver
  `overdue?/2`.
  """
  use Ash.Domain, otp_app: :h_stock

  require Ash.Query

  resources do
    resource Core.Orders.Order do
      define :list_orders, action: :read
      define :get_order, action: :read, get_by: [:id]
      define :list_to_deliver, action: :to_deliver
      define :list_for_driver, action: :for_driver, args: [:driver_id]
      define :register_order, action: :register
      define :cancel_order, action: :cancel
      define :assign_driver, action: :assign_driver, args: [:driver_id]
      define :mark_out_for_delivery, action: :mark_out_for_delivery
      define :mark_delivered, action: :mark_delivered
      define :reopen_delivery, action: :reopen_delivery
      define :edit_order, action: :edit
      define :finalize_order, action: :finalize
    end

    resource Core.Orders.OrderItem

    resource Core.Orders.PaymentReceipt do
      define :attach_receipt, action: :attach
      define :remove_receipt, action: :remove
    end

    resource Core.Orders.Customer do
      define :list_customers, action: :read
      define :get_customer, action: :read, get_by: [:id]
      define :create_customer, action: :create
      define :update_customer, action: :update
    end
  end

  @doc """
  Código curto e legível do pedido, para o funcionário citar no balcão.

  Deriva do id (não é uma coluna): o mesmo pedido sempre gera o mesmo código.
  """
  @spec code(Core.Orders.Order.t() | String.t()) :: String.t()
  def code(%{id: id}), do: code(id)

  def code(id) when is_binary(id) do
    id
    |> String.replace("-", "")
    |> String.slice(0, 6)
    |> String.upcase()
  end

  @doc """
  Venda a prazo que passou do dia combinado sem ser paga.

  O "hoje" é o da loja (`Core.Clock`): uma conta que vence hoje não está
  vencida às 22h de São Paulo só porque em UTC já é amanhã. Pedido cancelado
  não deve nada, e por isso nunca está vencido.
  """
  @spec overdue?(Core.Orders.Order.t(), Date.t()) :: boolean()
  def overdue?(order, today \\ Core.Clock.today())

  def overdue?(%{status: :completed, payment_due_on: %Date{} = due, paid_at: nil}, today),
    do: Date.before?(due, today)

  def overdue?(_order, _today), do: false

  @doc """
  O que ainda falta receber: o total menos a entrada paga na venda e menos o
  que entrou depois, pelos comprovantes (`amount_received`).

  É este o valor "a receber" de uma venda a prazo. Na venda à vista a entrada
  é zero e o restante é o total, mas lá não há o que receber: quem pergunta
  "quanto falta?" olha antes se há `payment_due_on`.
  """
  @spec balance_due(Core.Orders.Order.t()) :: Decimal.t()
  def balance_due(%{amount_received: received} = order),
    do: Decimal.sub(financed(order), received)

  @doc """
  O que a venda a prazo deixou para depois, no dia da venda: o total menos a
  entrada. Não muda com os pagamentos — é a medida de quanto se vendeu a
  prazo; o que ainda falta é `balance_due/1`.
  """
  @spec financed(Core.Orders.Order.t()) :: Decimal.t()
  def financed(%{total: total, down_payment: down}), do: Decimal.sub(total, down || 0)

  @doc "A forma de pagamento como se fala no balcão."
  @spec payment_method_label(atom() | nil) :: String.t() | nil
  def payment_method_label(:cash), do: "dinheiro"
  def payment_method_label(:pix), do: "Pix"
  def payment_method_label(:card), do: "cartão"
  def payment_method_label(:transfer), do: "transferência"
  def payment_method_label(nil), do: nil

  @doc """
  O comprovante com o arquivo, para servir de volta.

  O conteúdo fica fora das leituras normais (`select_by_default? false`);
  aqui ele é pedido. O comprovante precisa ser do pedido informado — o id de
  outro pedido na URL não abre nada.
  """
  @spec receipt_file(String.t(), String.t(), keyword()) ::
          {:ok, Core.Orders.PaymentReceipt.t()} | :error
  def receipt_file(order_id, receipt_id, opts) do
    Core.Orders.PaymentReceipt
    |> Ash.Query.filter(id == ^receipt_id and order_id == ^order_id)
    |> Ash.Query.ensure_selected([:content])
    |> Ash.read_one(opts)
    |> case do
      {:ok, %{} = receipt} -> {:ok, receipt}
      _not_found_or_forbidden -> :error
    end
  end

  @doc """
  Quanto cada cliente deve: as vendas a prazo em aberto (completas, sem
  quitação), somadas por `customer_id`. O vencido é a parte delas que passou
  do dia (`overdue?/2`); `next_due_on` é o vencimento mais próximo.

  Lê com o `actor`, então cada um vê a dívida dos pedidos que alcança — o
  funcionário comum, só a das vendas dele. Cliente sem nada em aberto não
  aparece no mapa.
  """
  @spec customer_balances(Ash.Resource.record() | nil, Date.t()) :: %{
          optional(String.t()) => %{
            open_orders: non_neg_integer(),
            owed: Decimal.t(),
            overdue_orders: non_neg_integer(),
            overdue: Decimal.t(),
            next_due_on: Date.t()
          }
        }
  def customer_balances(actor, today \\ Core.Clock.today()) do
    Core.Orders.Order
    |> Ash.Query.filter(
      status == :completed and not is_nil(customer_id) and not is_nil(payment_due_on) and
        is_nil(paid_at)
    )
    |> Ash.Query.select([
      :customer_id,
      :status,
      :payment_due_on,
      :paid_at,
      :total,
      :down_payment,
      :amount_received
    ])
    |> Ash.read!(actor: actor)
    |> Enum.group_by(& &1.customer_id)
    |> Map.new(fn {customer_id, orders} ->
      overdue = Enum.filter(orders, &overdue?(&1, today))

      {customer_id,
       %{
         open_orders: length(orders),
         owed: sum_balance(orders),
         overdue_orders: length(overdue),
         overdue: sum_balance(overdue),
         next_due_on: orders |> Enum.map(& &1.payment_due_on) |> Enum.min(Date)
       }}
    end)
  end

  @doc "A soma do que falta receber (`balance_due/1`) de uma lista de pedidos."
  @spec sum_balance([Core.Orders.Order.t()]) :: Decimal.t()
  def sum_balance(orders),
    do: orders |> Enum.map(&balance_due/1) |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
end
