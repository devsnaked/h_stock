defmodule Core.NotificationsTest do
  @moduledoc """
  Os aparelhos de cada pessoa e o envio para eles.

  O que importa: ninguém desliga (nem lê) o aparelho de outra pessoa; o mesmo
  aparelho nunca vira duas linhas; o aviso chega a todos os aparelhos de quem
  o recebe e só a eles; e o aparelho que o serviço de push diz não existir
  mais sai da lista.
  """
  # A chave VAPID é configuração global da aplicação.
  use Core.DataCase, async: false

  import Core.Fixtures
  import ExUnit.CaptureLog

  alias Core.Notifications
  alias Core.Notifications.PushSubscription
  alias Core.Notifications.WebPush

  @message %{
    title: "Pedido #12 saiu para entrega",
    body: "Envie o link de acompanhamento.",
    url: "/pedidos/abc",
    tag: "saiu-abc"
  }

  defp device(n) do
    {public, _private} = :crypto.generate_key(:ecdh, :prime256v1)

    %{
      endpoint: "https://push.example.com/send/#{n}",
      p256dh: Base.url_encode64(public, padding: false),
      auth: Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false),
      user_agent: "  Teste/1.0  "
    }
  end

  defp subscribe!(user, attrs), do: Notifications.subscribe_push!(attrs, actor: user)

  defp enable_push do
    %{public_key: public, private_key: private} = WebPush.generate_keys()

    Application.put_env(:h_stock, :vapid,
      public_key: public,
      private_key: private,
      subject: "mailto:loja@exemplo.com"
    )

    on_exit(fn -> Application.delete_env(:h_stock, :vapid) end)
  end

  describe "inscrição" do
    test "fica com quem está logado, sem espaço sobrando no user_agent" do
      user = user_fixture()
      subscription = subscribe!(user, device(1))

      assert subscription.user_id == user.id
      assert subscription.user_agent == "Teste/1.0"
    end

    test "o mesmo aparelho se inscrevendo de novo não duplica — e passa para quem está logado" do
      seller = user_fixture()
      other = user_fixture()
      attrs = device(1)

      subscribe!(seller, attrs)
      subscribe!(seller, attrs)
      subscribe!(other, %{attrs | auth: Base.url_encode64(:crypto.strong_rand_bytes(16))})

      assert [%{user_id: owner}] = Ash.read!(PushSubscription, authorize?: false)
      assert owner == other.id
      assert Notifications.list_push_subscriptions!(actor: seller) == []
    end

    test "entregador também liga" do
      driver = driver_fixture()
      assert %{user_id: id} = subscribe!(driver, device(1))
      assert id == driver.id
    end

    test "endpoint sem https é recusado" do
      user = user_fixture()

      assert {:error, %Ash.Error.Invalid{}} =
               Notifications.subscribe_push(%{device(1) | endpoint: "http://push.example.com/x"},
                 actor: user
               )
    end

    test "chave que não é um ponto P-256 é recusada" do
      user = user_fixture()

      assert {:error, %Ash.Error.Invalid{}} =
               Notifications.subscribe_push(%{device(1) | p256dh: "abc"}, actor: user)

      assert {:error, %Ash.Error.Invalid{}} =
               Notifications.subscribe_push(%{device(1) | auth: Base.url_encode64("curto")},
                 actor: user
               )
    end

    test "sem ator, não há inscrição" do
      assert {:error, _} = Notifications.subscribe_push(device(1))
      assert Ash.read!(PushSubscription, authorize?: false) == []
    end
  end

  describe "cada um só alcança os próprios aparelhos" do
    setup do
      owner = user_fixture()
      other = admin_fixture()
      %{owner: owner, other: other, subscription: subscribe!(owner, device(1))}
    end

    test "a leitura não mostra aparelho de outra pessoa", %{owner: owner, other: other} do
      assert [_] = Notifications.list_push_subscriptions!(actor: owner)
      assert Notifications.list_push_subscriptions!(actor: other) == []
    end

    test "ninguém desliga o aparelho de outra pessoa — nem o admin", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Notifications.unsubscribe_push(ctx.subscription, actor: ctx.other)

      assert [_] = Ash.read!(PushSubscription, authorize?: false)
    end

    test "o dono desliga", ctx do
      assert :ok = Notifications.unsubscribe_push(ctx.subscription, actor: ctx.owner)
      assert Ash.read!(PushSubscription, authorize?: false) == []
    end
  end

  describe "notify_user/2" do
    test "sem chaves VAPID não envia nada" do
      user = user_fixture()
      subscribe!(user, device(1))

      Req.Test.stub(WebPush, fn _conn -> flunk("não deveria haver envio sem chaves") end)

      assert Notifications.notify_user(user.id, @message) == :ok
      assert [_] = Ash.read!(PushSubscription, authorize?: false)
    end

    test "manda para todos os aparelhos da pessoa, e só para eles" do
      enable_push()
      user = user_fixture()
      subscribe!(user, device(1))
      subscribe!(user, device(2))
      subscribe!(user_fixture(), device(3))

      test_pid = self()

      Req.Test.stub(WebPush, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:push, conn.request_path, conn.req_headers, body})
        Plug.Conn.send_resp(conn, 201, "")
      end)

      assert Notifications.notify_user(user.id, @message) == :ok

      assert_received {:push, path_a, headers, body}
      assert_received {:push, path_b, _headers, _body}
      refute_received {:push, _, _, _}
      assert Enum.sort([path_a, path_b]) == ["/send/1", "/send/2"]

      # O `Content-Encoding` não chega aqui: o adaptador de teste do Req tenta
      # descomprimir o corpo e tira o cabeçalho. Ele é conferido em
      # `Core.Notifications.WebPushTest`, na requisição montada.
      headers = Map.new(headers)
      assert headers["urgency"] == "high"
      assert String.to_integer(headers["ttl"]) > 0
      assert "vapid t=" <> _ = headers["authorization"]

      # Cabeçalho aes128gcm: salt(16) || rs(4) || idlen(1)=65 || chave descartável.
      assert <<_salt::binary-16, 4096::32, 65, 4, _key::binary-64, _cipher::binary>> = body
    end

    test "aparelho que não existe mais (410/404) sai da lista; erro passageiro, não" do
      enable_push()
      user = user_fixture()
      subscribe!(user, device(1))
      subscribe!(user, device(2))
      subscribe!(user, device(3))

      Req.Test.stub(WebPush, fn conn ->
        case conn.request_path do
          "/send/1" -> Plug.Conn.send_resp(conn, 410, "")
          "/send/2" -> Plug.Conn.send_resp(conn, 404, "")
          "/send/3" -> Plug.Conn.send_resp(conn, 500, "instável")
        end
      end)

      log =
        capture_log(fn ->
          assert Notifications.notify_user(user.id, @message) == :ok
        end)

      assert log =~ "push.example.com"

      assert [%{endpoint: "https://push.example.com/send/3"}] =
               Ash.read!(PushSubscription, authorize?: false)
    end
  end
end
