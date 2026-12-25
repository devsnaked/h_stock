defmodule Core.Orders.Changes.CheckDownPayment do
  @moduledoc """
  Confere a entrada da venda a prazo contra o total do pedido.

  A venda a prazo pode ter uma parte paga na hora (`down_payment`) e o resto
  no dia combinado. A entrada precisa deixar alguma coisa para depois: entrada
  igual ao total é venda à vista com outro nome, e a conta "em aberto" de zero
  reais ficaria na lista de cobrança para sempre.

  Na venda à vista não existe entrada — foi tudo pago no balcão. Uma entrada
  que chegue junto (a pessoa digitou e depois voltou para à vista) vira zero:
  vale o último gesto, como a data do vencimento.

  Roda como `before_action` **depois** de `BuildOrder` e `EditItems`, que é
  quando o total do pedido já está calculado — inclusive o novo total de uma
  edição que mexeu nos itens.

  O que já entrou por comprovante (`amount_received`) também precisa caber:
  a edição não deixa o total abaixo de entrada + recebido. Se o novo total
  for exatamente isso, a conta fica quitada ali mesmo.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &check/1)
  end

  defp check(changeset) do
    down = Ash.Changeset.get_attribute(changeset, :down_payment) || Decimal.new(0)

    if is_nil(Ash.Changeset.get_attribute(changeset, :payment_due_on)) do
      if Decimal.equal?(down, 0),
        do: changeset,
        else: Ash.Changeset.force_change_attribute(changeset, :down_payment, Decimal.new(0))
    else
      check_against_total(changeset, Decimal.round(down, 2))
    end
  end

  defp check_against_total(changeset, down) do
    total = Ash.Changeset.get_attribute(changeset, :total)
    received = Ash.Changeset.get_attribute(changeset, :amount_received) || Decimal.new(0)
    owed = total |> Decimal.sub(down) |> Decimal.sub(received)

    cond do
      not Decimal.lt?(down, total) ->
        Ash.Changeset.add_error(changeset,
          field: :down_payment,
          message:
            "a entrada precisa ser menor que o total (#{Core.Audit.money(total)}); " <>
              "pago tudo agora, a venda é à vista"
        )

      Decimal.negative?(owed) ->
        Ash.Changeset.add_error(changeset,
          field: :items,
          message:
            "o pedido já recebeu #{Core.Audit.money(received)} em comprovantes; " <>
              "entrada e recebido passariam do total (#{Core.Audit.money(total)})"
        )

      Decimal.equal?(owed, 0) and Ash.Changeset.get_attribute(changeset, :paid_at) == nil ->
        changeset
        |> Ash.Changeset.force_change_attribute(:down_payment, down)
        |> Ash.Changeset.force_change_attribute(:paid_at, DateTime.utc_now())

      true ->
        Ash.Changeset.force_change_attribute(changeset, :down_payment, down)
    end
  end
end
