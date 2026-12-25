defmodule Mix.Tasks.Dev.AnonymizeProducts do
  @shortdoc "Troca o nome de todos os produtos por Produto 01, 02… em todo o banco"

  @moduledoc """
  Tira do banco de dev os nomes reais dos produtos: cada um vira
  `Produto 01`, `Produto 02`… na ordem de cadastro.

      mix dev.anonymize_products

  Existe para o banco de produção trazido pelo `./restore-dev.sh`: o catálogo
  é dado do cliente e não precisa estar no dev para a tela funcionar.

  O nome não mora só no produto. Ele é **copiado** para o item de pedido
  (`product_name`) e para o log de auditoria (`subject_label`, a frase e os
  `details`, inclusive os nomes antigos de um produto renomeado), e costuma
  aparecer no texto livre do balcão: nome do lote, motivo da movimentação,
  observação do pagamento e do pedido. A tarefa troca em todos esses lugares,
  palavra inteira e sem diferenciar maiúscula, mexendo só no trecho que é o
  nome: "Laranja da feira" vira "Produto 03 da feira".

  Escreve direto nas tabelas, numa transação só: pelo Ash a troca de nome
  viraria uma linha nova no log, e o log não tem ação de alteração — a
  imutabilidade dele é regra do sistema, que esta tarefa quebra de propósito
  num banco que é cópia. Rodar de novo dá os mesmos nomes.

  **Só roda fora de produção.**
  """
  use Mix.Task

  import Ecto.Query

  alias Core.Repo

  # Texto que alguém digitou e que pode citar o produto pelo nome.
  @free_text [
    {"stock_batches", :label},
    {"order_items", :batch_label},
    {"stock_movements", :reason},
    {"product_payments", :note},
    {"orders", :note}
  ]

  @impl Mix.Task
  def run(_args) do
    if Mix.env() == :prod do
      Mix.raise("mix dev.anonymize_products não roda em produção — apagaria o catálogo da loja.")
    end

    Mix.Task.run("app.start")

    {:ok, count} = Repo.transaction(&anonymize/0, timeout: :infinity)

    Mix.shell().info("#{count} produto(s) renomeado(s) para Produto NN, com as cópias do nome.")
  end

  defp anonymize do
    products =
      Repo.all(from p in "products", order_by: [p.inserted_at, p.id], select: {p.id, p.name})

    new_names = new_names(products)
    scrub = scrubber(aliases(products, new_names))

    rename_products(new_names)
    rename_order_items(new_names)
    rewrite_audit(new_names, scrub)
    Enum.each(@free_text, fn {table, column} -> rewrite_column(table, column, scrub) end)

    length(products)
  end

  defp new_names(products) do
    width = products |> length() |> Integer.digits() |> length() |> max(2)

    products
    |> Enum.with_index(1)
    |> Map.new(fn {{id, _name}, n} ->
      {id, "Produto " <> String.pad_leading(Integer.to_string(n), width, "0")}
    end)
  end

  # Todo nome que um produto já teve, apontando para o nome novo dele: o atual,
  # o que o item de pedido copiou na venda e o que o log guardou (o rótulo e o
  # "de/para" de uma renomeação). Dois produtos que passaram pelo mesmo nome
  # ficam com o de quem o tem hoje.
  defp aliases(products, new_names) do
    from_items =
      Repo.all(from i in "order_items", distinct: true, select: {i.product_id, i.product_name})

    from_audit =
      Repo.all(
        from e in "audit_entries",
          where: e.subject_type == "product",
          select: {e.subject_id, e.subject_label, e.details}
      )
      |> Enum.flat_map(fn {id, label, details} ->
        renamed =
          case decode(details) do
            %{"name" => %{"de" => from, "para" => to}} -> [from, to]
            _ -> []
          end

        Enum.map([label | renamed], &{id, &1})
      end)

    (from_items ++ from_audit ++ products)
    |> Enum.filter(fn {id, name} -> Map.has_key?(new_names, id) and is_binary(name) end)
    |> Map.new(fn {id, name} -> {String.downcase(name), Map.fetch!(new_names, id)} end)
  end

  # Uma passada só, com o nome mais longo primeiro na alternância: "Café
  # especial" ganha de "Café", e o que já foi trocado não é relido. A borda é
  # letra/número, não `\b` — `\b` não conhece acento, e "Sal" casaria dentro de
  # "Saldo".
  defp scrubber(lookup) when map_size(lookup) == 0, do: & &1

  defp scrubber(lookup) do
    alternatives =
      lookup
      |> Map.keys()
      |> Enum.sort_by(&String.length/1, :desc)
      |> Enum.map_join("|", &Regex.escape/1)

    regex = Regex.compile!("(?<![\\p{L}\\p{N}])(?:#{alternatives})(?![\\p{L}\\p{N}])", "iu")

    fn text -> Regex.replace(regex, text, &Map.fetch!(lookup, String.downcase(&1))) end
  end

  # Em dois passos por causa do índice único do nome: um produto que hoje se
  # chama "Produto 02" bateria com o novo nome de outro no meio da troca.
  defp rename_products(new_names) do
    Enum.each(new_names, fn {id, _} ->
      set(from(p in "products", where: p.id == ^id), name: "~#{id}")
    end)

    Enum.each(new_names, fn {id, name} ->
      set(from(p in "products", where: p.id == ^id), name: name)
    end)
  end

  defp rename_order_items(new_names) do
    Enum.each(new_names, fn {id, name} ->
      set(from(i in "order_items", where: i.product_id == ^id), product_name: name)
    end)
  end

  defp rewrite_audit(new_names, scrub) do
    from(e in "audit_entries",
      select: {e.id, e.subject_type, e.subject_id, e.subject_label, e.summary, e.details}
    )
    |> Repo.all()
    |> Enum.each(fn {id, type, subject_id, label, summary, details} ->
      new_label =
        if type == "product",
          do: Map.get_lazy(new_names, subject_id, fn -> scrub.(label) end),
          else: label

      new_summary = scrub.(summary)
      old_details = decode(details)
      new_details = walk(old_details, scrub)

      # Compara o mapa, não o texto: reescrever o JSON mudaria a ordem das
      # chaves e marcaria como alterada toda linha do log.
      changes =
        [
          label != new_label && {:subject_label, new_label},
          summary != new_summary && {:summary, new_summary},
          old_details != new_details && {:details, Jason.encode!(new_details)}
        ]
        |> Enum.filter(& &1)

      if changes != [], do: set(from(e in "audit_entries", where: e.id == ^id), changes)
    end)
  end

  defp rewrite_column(table, column, scrub) do
    from(r in table, where: not is_nil(field(r, ^column)), select: {r.id, field(r, ^column)})
    |> Repo.all()
    |> Enum.each(fn {id, text} ->
      new = scrub.(text)
      if new != text, do: set(from(r in table, where: r.id == ^id), [{column, new}])
    end)
  end

  defp set(query, fields), do: Repo.update_all(query, set: fields)

  # `details` é JSON numa coluna de texto: sem schema, volta como string.
  defp decode(nil), do: %{}
  defp decode(json) when is_binary(json), do: Jason.decode!(json)
  defp decode(map) when is_map(map), do: map

  # Só os valores: as chaves são nomes de campo, nunca nome de produto.
  defp walk(text, scrub) when is_binary(text), do: scrub.(text)
  defp walk(list, scrub) when is_list(list), do: Enum.map(list, &walk(&1, scrub))
  defp walk(map, scrub) when is_map(map), do: Map.new(map, fn {k, v} -> {k, walk(v, scrub)} end)
  defp walk(other, _scrub), do: other
end
