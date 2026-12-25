defmodule Web.Serializers do
  @moduledoc """
  Converte structs do domínio em mapas prontos para virar props.

  Duas razões para existir: `Decimal` não é serializável em JSON, e o front
  não deve receber campo nenhum que não vá usar. As chaves saem em
  snake_case — o Inertia cameliza sozinho (`camelize_props: true`).

  **Custo e lucro só saem com `costs: true`**, que os controllers passam
  quando quem está olhando gerencia estoque. O funcionário comum precisa dos
  lotes para escolher de qual vende, mas não do quanto a loja pagou por eles —
  e o jeito de garantir isso é o campo não sair daqui.
  """

  alias Core.Accounts.Permissions
  alias Core.Orders

  def product(product, opts \\ [])
  def product(nil, _opts), do: nil

  def product(product, opts) do
    base = %{
      id: product.id,
      name: product.name,
      unit: product.unit,
      price_per_gram: number(product.price_per_gram),
      price_per_kg: number(Decimal.mult(product.price_per_gram, 1000)),
      stock_grams: number(product.stock_grams),
      min_stock_grams: number(product.min_stock_grams),
      low_stock: not Decimal.gt?(product.stock_grams, product.min_stock_grams),
      active: product.active
    }

    # O valor de custo (mínimo de venda) sai para o grupo do estoque e para
    # quem monta pedido (`min_price: true`): "pelo custo" e o piso do
    # desconto são de todo mundo que vende, e a tela precisa do número para
    # mostrar o total certo. O valor em estoque só existe quando o controller
    # carregou o agregado; a chave não sai à toa para não virar `null` na tela.
    base =
      if costs?(opts) or Keyword.get(opts, :min_price, false),
        do: Map.put(base, :min_price_per_gram, number(product.min_price_per_gram)),
        else: base

    base =
      case costs?(opts) and loaded_value(product, :stock_cost_value, nil) do
        %Decimal{} = value -> Map.put(base, :stock_cost_value, number(value))
        _ -> base
      end

    # Custo da compra contra o que já se pagou por ela: dinheiro pago a
    # fornecedor é do admin (`payments: true`), como a policy do pagamento.
    # Produto sem lote ou sem pagamento soma zero, não `null`.
    if Keyword.get(opts, :payments, false) do
      Map.merge(base, %{
        purchased_cost: number(loaded_value(product, :purchased_cost, Decimal.new(0))),
        paid_total: number(loaded_value(product, :paid_total, Decimal.new(0)))
      })
    else
      base
    end
  end

  @doc """
  Lote de estoque. Sem `costs: true` sai só o que a venda precisa: nome e
  quanto ainda há.
  """
  def batch(batch, opts \\ [])
  def batch(nil, _opts), do: nil

  def batch(batch, opts) do
    base = %{
      id: batch.id,
      label: batch.label,
      remaining_grams: number(batch.remaining_grams),
      initial_grams: number(batch.initial_grams),
      depleted: not Decimal.positive?(batch.remaining_grams),
      inserted_at: batch.inserted_at,
      user_name: loaded_name(batch, :user)
    }

    if costs?(opts) do
      Map.merge(base, %{
        cost_per_gram: number(batch.cost_per_gram),
        cost_per_kg: number(Decimal.mult(batch.cost_per_gram, 1000)),
        remaining_cost: number(Decimal.mult(batch.remaining_grams, batch.cost_per_gram)),
        total_cost: number(Decimal.mult(batch.initial_grams, batch.cost_per_gram))
      })
    else
      base
    end
  end

  @doc """
  Movimentação do histórico. Só quem gerencia estoque lê `StockMovement`
  (é policy do recurso), então o custo sai sempre.
  """
  def movement(movement) do
    %{
      id: movement.id,
      kind: movement.kind,
      grams: number(movement.grams),
      balance_after: number(movement.balance_after),
      batch_balance_after: number(movement.batch_balance_after),
      cost_per_gram: number(movement.cost_per_gram),
      total_cost: number(movement.total_cost),
      batch_id: movement.batch_id,
      batch_label: loaded_label(movement, :batch),
      reason: movement.reason,
      inserted_at: movement.inserted_at,
      user_name: loaded_name(movement, :user),
      # A venda que gerou esta linha. O código sai do próprio id (é derivado),
      # então mostrar de qual pedido saiu a mercadoria não custa uma consulta.
      order_id: movement.order_id,
      order_code: movement.order_id && Orders.code(movement.order_id)
    }
  end

  @doc """
  Pagamento feito por um produto. Só o admin lê `ProductPayment` (é policy
  do recurso), então não há campo a esconder.
  """
  def product_payment(payment) do
    %{
      id: payment.id,
      amount: number(payment.amount),
      paid_on: payment.paid_on,
      note: payment.note,
      inserted_at: payment.inserted_at,
      user_name: loaded_name(payment, :user)
    }
  end

  def order(order, opts \\ []) do
    base = %{
      id: order.id,
      code: Orders.code(order),
      customer_id: order.customer_id,
      customer_name: order.customer_name,
      status: order.status,
      subtotal: number(order.subtotal),
      discount_type: order.discount_type,
      discount_value: number(order.discount_value),
      discount_total: number(order.discount_total),
      total: number(order.total),
      inserted_at: order.inserted_at,
      cancelled_at: order.cancelled_at,
      delivery_status: order.delivery_status,
      delivery_address: order.delivery_address,
      delivery_lat: number(order.delivery_lat),
      delivery_lon: number(order.delivery_lon),
      driver_id: order.driver_id,
      driver_name: loaded_name(order, :driver),
      assigned_at: order.assigned_at,
      out_for_delivery_at: order.out_for_delivery_at,
      delivered_at: order.delivered_at,
      user_name: loaded_name(order, :user),
      # Venda a prazo: vencimento e baixa. "Vencido" sai daqui, e não da
      # tela, porque o "hoje" que conta é o da loja, não o do aparelho.
      payment_due_on: order.payment_due_on,
      paid_at: order.paid_at,
      payment_overdue: Orders.overdue?(order),
      # Entrada paga na venda, parcelas recebidas por comprovante e o que
      # ainda falta. O restante sai pronto: é dinheiro, e dinheiro se calcula
      # no servidor.
      down_payment: number(order.down_payment),
      amount_received: number(order.amount_received),
      balance_due: number(Orders.balance_due(order)),
      payment_method: order.payment_method,
      # Finalizado: o gestor conferiu o comprovante e fechou.
      finalized_at: order.finalized_at,
      finalized_by_name: loaded_name(order, :finalized_by)
    }

    base
    # Quem editou é do administrador, como o log de onde vem o histórico: o
    # campo não sai do servidor para mais ninguém.
    |> then(fn base ->
      if Keyword.get(opts, :edits, false) do
        Map.merge(base, %{
          edited_at: order.edited_at,
          edited_by_name: loaded_name(order, :edited_by)
        })
      else
        base
      end
    end)
    |> then(fn base ->
      if costs?(opts) do
        Map.merge(base, %{
          cost_total: number(order.cost_total),
          profit: number(Decimal.sub(order.total, order.cost_total))
        })
      else
        base
      end
    end)
    |> then(fn base ->
      if Keyword.get(opts, :with_items, false) do
        Map.merge(base, %{
          note: order.note,
          items: Enum.map(order.items, &order_item(&1, opts))
        })
      else
        Map.put(base, :items_count, loaded_value(order, :items_count, 0))
      end
    end)
    # Comprovantes são de quem gerencia pedidos: para os outros o campo não sai.
    |> then(fn base ->
      if Keyword.get(opts, :receipts, false) do
        Map.put(base, :receipts, Enum.map(order.receipts, &receipt/1))
      else
        base
      end
    end)
    # O link de acompanhamento é para o balcão mandar ao cliente; o
    # entregador não manda link a ninguém.
    |> then(fn base ->
      if Keyword.get(opts, :tracking, false) do
        Map.put(base, :tracking_path, Core.Tracking.path(order))
      else
        base
      end
    end)
  end

  @doc """
  O acompanhamento público (`Core.Tracking.public_view/1`), já com as chaves
  como o front lê: o mesmo mapa sai como prop da página e pelo
  `Web.TrackingChannel`, que não camelíza sozinho.
  """
  def tracking(view) do
    %{
      code: view.code,
      stage: view.stage,
      driverName: view.driver_name,
      destination: view.destination,
      outForDeliveryAt: view.out_for_delivery_at,
      deliveredAt: view.delivered_at,
      position: view.position && tracking_position(view.position)
    }
  end

  def tracking_position(position) do
    %{
      lat: position.lat,
      lon: position.lon,
      accuracy: position.accuracy,
      heading: position.heading,
      at: position.at
    }
  end

  def receipt(receipt) do
    %{
      id: receipt.id,
      filename: receipt.filename,
      content_type: receipt.content_type,
      size: receipt.size,
      amount: receipt.amount && number(receipt.amount),
      user_name: loaded_name(receipt, :user),
      inserted_at: receipt.inserted_at
    }
  end

  def order_item(item, opts \\ []) do
    base = %{
      id: item.id,
      product_id: item.product_id,
      product_name: item.product_name,
      grams: number(item.grams),
      price_per_gram: number(item.price_per_gram),
      total: number(item.total),
      batch_id: item.batch_id,
      batch_label: item.batch_label,
      # Pelo custo: o preço cobrado já é o custo do lote. Sai para todos —
      # é o preço daquela venda, como qualquer outro.
      at_cost: item.at_cost
    }

    if costs?(opts) do
      Map.merge(base, %{
        cost_per_gram: number(item.cost_per_gram),
        total_cost: number(item.total_cost),
        profit: number(Decimal.sub(item.total, item.total_cost))
      })
    else
      base
    end
  end

  def user(nil), do: nil

  def user(user) do
    %{
      id: user.id,
      name: user.name,
      nickname: to_string(user.nickname),
      role: user.role,
      can_manage_stock: user.can_manage_stock,
      manages_stock: user.role == :admin or user.can_manage_stock,
      can_manage_orders: user.can_manage_orders,
      manages_orders: user.role == :admin or user.can_manage_orders,
      # Ver é uma régua, agir é outra: o visualizador enxerga como o admin
      # (`sees_*`) e não age (`manages_*` falsos, `read_only`). A tela esconde
      # as ações por `read_only`; quem recusa de verdade são as policies.
      read_only: user.role == :viewer,
      # O visualizador que vende: a única ação que a tela oferece a ele.
      # `registers_orders` é o efetivo (quem abre a tela de venda); a flag sai
      # crua para o formulário de permissões.
      can_register_orders: user.can_register_orders,
      registers_orders: Web.ControllerHelpers.registers_orders?(user),
      sees_stock: user.role in [:admin, :viewer] or user.can_manage_stock,
      sees_orders: user.role in [:admin, :viewer] or user.can_manage_orders,
      # `can_view_dashboard`/`dashboard_sections` saem crus, como estão
      # guardados: é deles que o formulário de permissões parte. `views_dashboard`
      # é o efetivo (o admin entra sem chave), e é o que a navegação checa para
      # mostrar ou não o item do painel.
      can_view_dashboard: user.can_view_dashboard,
      views_dashboard: Permissions.views_dashboard?(user),
      dashboard_sections: user.dashboard_sections,
      active: user.active,
      two_factor: user.totp_confirmed_at != nil,
      inserted_at: user.inserted_at
    }
  end

  @doc """
  Entregador na hora de escolher para quem mandar o pedido. Só nome e login —
  a tela não precisa (nem deve) receber o resto do cadastro da pessoa.
  """
  def driver(user) do
    %{id: user.id, name: user.name, nickname: to_string(user.nickname)}
  end

  @doc """
  Cliente. `balance` é o que `Core.Orders.customer_balances/2` devolveu para
  ele (nil: nada em aberto) — e é calculado com o ator, então cada um vê a
  dívida dos pedidos que alcança.
  """
  def customer(customer, balance \\ nil) do
    %{
      id: customer.id,
      name: customer.name,
      phone: customer.phone,
      note: customer.note,
      open_orders: if(balance, do: balance.open_orders, else: 0),
      owed: number(if(balance, do: balance.owed, else: Decimal.new(0))),
      overdue_orders: if(balance, do: balance.overdue_orders, else: 0),
      overdue: number(if(balance, do: balance.overdue, else: Decimal.new(0))),
      next_due_on: balance && Date.to_iso8601(balance.next_due_on)
    }
  end

  defp costs?(opts), do: Keyword.get(opts, :costs, false)

  # Decimal -> float. As casas decimais que importam (2 para dinheiro) já
  # foram arredondadas no domínio; aqui é só transporte.
  @doc """
  Uma linha do log de auditoria.

  O nome de quem agiu sai do campo **congelado** (`user_name`), não do usuário
  relacionado: o log tem de continuar dizendo quem fez a ação mesmo depois de
  a pessoa mudar de nome ou ser desativada. O `user_id` acompanha só para a
  tela filtrar por pessoa.
  """
  def audit_entry(entry) do
    %{
      id: entry.id,
      action: entry.action,
      subject_type: entry.subject_type,
      subject_id: entry.subject_id,
      subject_label: entry.subject_label,
      summary: entry.summary,
      details: entry.details,
      user_id: entry.user_id,
      user_name: entry.user_name,
      inserted_at: entry.inserted_at
    }
  end

  defp number(nil), do: nil
  defp number(%Decimal{} = decimal), do: Decimal.to_float(decimal)
  defp number(value), do: value

  defp loaded_name(record, key) do
    case Map.get(record, key) do
      %{name: name} -> name
      _ -> nil
    end
  end

  defp loaded_label(record, key) do
    case Map.get(record, key) do
      %{label: label} -> label
      _ -> nil
    end
  end

  defp loaded_value(record, key, default) do
    case Map.get(record, key) do
      %Ash.NotLoaded{} -> default
      nil -> default
      value -> value
    end
  end
end
