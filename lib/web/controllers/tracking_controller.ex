defmodule Web.TrackingController do
  @moduledoc """
  A página pública de acompanhamento (`/acompanhar/<token>`), aberta pelo
  cliente a partir do link que o vendedor mandou. Sem login.

  `Referrer-Policy: no-referrer` porque o token está na URL, e o mapa busca
  tiles num servidor de fora: sem isso, cada tile levaria o link junto.
  Link que não existe (ou digitado errado) mostra a página com o aviso, e não
  um erro — quem abre é o cliente.
  """
  use Web, :controller

  alias Core.Tracking

  def show(conn, %{"token" => token}) do
    tracking =
      case Tracking.order_by_token(token) do
        {:ok, order} -> Web.Serializers.tracking(Tracking.public_view(order))
        :error -> nil
      end

    conn
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("x-robots-tag", "noindex, nofollow")
    |> assign_prop(:token, token)
    |> assign_prop(:tracking, tracking)
    |> render_inertia("Track")
  end
end
