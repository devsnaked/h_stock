defmodule Core.Orders.Changes.SetCustomer do
  @moduledoc """
  Liga o pedido ao cliente, no registro e na edição. Duas portas:

    * `customer_id` (argumento): o cliente escolhido na lista;
    * `customer_name` (atributo): o nome digitado. Se já é de um cliente
      (`Customer.key/1`: sem caixa nem acento), é ele; se não, o cliente nasce
      aqui, na transação do pedido — venda que falha não deixa cliente solto.

  Nos dois casos `customer_name` fica com o nome do cadastro naquele
  momento: é o retrato da venda, e renomear o cliente depois não o reescreve.
  Nome apagado na edição desliga o pedido do cliente. Sem nenhum dos dois,
  nada muda.

  O cadastro feito aqui não passa pela policy do `Customer` (que é do gestor):
  quem pode registrar ou editar o pedido pode dizer para quem vendeu.
  """
  use Ash.Resource.Change

  require Ash.Query

  alias Ash.Changeset
  alias Core.Orders.Customer

  @impl true
  def change(changeset, _opts, context) do
    case Changeset.fetch_argument(changeset, :customer_id) do
      {:ok, id} when is_binary(id) ->
        chosen(changeset, id)

      _none ->
        if Changeset.changing_attribute?(changeset, :customer_name),
          do: typed(changeset, Changeset.get_attribute(changeset, :customer_name), context),
          else: changeset
    end
  end

  defp chosen(changeset, id) do
    case Ash.get(Customer, id, authorize?: false) do
      {:ok, customer} ->
        link(changeset, customer)

      {:error, _} ->
        Changeset.add_error(changeset, field: :customer_id, message: "cliente não encontrado")
    end
  end

  defp typed(changeset, nil, _context),
    do: Changeset.force_change_attribute(changeset, :customer_id, nil)

  defp typed(changeset, name, context) do
    key = Customer.key(name)

    case Customer |> Ash.Query.filter(key == ^key) |> Ash.read_one(authorize?: false) do
      {:ok, %Customer{} = customer} ->
        link(changeset, customer)

      {:ok, nil} ->
        Changeset.before_action(changeset, &create(&1, name, context))

      {:error, error} ->
        Changeset.add_error(changeset, error)
    end
  end

  defp create(changeset, name, context) do
    Customer
    |> Changeset.for_create(:create, %{name: name}, actor: context.actor, authorize?: false)
    |> Ash.create()
    |> case do
      {:ok, customer} ->
        link(changeset, customer)

      {:error, %Ash.Error.Invalid{errors: errors}} ->
        Enum.reduce(errors, changeset, fn error, changeset ->
          Changeset.add_error(changeset, field: :customer_name, message: error_message(error))
        end)

      {:error, error} ->
        Changeset.add_error(changeset, error)
    end
  end

  defp error_message(%{message: message}) when is_binary(message), do: message
  defp error_message(error), do: Exception.message(error)

  defp link(changeset, customer) do
    changeset
    |> Changeset.force_change_attribute(:customer_id, customer.id)
    |> Changeset.force_change_attribute(:customer_name, customer.name)
  end
end
