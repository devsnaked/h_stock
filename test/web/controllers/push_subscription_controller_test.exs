defmodule Web.PushSubscriptionControllerTest do
  @moduledoc """
  O switch "Notificações neste aparelho" da tela de Segurança: o que a tela
  recebe para decidir o que mostrar, e as duas rotas que ele chama.
  """
  # A chave VAPID é configuração global da aplicação.
  use Web.ConnCase, async: false

  import Inertia.Testing
  import Core.Fixtures

  alias Core.Notifications
  alias Core.Notifications.PushSubscription
  alias Core.Notifications.WebPush

  defp device(n) do
    {public, _private} = :crypto.generate_key(:ecdh, :prime256v1)

    %{
      "endpoint" => "https://push.example.com/send/#{n}",
      "p256dh" => Base.url_encode64(public, padding: false),
      "auth" => Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false),
      "user_agent" => "Teste/1.0"
    }
  end

  defp enable_push do
    %{public_key: public, private_key: private} = WebPush.generate_keys()

    Application.put_env(:h_stock, :vapid,
      public_key: public,
      private_key: private,
      subject: "mailto:loja@exemplo.com"
    )

    on_exit(fn -> Application.delete_env(:h_stock, :vapid) end)
    public
  end

  setup %{conn: conn} do
    user = user_fixture()
    %{conn: log_in(conn, user), user: user}
  end

  test "sem chaves no servidor, a tela recebe a chave nula e não há inscrição", %{conn: conn} do
    conn = get(conn, ~p"/seguranca")
    assert %{push: %{vapidPublicKey: nil, endpoints: []}} = inertia_props(conn)

    conn = post(recycle(conn), ~p"/seguranca/notificacoes", device(1))
    assert redirected_to(conn) == ~p"/seguranca"
    assert Ash.read!(PushSubscription, authorize?: false) == []
  end

  test "ligar inscreve o aparelho, e a tela passa a vê-lo", %{conn: conn, user: user} do
    public = enable_push()
    attrs = device(1)

    conn = post(conn, ~p"/seguranca/notificacoes", attrs)
    assert redirected_to(conn) == ~p"/seguranca"
    assert [%{user_id: owner}] = Ash.read!(PushSubscription, authorize?: false)
    assert owner == user.id

    conn = get(recycle(conn), ~p"/seguranca")
    assert %{push: %{vapidPublicKey: ^public, endpoints: [endpoint]}} = inertia_props(conn)
    assert endpoint == attrs["endpoint"]
  end

  test "endpoint sem https volta com erro", %{conn: conn} do
    enable_push()

    conn =
      post(conn, ~p"/seguranca/notificacoes", %{device(1) | "endpoint" => "http://x.com/1"})

    assert redirected_to(conn) == ~p"/seguranca"
    assert Phoenix.Flash.get(conn.assigns.flash, :error)
    assert Ash.read!(PushSubscription, authorize?: false) == []
  end

  test "desligar tira só o próprio aparelho", %{conn: conn, user: user} do
    enable_push()
    mine = device(1)
    theirs = device(2)
    other = user_fixture()

    Notifications.subscribe_push!(atomize(mine), actor: user)
    Notifications.subscribe_push!(atomize(theirs), actor: other)

    conn = delete(conn, ~p"/seguranca/notificacoes", %{"endpoint" => theirs["endpoint"]})
    assert redirected_to(conn) == ~p"/seguranca"

    conn = delete(recycle(conn), ~p"/seguranca/notificacoes", %{"endpoint" => mine["endpoint"]})
    assert redirected_to(conn) == ~p"/seguranca"

    assert [%{endpoint: endpoint}] = Ash.read!(PushSubscription, authorize?: false)
    assert endpoint == theirs["endpoint"]
  end

  test "service worker, manifesto e ícone saem da raiz do site", %{conn: conn} do
    assert get(conn, "/sw.js").status == 200
    assert get(build_conn(), "/manifest.webmanifest").status == 200
    assert get(build_conn(), "/images/icon-192.png").status == 200
  end

  defp atomize(attrs), do: Map.new(attrs, fn {k, v} -> {String.to_existing_atom(k), v} end)
end
