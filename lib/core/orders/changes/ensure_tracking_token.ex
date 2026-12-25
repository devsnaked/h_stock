defmodule Core.Orders.Changes.EnsureTrackingToken do
  @moduledoc """
  Cria a chave do link de acompanhamento quando o pedido sai, se ele ainda não
  tiver uma. Reabrir e mandar de novo reaproveita a mesma: o cliente pode já
  ter o link na conversa.

  192 bits aleatórios em base64 de URL — o token é a autorização da página
  pública, então precisa ser impossível de adivinhar, não só único.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    if changeset.data.tracking_token do
      changeset
    else
      token = 24 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
      Ash.Changeset.force_change_attribute(changeset, :tracking_token, token)
    end
  end
end
