defmodule Core.Orders.Validations.OrderNotFinalized do
  @moduledoc "O comprovante não sai de pedido já finalizado."
  use Ash.Resource.Validation

  @impl true
  def validate(changeset, _opts, _context) do
    order = Ash.get!(Core.Orders.Order, changeset.data.order_id, authorize?: false)

    if order.finalized_at do
      {:error, field: :order_id, message: "pedido finalizado não perde o comprovante"}
    else
      :ok
    end
  end
end
