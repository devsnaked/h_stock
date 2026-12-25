defmodule Core.Notifications.WebPushTest do
  @moduledoc """
  A cifra e a assinatura do Web Push, contra o que os serviços de push
  esperam. Erro aqui não aparece em lugar nenhum: o serviço aceita a
  mensagem e o navegador a descarta em silêncio.
  """
  use ExUnit.Case, async: true

  alias Core.Notifications.WebPush

  defp d(value), do: Base.url_decode64!(value, padding: false)

  # RFC 8291, Apêndice A — o exemplo completo, com a chave descartável do
  # servidor e o salt fixados.
  test "cifra exatamente como o vetor do RFC 8291" do
    plaintext = "When I grow up, I want to be a watermelon"
    as_private = d("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")

    ua_public =
      d("BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4")

    auth = d("BTBZMqHH6r4Tts7J_aSIgg")
    salt = d("DGv6ra1nlYgDCS1FRnbzlw")

    expected =
      d(
        "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"
      )

    assert WebPush.encrypt(plaintext, ua_public, auth, as_private: as_private, salt: salt) ==
             expected
  end

  test "sem chave e salt fixados, cada mensagem sai diferente" do
    {ua_public, _} = :crypto.generate_key(:ecdh, :prime256v1)
    auth = :crypto.strong_rand_bytes(16)

    refute WebPush.encrypt("oi", ua_public, auth) == WebPush.encrypt("oi", ua_public, auth)
  end

  describe "VAPID" do
    setup do
      %{public_key: public, private_key: private} = WebPush.generate_keys()

      %{
        vapid: %{
          public_key: d(public),
          private_key: d(private),
          subject: "mailto:loja@exemplo.com"
        }
      }
    end

    test "o JWT é ES256 assinado pela chave VAPID, para a origem do serviço", %{vapid: vapid} do
      now = 1_700_000_000
      endpoint = "https://fcm.googleapis.com/fcm/send/abc:def"

      "vapid t=" <> rest = WebPush.vapid_header(endpoint, vapid, now)
      [jwt, "k=" <> key] = String.split(rest, ", ")
      assert d(key) == vapid.public_key

      [header, claims, signature] = String.split(jwt, ".")
      assert Jason.decode!(d(header)) == %{"typ" => "JWT", "alg" => "ES256"}

      assert Jason.decode!(d(claims)) == %{
               "aud" => "https://fcm.googleapis.com",
               "exp" => now + 12 * 3600,
               "sub" => "mailto:loja@exemplo.com"
             }

      # Assinatura crua (r || s), como o JWS manda — o `:crypto` só confere DER.
      assert <<r::unsigned-big-256, s::unsigned-big-256>> = d(signature)
      der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})

      assert :crypto.verify(:ecdsa, :sha256, header <> "." <> claims, der, [
               vapid.public_key,
               :prime256v1
             ])
    end

    test "porta fora do padrão entra no aud", %{vapid: vapid} do
      "vapid t=" <> rest = WebPush.vapid_header("https://push.local:8443/x", vapid, 0)
      [claims | _] = rest |> String.split(".") |> tl()
      assert %{"aud" => "https://push.local:8443"} = Jason.decode!(d(claims))
    end

    test "a requisição leva os cabeçalhos do protocolo e o corpo aes128gcm", %{vapid: vapid} do
      {public, _} = :crypto.generate_key(:ecdh, :prime256v1)

      subscription = %{
        endpoint: "https://push.example.com/send/1",
        p256dh: Base.url_encode64(public, padding: false),
        auth: Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
      }

      assert {:ok, request} = WebPush.request(subscription, ~s({"title":"oi"}), vapid)
      assert request.method == :post
      assert Req.Request.get_header(request, "content-encoding") == ["aes128gcm"]
      assert Req.Request.get_header(request, "urgency") == ["high"]
      assert [ttl] = Req.Request.get_header(request, "ttl")
      assert String.to_integer(ttl) > 0
      assert ["vapid t=" <> _] = Req.Request.get_header(request, "authorization")
      assert <<_salt::binary-16, 4096::32, 65, 4, _::binary>> = request.body
    end

    test "inscrição com chave ilegível não vira requisição", %{vapid: vapid} do
      subscription = %{endpoint: "https://push.example.com/1", p256dh: "@@", auth: "@@"}
      assert WebPush.request(subscription, "{}", vapid) == {:error, :invalid_subscription_keys}
    end
  end
end
