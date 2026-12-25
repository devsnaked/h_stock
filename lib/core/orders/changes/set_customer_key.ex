defmodule Core.Orders.Changes.SetCustomerKey do
  @moduledoc """
  Grava `Customer.key` a partir do nome, e recusa o nome que já é de outro
  cliente com uma mensagem no campo do nome. O índice único continua sendo
  quem garante — isto é a mensagem decente.
  """
  use Ash.Resource.Change

  require Ash.Query

  alias Core.Orders.Customer

  @impl true
  def change(changeset, _opts, _context) do
    case Ash.Changeset.get_attribute(changeset, :name) do
      name when is_binary(name) and name != "" ->
        if Ash.Changeset.changing_attribute?(changeset, :name),
          do: set_key(changeset, Customer.key(name)),
          else: changeset

      _missing ->
        changeset
    end
  end

  defp set_key(changeset, key) do
    id = changeset.data.id

    taken? =
      Customer
      |> Ash.Query.filter(key == ^key)
      |> then(&if(id, do: Ash.Query.filter(&1, id != ^id), else: &1))
      |> Ash.exists?(authorize?: false)

    if taken? do
      Ash.Changeset.add_error(changeset,
        field: :name,
        message: "já existe um cliente com esse nome"
      )
    else
      Ash.Changeset.force_change_attribute(changeset, :key, key)
    end
  end
end
