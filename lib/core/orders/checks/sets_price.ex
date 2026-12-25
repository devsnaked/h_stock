defmodule Core.Orders.Checks.SetsPrice do
  @moduledoc """
  A ação escolhe o preço de alguma linha do pedido?

  Escolher preço é pedir um `price_per_gram` dentro da faixa do produto. Sem
  isso, a linha sai pelo preço de venda — ou, com `at_cost`, pelo valor de
  custo. O "pelo custo" é desconto (é o que o balcão já dá em % ou em reais,
  e com o mesmo piso), então não passa por aqui: qualquer um que vende pode.

  No registro, conta qualquer item que peça preço. Na edição, só o que muda o
  preço: linha nova com preço, ou preço diferente do que a linha já tem.
  Manter uma linha como alguém do estoque a deixou não é escolher preço de
  novo, e o funcionário comum precisa poder editar o resto do pedido sem
  esbarrar nela.

  É a condição da policy que reserva a escolha do preço a quem gerencia o
  estoque.
  """
  use Ash.Policy.SimpleCheck

  require Ash.Query

  alias Core.Orders.Changes.BuildOrder

  @impl true
  def describe(_opts), do: "a ação escolhe o preço de uma linha do pedido"

  @impl true
  def match?(_actor, %{subject: %Ash.Changeset{} = changeset}, _opts) do
    case Ash.Changeset.fetch_argument(changeset, :items) do
      {:ok, items} when is_list(items) -> sets_price?(changeset, items)
      _absent -> false
    end
  end

  def match?(_actor, _context, _opts), do: false

  defp sets_price?(%{action_type: :create}, items), do: Enum.any?(items, &BuildOrder.priced?/1)

  defp sets_price?(changeset, items) do
    current =
      Core.Orders.OrderItem
      |> Ash.Query.filter(order_id == ^changeset.data.id)
      |> Ash.read!(authorize?: false)
      |> Map.new(&{&1.id, &1})

    Enum.any?(items, fn item ->
      case Map.get(current, item[:id] || item["id"]) do
        nil -> BuildOrder.priced?(item)
        line -> new_price?(item, line)
      end
    end)
  end

  defp new_price?(item, line) do
    case Decimal.cast(item[:price_per_gram] || item["price_per_gram"]) do
      {:ok, %Decimal{} = price} -> not Decimal.equal?(price, line.price_per_gram)
      _absent_or_invalid -> BuildOrder.priced?(item)
    end
  end
end
