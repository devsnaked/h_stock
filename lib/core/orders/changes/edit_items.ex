defmodule Core.Orders.Changes.EditItems do
  @moduledoc """
  Troca os itens de um pedido já registrado: muda o peso de uma linha, passa
  a linha a (ou tira do) preço de custo, tira uma linha, inclui uma nova — e o
  estoque acompanha, lote a lote.

  O argumento `items` é a lista **final** do pedido. Cada entrada é uma das
  duas:

    * `%{id: item_id, grams: g, at_cost: bool}` — linha que já estava no
      pedido, com o peso que deve ficar. Linha que não vem na lista sai do
      pedido.
    * `%{product_id: p, batch_id: b, grams: g, at_cost: bool}` — linha nova.

  **Preço e custo continuam congelados.** Linha que já existia guarda o custo
  da venda e, enquanto não muda de modo, o preço da venda; só o peso muda, e
  os totais dela acompanham. Linha que passa a ser **pelo custo** cobra o
  custo congelado dela; linha que deixa de ser volta ao preço do produto **de
  agora** (o de tabela daquele dia não foi guardado: ela foi vendida pelo
  custo). Linha nova copia o preço do produto e o custo do lote de agora, como
  na venda. Lote que já estava no pedido, no mesmo modo, continua sendo **a
  mesma linha** (com o preço dela), como no registro.

  **O estoque anda junto, no mesmo lote.** Peso que sai do pedido volta ao lote
  de onde saiu (`return_stock`); peso que entra sai do lote escolhido
  (`remove_stock`), com a mesma checagem de saldo da venda. As movimentações
  dizem "Edição do pedido …" e apontam para o pedido. Tudo na transação da
  edição: ou pedido, itens e estoque mudam juntos, ou nada muda.

  Subtotal, custo, desconto (o mesmo que o pedido já tinha, recalculado sobre
  o novo subtotal) e total são refeitos aqui — nunca vêm da tela.

  Conta a prazo já paga não muda de valor: com a baixa registrada, mexer nos
  itens reescreveria quanto foi recebido.

  O que mudou vai no contexto (`:item_plan`) para o log de auditoria
  (`Core.Orders.Changes.LogOrderEvent`) descrever, com as linhas de antes e
  de depois.
  """
  use Ash.Resource.Change

  require Ash.Query

  alias Core.Inventory
  alias Core.Inventory.Batch
  alias Core.Inventory.Product
  alias Core.Orders.Changes.BuildOrder
  alias Core.Orders.OrderItem

  @impl true
  def change(changeset, _opts, context) do
    case Ash.Changeset.fetch_argument(changeset, :items) do
      {:ok, requested} when is_list(requested) ->
        changeset
        |> Core.Changes.InTransaction.wrap()
        |> Ash.Changeset.before_action(&plan(&1, requested))
        |> Ash.Changeset.after_action(&apply_plan(&1, &2, context))

      _absent ->
        changeset
    end
  end

  # Lido de dentro da transação: o saldo conferido aqui é o que vai ser
  # alterado depois (o SQLite segura o lock de escrita desde o BEGIN).
  defp plan(changeset, requested) do
    order = changeset.data

    existing =
      OrderItem
      |> Ash.Query.filter(order_id == ^order.id)
      |> Ash.Query.sort(id: :asc)
      |> Ash.read!(authorize?: false)

    with {:ok, entries} <- parse(requested),
         {:ok, targets, additions} <- assign(entries, existing),
         {:ok, plan} <- build_plan(existing, targets, additions) do
      cond do
        plan.removals == [] and plan.revisions == [] and plan.creations == [] ->
          changeset

        order.paid_at != nil ->
          Ash.Changeset.add_error(changeset,
            field: :items,
            message: "o pagamento já foi registrado; os itens não mudam mais"
          )

        true ->
          apply_totals(changeset, order, plan)
      end
    else
      {:error, message} -> Ash.Changeset.add_error(changeset, field: :items, message: message)
    end
  end

  # Aceita chaves string (vindas do controller) ou atom (chamadas internas).
  defp parse(requested) do
    Enum.reduce_while(requested, {:ok, []}, fn item, {:ok, acc} ->
      id = item[:id] || item["id"]
      product_id = item[:product_id] || item["product_id"]
      batch_id = item[:batch_id] || item["batch_id"]
      at_cost = BuildOrder.at_cost?(item)

      case {to_decimal(item[:grams] || item["grams"]),
            optional_decimal(item[:price_per_gram] || item["price_per_gram"])} do
        {:error, _} ->
          {:halt, {:error, "peso inválido"}}

        {_, :error} ->
          {:halt, {:error, "preço inválido"}}

        {{:ok, grams}, {:ok, price}} ->
          cond do
            not Decimal.positive?(grams) ->
              {:halt, {:error, "o peso precisa ser maior que zero"}}

            id != nil ->
              {:cont,
               {:ok, [{:existing, id, %{grams: grams, at_cost: at_cost, price: price}} | acc]}}

            product_id == nil ->
              {:halt, {:error, "item sem produto"}}

            batch_id == nil ->
              {:halt, {:error, "escolha de qual lote sai cada item"}}

            true ->
              entry = %{grams: grams, at_cost: at_cost, price: price}
              {:cont, {:ok, [{:new, product_id, batch_id, entry} | acc]}}
          end
      end
    end)
    |> case do
      {:ok, []} -> {:error, "o pedido precisa de ao menos um item"}
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  # Para cada linha existente, o peso, o modo e o preço que devem ficar; e as
  # linhas novas, já agrupadas por lote, modo e preço. Lote que já está no
  # pedido no mesmo modo — e sem preço diferente pedido — soma na linha dele.
  defp assign(entries, existing) do
    by_id = Map.new(existing, &{&1.id, &1})

    Enum.reduce_while(entries, {:ok, %{}, %{}}, fn
      {:existing, id, entry}, {:ok, targets, additions} ->
        if Map.has_key?(by_id, id) do
          {:cont, {:ok, target(targets, id, entry), additions}}
        else
          {:halt, {:error, "item não pertence a este pedido"}}
        end

      {:new, product_id, batch_id, entry}, {:ok, targets, additions} ->
        case Enum.find(existing, &same_line?(&1, batch_id, entry)) do
          %{product_id: ^product_id} = item ->
            {:cont, {:ok, target(targets, item.id, %{entry | price: nil}), additions}}

          %{} ->
            {:halt, {:error, "o lote escolhido não é desse produto"}}

          nil ->
            key =
              {product_id, batch_id, entry.at_cost, entry.price && Decimal.normalize(entry.price)}

            {:cont,
             {:ok, targets,
              Map.update(additions, key, entry.grams, &Decimal.add(&1, entry.grams))}}
        end
    end)
  end

  defp same_line?(item, batch_id, entry) do
    item.batch_id == batch_id and item.at_cost == entry.at_cost and
      (entry.price == nil or Decimal.equal?(entry.price, item.price_per_gram))
  end

  defp target(targets, id, entry) do
    Map.update(targets, id, entry, fn current ->
      %{
        entry
        | grams: Decimal.add(current.grams, entry.grams),
          price: entry.price || current.price
      }
    end)
  end

  defp build_plan(existing, targets, additions) do
    {removals, kept} =
      existing
      |> Enum.map(&{&1, Map.get(targets, &1.id)})
      |> Enum.split_with(fn {_item, target} -> target == nil end)

    revisions =
      Enum.reject(kept, fn {item, target} ->
        Decimal.equal?(item.grams, target.grams) and item.at_cost == target.at_cost and
          (target.price == nil or Decimal.equal?(target.price, item.price_per_gram))
      end)

    increases =
      Enum.filter(revisions, fn {item, target} -> Decimal.gt?(target.grams, item.grams) end)

    # O preço novo é conferido contra a faixa do produto de agora, e o piso
    # do desconto usa o valor de custo de todos os que ficam no pedido.
    product_ids =
      Enum.map(additions, fn {{product_id, _, _, _}, _} -> product_id end) ++
        Enum.map(kept, fn {item, _} -> item.product_id end)

    batch_ids =
      Enum.map(additions, fn {{_, batch_id, _, _}, _} -> batch_id end) ++
        Enum.map(increases, fn {item, _} -> item.batch_id end)

    products = load(Product, product_ids)
    batches = load(Batch, batch_ids)

    with :ok <- check_unbatched(revisions, removals),
         :ok <- check_increases(increases, products),
         {:ok, revised} <- revise_all(revisions, products),
         {:ok, creations} <- creations(additions, products, batches),
         :ok <- check_stock(revisions, creations, batches) do
      if kept == [] and creations == [] do
        {:error, "o pedido precisa de ao menos um item"}
      else
        {:ok,
         %{
           before: existing,
           removals: Enum.map(removals, fn {item, _} -> item end),
           revisions:
             Enum.map(revisions, fn {item, _} -> {item, Map.fetch!(revised, item.id)} end),
           kept:
             Enum.map(kept, fn {item, _} ->
               {item, Map.get_lazy(revised, item.id, fn -> as_is(item) end)}
             end),
           creations: creations,
           products: products
         }}
      end
    end
  end

  defp revise_all(revisions, products) do
    Enum.reduce_while(revisions, {:ok, %{}}, fn {item, target}, {:ok, acc} ->
      case revised(item, target, products) do
        {:ok, line} -> {:cont, {:ok, Map.put(acc, item.id, line)}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp as_is(item) do
    %{
      grams: item.grams,
      price_per_gram: item.price_per_gram,
      at_cost: item.at_cost,
      total: item.total,
      total_cost: item.total_cost
    }
  end

  defp load(_resource, []), do: %{}

  defp load(resource, ids) do
    ids = Enum.uniq(ids)

    resource
    |> Ash.Query.filter(id in ^ids)
    |> Ash.read!(authorize?: false)
    |> Map.new(&{&1.id, &1})
  end

  # Linha sem lote não tem para onde devolver nem de onde tirar.
  defp check_unbatched(revisions, removals) do
    touched =
      for({item, target} <- revisions, not Decimal.equal?(item.grams, target.grams), do: item) ++
        Enum.map(removals, fn {item, _} -> item end)

    case Enum.find(touched, &is_nil(&1.batch_id)) do
      nil -> :ok
      item -> {:error, "#{item.product_name} não tem lote registrado e não pode mudar de peso"}
    end
  end

  # Diminuir ou tirar produto desativado pode; vender mais dele, não.
  defp check_increases(increases, products) do
    case Enum.find(increases, fn {item, _} -> not products[item.product_id].active end) do
      nil -> :ok
      {item, _} -> {:error, "#{item.product_name} não está mais à venda"}
    end
  end

  defp creations(additions, products, batches) do
    Enum.reduce_while(additions, {:ok, []}, fn {{product_id, batch_id, at_cost, price}, grams},
                                               {:ok, acc} ->
      product = Map.get(products, product_id)
      batch = Map.get(batches, batch_id)

      cond do
        product == nil ->
          {:halt, {:error, "produto não encontrado"}}

        batch == nil ->
          {:halt, {:error, "lote não encontrado"}}

        not product.active ->
          {:halt, {:error, "#{product.name} não está mais à venda"}}

        batch.product_id != product.id ->
          {:halt, {:error, "o lote #{batch.label} não é de #{product.name}"}}

        true ->
          case BuildOrder.price_for(product, at_cost, price) do
            {:ok, price} ->
              {:cont, {:ok, [BuildOrder.line(product, batch, grams, at_cost, price) | acc]}}

            {:error, message} ->
              {:halt, {:error, message}}
          end
      end
    end)
    |> case do
      {:ok, lines} -> {:ok, Enum.reverse(lines)}
      error -> error
    end
  end

  # O que cada lote precisa ceder a mais: o que as linhas que já estavam
  # cresceram e o que as novas pedem, somado por lote — pelo custo e pelo
  # preço saem da mesma prateleira. O que o pedido devolve não entra na
  # conta: a checagem é a da venda, sobre o saldo que o lote tem agora.
  defp check_stock(revisions, creations, batches) do
    increases =
      for {item, target} <- revisions,
          Decimal.gt?(target.grams, item.grams),
          do: {item.batch_id, Decimal.sub(target.grams, item.grams)}

    news = Enum.map(creations, &{&1.batch_id, &1.grams})

    (increases ++ news)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.find_value(:ok, fn {batch_id, amounts} ->
      batch = Map.fetch!(batches, batch_id)
      needed = Enum.reduce(amounts, Decimal.new(0), &Decimal.add/2)

      if Decimal.gt?(needed, batch.remaining_grams) do
        {:error,
         "estoque insuficiente no lote #{batch.label}: há #{Core.Audit.grams(batch.remaining_grams)} além do que já está no pedido"}
      end
    end)
  end

  # Como a linha fica: o peso pedido e o preço do modo pedido. A linha que
  # passa a ser pelo custo vai ao valor de custo do produto de agora; a que
  # continua pelo custo guarda o preço dela; preço pedido é conferido contra a
  # faixa de agora; a que sai do custo sem preço pedido volta ao preço de
  # venda de agora; o resto guarda o preço da venda. Totais refeitos.
  #
  # O preço de venda do dia (`list_price_per_gram`) acompanha o preço: linha
  # reprecificada pela faixa de agora é medida contra o preço de venda de
  # agora, senão o "abaixo do preço de venda" do painel compara com um preço
  # que a linha já não segue.
  defp revised(item, target, products) do
    product = products[item.product_id]

    priced =
      cond do
        target.at_cost and item.at_cost ->
          {:ok, item.price_per_gram, item.list_price_per_gram}

        target.at_cost ->
          product |> BuildOrder.price_for(true, nil) |> with_list(product)

        target.price != nil and not Decimal.equal?(target.price, item.price_per_gram) ->
          product |> BuildOrder.price_for(false, target.price) |> with_list(product)

        item.at_cost ->
          {:ok, product.price_per_gram, product.price_per_gram}

        true ->
          {:ok, item.price_per_gram, item.list_price_per_gram}
      end

    with {:ok, price, list_price} <- priced do
      {:ok,
       %{
         grams: target.grams,
         price_per_gram: price,
         list_price_per_gram: list_price,
         at_cost: target.at_cost,
         total: money(Decimal.mult(target.grams, price)),
         total_cost: money(Decimal.mult(target.grams, item.cost_per_gram))
       }}
    end
  end

  defp with_list({:ok, price}, product), do: {:ok, price, product.price_per_gram}
  defp with_list(error, _product), do: error

  defp apply_totals(changeset, order, plan) do
    lines = Enum.map(plan.kept, fn {_item, revised} -> revised end) ++ plan.creations
    subtotal = lines |> Enum.map(& &1.total) |> sum()
    cost_total = lines |> Enum.map(& &1.total_cost) |> sum()
    discount = BuildOrder.discount_total(subtotal, order.discount_type, order.discount_value)

    floor_lines =
      Enum.map(plan.kept, fn {item, revised} ->
        %{product_id: item.product_id, grams: revised.grams}
      end) ++
        plan.creations

    case BuildOrder.check_discount_floor(floor_lines, plan.products, subtotal, discount) do
      :ok ->
        changeset
        |> Ash.Changeset.force_change_attribute(:subtotal, subtotal)
        |> Ash.Changeset.force_change_attribute(:discount_total, discount)
        |> Ash.Changeset.force_change_attribute(:total, Decimal.sub(subtotal, discount))
        |> Ash.Changeset.force_change_attribute(:cost_total, cost_total)
        |> Ash.Changeset.set_context(%{item_plan: describe(plan)})

      {:error, message} ->
        Ash.Changeset.add_error(changeset, field: :items, message: message)
    end
  end

  defp describe(plan) do
    sentences =
      Enum.flat_map(plan.revisions, fn {item, revised} -> revision_sentences(item, revised) end) ++
        Enum.map(
          plan.creations,
          &"Item incluído: #{line_label(&1)}, #{Core.Audit.grams(&1.grams)}#{modo(&1)}"
        ) ++
        Enum.map(
          plan.removals,
          &"Item removido: #{line_label(&1)}, #{Core.Audit.grams(&1.grams)}"
        )

    after_lines =
      Enum.map(plan.kept, fn {item, revised} -> snapshot(Map.merge(item, revised)) end) ++
        Enum.map(plan.creations, &snapshot/1)

    Map.merge(plan, %{
      sentences: sentences,
      items_before: Enum.map(plan.before, &snapshot/1),
      items_after: after_lines
    })
  end

  defp revision_sentences(item, revised) do
    weight =
      if Decimal.equal?(item.grams, revised.grams),
        do: [],
        else: [
          "#{line_label(item)}: #{Core.Audit.grams(item.grams)} → #{Core.Audit.grams(revised.grams)}"
        ]

    mode =
      cond do
        item.at_cost != revised.at_cost and revised.at_cost ->
          ["#{line_label(item)} passou a preço de custo (#{per_kg(revised.price_per_gram)})"]

        item.at_cost != revised.at_cost ->
          ["#{line_label(item)} voltou ao preço de venda (#{per_kg(revised.price_per_gram)})"]

        not Decimal.equal?(item.price_per_gram, revised.price_per_gram) ->
          [
            "#{line_label(item)}: preço de #{per_kg(item.price_per_gram)} para #{per_kg(revised.price_per_gram)}"
          ]

        true ->
          []
      end

    weight ++ mode
  end

  defp modo(%{at_cost: true}), do: ", a preço de custo"
  defp modo(%{price_per_gram: price}), do: " a #{per_kg(price)}"

  defp per_kg(price_per_gram), do: "#{Core.Audit.money(Decimal.mult(price_per_gram, 1000))}/kg"

  defp line_label(%{product_name: name, batch_label: nil}), do: name
  defp line_label(%{product_name: name, batch_label: label}), do: "#{name} (#{label})"

  defp snapshot(line) do
    %{
      product_name: line.product_name,
      batch_label: line.batch_label,
      grams: to_string(line.grams),
      price_per_gram: to_string(line.price_per_gram),
      at_cost: line.at_cost
    }
  end

  defp apply_plan(changeset, order, context) do
    case changeset.context[:item_plan] do
      nil -> {:ok, order}
      plan -> run(plan, order, context)
    end
  end

  # Devoluções primeiro, saídas depois: o lote nunca passa por um saldo que
  # não existe no meio do caminho.
  defp run(plan, order, context) do
    meta = %{reason: "Edição do pedido #{Core.Orders.code(order)}", order_id: order.id}

    {growing, others} =
      Enum.split_with(plan.revisions, fn {item, revised} ->
        Decimal.gt?(revised.grams, item.grams)
      end)

    steps =
      Enum.map(plan.removals, &{:remove_line, &1}) ++
        Enum.map(others, &{:revise, &1}) ++
        Enum.map(growing, &{:revise, &1}) ++
        Enum.map(plan.creations, &{:new_line, &1})

    Enum.reduce_while(steps, {:ok, order}, fn step, ok ->
      case step(step, order, meta, context) do
        :ok -> {:cont, ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp step({:remove_line, item}, _order, meta, context) do
    with :ok <- move(:return_stock, item.product_id, item.grams, item.batch_id, meta, context) do
      item |> Ash.destroy(authorize?: false) |> ok()
    end
  end

  defp step({:revise, {item, revised}}, _order, meta, context) do
    delta = Decimal.sub(revised.grams, item.grams)

    moved =
      cond do
        Decimal.positive?(delta) ->
          move(:remove_stock, item.product_id, delta, item.batch_id, meta, context)

        Decimal.negative?(delta) ->
          move(:return_stock, item.product_id, Decimal.abs(delta), item.batch_id, meta, context)

        true ->
          :ok
      end

    with :ok <- moved do
      item
      |> Ash.Changeset.for_update(:revise, revised, authorize?: false)
      |> Ash.update()
      |> ok()
    end
  end

  defp step({:new_line, line}, order, meta, context) do
    with :ok <- move(:remove_stock, line.product_id, line.grams, line.batch_id, meta, context) do
      OrderItem
      |> Ash.Changeset.for_create(:create, Map.put(line, :order_id, order.id), authorize?: false)
      |> Ash.create()
      |> ok()
    end
  end

  defp move(kind, product_id, grams, batch_id, meta, context) do
    product = Ash.get!(Product, product_id, authorize?: false)

    Inventory
    |> apply(kind, [product, grams, batch_id, meta, [actor: context.actor, authorize?: false]])
    |> ok()
  end

  defp ok({:ok, _record}), do: :ok
  defp ok(:ok), do: :ok
  defp ok({:error, error}), do: {:error, error}

  defp to_decimal(%Decimal{} = value), do: {:ok, value}
  defp to_decimal(value) when is_integer(value), do: {:ok, Decimal.new(value)}
  defp to_decimal(value) when is_float(value), do: {:ok, Decimal.from_float(value)}

  defp to_decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> {:ok, decimal}
      _other -> :error
    end
  end

  defp to_decimal(_value), do: :error

  defp optional_decimal(value) when value in [nil, ""], do: {:ok, nil}
  defp optional_decimal(value), do: to_decimal(value)

  defp sum(values), do: Enum.reduce(values, Decimal.new(0), &Decimal.add/2)
  defp money(value), do: Decimal.round(value, 2)
end
