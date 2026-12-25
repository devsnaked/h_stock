defmodule Core.Orders.Changes.BuildOrder do
  @moduledoc """
  Monta o pedido a partir dos itens pedidos e dá baixa no estoque.

  O cliente manda apenas `%{product_id, batch_id, grams}` — e, quem gerencia o
  estoque, o preço da linha (`price_per_gram`) ou `at_cost`. Custo, subtotal,
  desconto e total saem daqui. Nada de confiar em valor calculado no
  navegador.

  **O preço da linha é do produto, numa faixa**: do valor de custo
  (`min_price_per_gram`) ao preço de venda (`price_per_gram`, o máximo).
  Sem preço pedido, é o máximo — é o que o balcão cobra. Preço pedido fora da
  faixa recusa o pedido inteiro. `at_cost` é o atalho para o mínimo. Quem pode
  pedir preço é a policy do pedido (`Core.Orders.Checks.SetsPrice`).

  Cada item diz de qual **lote** sai a mercadoria, porque é o custo daquele
  lote que entra no lucro da venda. Vender 300g do lote barato e 200g do caro
  são duas linhas no pedido, de propósito: elas custaram coisas diferentes.

  Produtos e lotes são lidos de dentro da transação da criação
  (`Core.Changes.InTransaction`, que a abre porque o AshSqlite não abre): duas
  vendas simultâneas do mesmo lote entram em fila, em vez de as duas verem o
  mesmo saldo e estourarem o estoque. Quem as põe em fila é o SQLite, que tem
  um escritor só — a transação nasce em modo `:immediate` e já segura o lock
  de escrita. Não há travamento por linha porque não há o que dividir.
  """
  use Ash.Resource.Change

  require Ash.Query

  alias Core.Inventory
  alias Core.Inventory.Batch
  alias Core.Inventory.Product

  @impl true
  def change(changeset, _opts, context) do
    changeset
    |> Core.Changes.InTransaction.wrap()
    |> Ash.Changeset.before_action(&build(&1, context))
    |> Ash.Changeset.after_action(&take_from_stock(&1, &2, context))
  end

  defp build(changeset, _context) do
    requested = Ash.Changeset.get_argument(changeset, :items)

    with {:ok, requested} <- normalize(requested),
         {:ok, products} <- load_products(requested),
         {:ok, batches} <- load_batches(requested),
         {:ok, items} <- build_items(requested, products, batches) do
      subtotal = items |> Enum.map(& &1.total) |> sum()
      cost_total = items |> Enum.map(& &1.total_cost) |> sum()

      discount =
        discount_total(
          subtotal,
          Ash.Changeset.get_attribute(changeset, :discount_type),
          Ash.Changeset.get_attribute(changeset, :discount_value)
        )

      case check_discount_floor(items, products, subtotal, discount) do
        :ok ->
          changeset
          |> Ash.Changeset.force_change_attribute(:subtotal, subtotal)
          |> Ash.Changeset.force_change_attribute(:discount_total, discount)
          |> Ash.Changeset.force_change_attribute(:total, Decimal.sub(subtotal, discount))
          |> Ash.Changeset.force_change_attribute(:cost_total, cost_total)
          |> Ash.Changeset.manage_relationship(:items, items, type: :create)

        {:error, message} ->
          Ash.Changeset.add_error(changeset, field: :discount_value, message: message)
      end
    else
      {:error, message} ->
        Ash.Changeset.add_error(changeset, field: :items, message: message)
    end
  end

  @doc """
  O desconto do pedido não leva o total abaixo do mínimo: a soma, linha a
  linha, do valor de custo do produto × o peso. Linha de produto sem valor de
  custo cadastrado (de antes da faixa) não entra no piso. A edição dos itens
  confere pela mesma régua, com o desconto que o pedido já tinha.
  """
  def check_discount_floor(lines, products, subtotal, discount) do
    floor =
      lines
      |> Enum.map(fn line ->
        case products[line.product_id] do
          %{min_price_per_gram: %Decimal{} = minimum} -> money(Decimal.mult(line.grams, minimum))
          _without_minimum -> Decimal.new(0)
        end
      end)
      |> sum()

    if Decimal.lt?(Decimal.sub(subtotal, discount), floor) do
      allowed = Decimal.max(Decimal.sub(subtotal, floor), 0)

      {:error,
       "o desconto passa do valor de custo dos produtos: até #{Core.Audit.money(allowed)}"}
    else
      :ok
    end
  end

  # Aceita chaves string (vindas do JSON) ou atom (chamadas internas/testes).
  defp normalize(items) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      product_id = item[:product_id] || item["product_id"]
      batch_id = item[:batch_id] || item["batch_id"]
      grams = item[:grams] || item["grams"]
      price = item[:price_per_gram] || item["price_per_gram"]

      case {product_id, batch_id, to_decimal(grams), optional_decimal(price)} do
        {nil, _, _, _} ->
          {:halt, {:error, "item sem produto"}}

        {_, nil, _, _} ->
          {:halt, {:error, "escolha de qual lote sai cada item"}}

        {_, _, :error, _} ->
          {:halt, {:error, "peso inválido"}}

        {_, _, _, :error} ->
          {:halt, {:error, "preço inválido"}}

        {product_id, batch_id, {:ok, grams}, {:ok, price}} ->
          if Decimal.positive?(grams) do
            entry = %{
              product_id: product_id,
              batch_id: batch_id,
              grams: grams,
              at_cost: at_cost?(item),
              price: price
            }

            {:cont, {:ok, [entry | acc]}}
          else
            {:halt, {:error, "o peso precisa ser maior que zero"}}
          end
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      error -> error
    end
  end

  @doc "Se a entrada pede a linha pelo custo (`at_cost`, atom ou string)."
  def at_cost?(item), do: (item[:at_cost] || item["at_cost"]) in [true, "true"]

  @doc "Se a entrada pede um preço próprio para a linha (`price_per_gram`)."
  def priced?(item), do: (item[:price_per_gram] || item["price_per_gram"]) not in [nil, ""]

  @doc """
  O preço por grama de uma linha nova: o máximo do produto sem pedido; o
  mínimo (valor de custo) com `at_cost`; o pedido, se estiver na faixa.
  """
  def price_for(product, true, _requested) do
    case product.min_price_per_gram do
      nil -> {:error, "#{product.name} não tem valor de custo cadastrado"}
      minimum -> {:ok, minimum}
    end
  end

  def price_for(product, false, nil), do: {:ok, product.price_per_gram}

  def price_for(product, false, requested) do
    # Produto sem valor de custo (cadastrado antes da faixa) não tem faixa:
    # vende pelo preço.
    minimum = product.min_price_per_gram || product.price_per_gram

    if Decimal.compare(requested, minimum) != :lt and
         Decimal.compare(requested, product.price_per_gram) != :gt do
      {:ok, requested}
    else
      {:error,
       "o preço de #{product.name} tem de ficar entre #{price_label(product, minimum)} e #{price_label(product, product.price_per_gram)}"}
    end
  end

  defp price_label(%{unit: :kg}, price_per_gram),
    do: "#{Core.Audit.money(Decimal.mult(price_per_gram, 1000))}/kg"

  defp price_label(_product, price_per_gram),
    do:
      "R$ #{price_per_gram |> Decimal.normalize() |> Decimal.to_string(:normal) |> String.replace(".", ",")}/g"

  defp load_products(requested) do
    ids = requested |> Enum.map(& &1.product_id) |> Enum.uniq()

    products =
      Product
      |> Ash.Query.filter(id in ^ids)
      |> Ash.read!(authorize?: false)
      |> Map.new(&{&1.id, &1})

    if map_size(products) == length(ids) do
      {:ok, products}
    else
      {:error, "produto não encontrado"}
    end
  end

  defp load_batches(requested) do
    ids = requested |> Enum.map(& &1.batch_id) |> Enum.uniq()

    batches =
      Batch
      |> Ash.Query.filter(id in ^ids)
      |> Ash.read!(authorize?: false)
      |> Map.new(&{&1.id, &1})

    if map_size(batches) == length(ids) do
      {:ok, batches}
    else
      {:error, "lote não encontrado"}
    end
  end

  defp build_items(requested, products, batches) do
    # O mesmo lote pedido duas vezes vira uma linha só — a não ser que o
    # preço seja outro (pelo custo, ou escolhido): aí a linha também é. Lotes
    # diferentes do mesmo produto continuam separados: custaram preços
    # diferentes.
    groups =
      Enum.group_by(
        requested,
        &{&1.product_id, &1.batch_id, &1.at_cost, &1.price && Decimal.normalize(&1.price)},
        & &1.grams
      )

    with :ok <- check_stock(requested, batches, products) do
      groups
      |> Enum.reduce_while({:ok, []}, fn {{product_id, batch_id, at_cost, requested_price},
                                          weights},
                                         {:ok, acc} ->
        product = Map.fetch!(products, product_id)
        batch = Map.fetch!(batches, batch_id)

        cond do
          not product.active ->
            {:halt, {:error, "#{product.name} não está mais à venda"}}

          batch.product_id != product.id ->
            {:halt, {:error, "o lote #{batch.label} não é de #{product.name}"}}

          true ->
            case price_for(product, at_cost, requested_price) do
              {:ok, price} ->
                {:cont, {:ok, [line(product, batch, sum(weights), at_cost, price) | acc]}}

              {:error, message} ->
                {:halt, {:error, message}}
            end
        end
      end)
      |> case do
        {:ok, items} -> {:ok, Enum.reverse(items)}
        error -> error
      end
    end
  end

  # O saldo é do lote, não da linha: pelo custo e pelo preço saem da mesma
  # prateleira.
  defp check_stock(requested, batches, products) do
    requested
    |> Enum.group_by(& &1.batch_id, & &1.grams)
    |> Enum.find_value(:ok, fn {batch_id, weights} ->
      batch = Map.fetch!(batches, batch_id)
      grams = sum(weights)

      if Decimal.compare(grams, batch.remaining_grams) == :gt do
        name = with %{name: name} <- Map.get(products, batch.product_id), do: name

        {:error,
         "estoque insuficiente de #{name || "produto"} no lote #{batch.label}: há #{batch.remaining_grams}g"}
      end
    end)
  end

  @doc """
  Uma linha nova do pedido, com o custo do lote **de agora** congelado nela e
  o preço já resolvido (`price_for/3`). A edição do pedido usa a mesma, para
  item incluído depois.
  """
  def line(product, batch, grams, at_cost, price) do
    %{
      product_id: product.id,
      product_name: product.name,
      grams: grams,
      price_per_gram: price,
      # O preço de venda do dia: é contra ele que o painel mede quanto se
      # deixou de faturar escolhendo preço menor.
      list_price_per_gram: product.price_per_gram,
      at_cost: at_cost,
      total: money(Decimal.mult(grams, price)),
      batch_id: batch.id,
      batch_label: batch.label,
      cost_per_gram: batch.cost_per_gram,
      total_cost: money(Decimal.mult(grams, batch.cost_per_gram))
    }
  end

  @doc """
  O desconto em reais sobre um subtotal. Porcentagem é refeita sobre o
  subtotal; valor fixo nunca passa dele. A edição dos itens recalcula por
  aqui, com o desconto que o pedido já tinha.
  """
  def discount_total(subtotal, :percent, value) do
    subtotal
    |> Decimal.mult(value)
    |> Decimal.div(100)
    |> money()
    |> Decimal.min(subtotal)
  end

  def discount_total(subtotal, :amount, value), do: value |> money() |> Decimal.min(subtotal)
  def discount_total(_subtotal, _type, _value), do: Decimal.new(0)

  defp take_from_stock(_changeset, order, context) do
    order = Ash.load!(order, :items, authorize?: false)

    Enum.reduce_while(order.items, {:ok, order}, fn item, _acc ->
      product = Ash.get!(Product, item.product_id, authorize?: false)

      product
      |> Inventory.remove_stock(
        item.grams,
        item.batch_id,
        %{reason: "Pedido #{Core.Orders.code(order)}", order_id: order.id},
        actor: context.actor,
        authorize?: false
      )
      |> case do
        {:ok, _product} -> {:cont, {:ok, order}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp to_decimal(%Decimal{} = value), do: {:ok, value}
  defp to_decimal(value) when is_integer(value), do: {:ok, Decimal.new(value)}
  defp to_decimal(value) when is_float(value), do: {:ok, Decimal.from_float(value)}

  defp to_decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> {:ok, decimal}
      _ -> :error
    end
  end

  defp to_decimal(_value), do: :error

  defp optional_decimal(value) when value in [nil, ""], do: {:ok, nil}
  defp optional_decimal(value), do: to_decimal(value)

  defp sum(values), do: Enum.reduce(values, Decimal.new(0), &Decimal.add/2)
  defp money(value), do: Decimal.round(value, 2)
end
