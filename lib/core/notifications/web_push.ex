defmodule Core.Notifications.WebPush do
  @moduledoc """
  Web Push sem biblioteca: a criptografia da mensagem (RFC 8291, `aes128gcm`)
  e a identificação do servidor (VAPID, RFC 8292), só com `:crypto`, e o envio
  com `Req`.

  ## O que acontece num envio

    1. Um par de chaves ECDH (P-256) descartável é gerado para esta mensagem.
       Com ele e a chave pública do navegador (`p256dh`) sai um segredo
       compartilhado; junto do `auth` do navegador e de um `salt` aleatório, o
       HKDF deriva a chave e o nonce do AES-128-GCM.
    2. O corpo vai como um registro só: cabeçalho `salt || rs || idlen ||
       chave pública descartável`, seguido do texto cifrado.
    3. O servidor se identifica ao serviço de push (FCM, Mozilla, Apple) com um
       JWT ES256 assinado pela chave VAPID (`Authorization: vapid t=…, k=…`).
       É a mesma chave pública que o navegador recebeu ao se inscrever: o
       serviço só entrega para o aparelho mensagens assinadas por ela.

  As chaves VAPID vêm do ambiente (`config/runtime.exs`; gere com
  `mix push.gen_keys`). Sem elas, `vapid/0` devolve `nil` e não há envio.
  """

  @record_size 4096
  # Quanto tempo o serviço de push guarda a mensagem se o aparelho estiver
  # desligado. "Saiu para entrega" perde o sentido em poucas horas.
  @ttl_seconds 4 * 3600
  @jwt_lifetime_seconds 12 * 3600

  @type vapid :: %{public_key: binary(), private_key: binary(), subject: String.t()}
  @type subscription :: %{endpoint: String.t(), p256dh: String.t(), auth: String.t()}

  @doc """
  As chaves VAPID configuradas, já decodificadas, ou `nil` se o push está
  desligado neste servidor.
  """
  @spec vapid() :: vapid() | nil
  def vapid do
    config = Application.get_env(:h_stock, :vapid) || []

    with public when is_binary(public) <- config[:public_key],
         private when is_binary(private) <- config[:private_key],
         subject when is_binary(subject) <- config[:subject],
         {:ok, public_key} <- decode64(public),
         {:ok, private_key} <- decode64(private) do
      %{public_key: public_key, private_key: private_key, subject: subject}
    else
      _ -> nil
    end
  end

  @doc "A chave pública VAPID como o navegador a pede (`applicationServerKey`), ou `nil`."
  @spec public_key() :: String.t() | nil
  def public_key do
    case vapid() do
      nil -> nil
      %{public_key: key} -> encode64(key)
    end
  end

  @doc """
  Gera um par de chaves VAPID novo, em base64url sem preenchimento — o formato
  de `VAPID_PUBLIC_KEY` e `VAPID_PRIVATE_KEY`.
  """
  @spec generate_keys() :: %{public_key: String.t(), private_key: String.t()}
  def generate_keys do
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    %{public_key: encode64(public), private_key: encode64(private)}
  end

  @doc """
  Envia `payload` (já em JSON) para uma inscrição.

  Devolve `:ok` quando o serviço aceitou, `:gone` quando a inscrição não
  existe mais (404/410 — o navegador desinscreveu ou a pessoa limpou os
  dados) e `{:error, motivo}` para o resto.
  """
  @spec deliver(subscription(), binary(), vapid()) :: :ok | :gone | {:error, term()}
  def deliver(subscription, payload, vapid) do
    with {:ok, request} <- request(subscription, payload, vapid) do
      case Req.request(request) do
        {:ok, %{status: status}} when status in 200..299 -> :ok
        {:ok, %{status: status}} when status in [404, 410] -> :gone
        {:ok, %{status: status, body: body}} -> {:error, {:status, status, body}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc """
  A requisição de um envio, pronta para o `Req`: corpo cifrado e os
  cabeçalhos que o protocolo pede (`TTL`, `Urgency`, `Content-Encoding`,
  `Authorization` do VAPID).
  """
  @spec request(subscription(), binary(), vapid()) ::
          {:ok, Req.Request.t()} | {:error, :invalid_subscription_keys}
  def request(subscription, payload, vapid) do
    with {:ok, ua_public} <- decode64(subscription.p256dh),
         {:ok, auth} <- decode64(subscription.auth) do
      request =
        Req.new(
          url: subscription.endpoint,
          method: :post,
          body: encrypt(payload, ua_public, auth),
          headers: [
            {"authorization", vapid_header(subscription.endpoint, vapid)},
            {"content-encoding", "aes128gcm"},
            {"content-type", "application/octet-stream"},
            {"ttl", Integer.to_string(@ttl_seconds)},
            {"urgency", "high"}
          ],
          receive_timeout: 10_000,
          retry: false
        )
        |> Req.merge(Application.get_env(:h_stock, :web_push_req_options, []))

      {:ok, request}
    else
      :error -> {:error, :invalid_subscription_keys}
    end
  end

  @doc """
  Cifra `plaintext` para o navegador dono de `ua_public` (65 bytes, ponto não
  comprimido) e `auth_secret` (16 bytes), no formato `aes128gcm`.

  `opts` existe para o teste com o vetor do RFC 8291: `:as_private` (a chave
  privada descartável do servidor) e `:salt`. Fora do teste, os dois são
  sorteados a cada mensagem — reaproveitá-los quebraria a cifra.
  """
  @spec encrypt(binary(), binary(), binary(), keyword()) :: binary()
  def encrypt(plaintext, ua_public, auth_secret, opts \\ []) do
    {as_public, as_private} =
      case opts[:as_private] do
        nil -> :crypto.generate_key(:ecdh, :prime256v1)
        private -> :crypto.generate_key(:ecdh, :prime256v1, private)
      end

    salt = opts[:salt] || :crypto.strong_rand_bytes(16)

    ecdh_secret = :crypto.compute_key(:ecdh, ua_public, as_private, :prime256v1)

    # RFC 8291 §3.4: o `auth` do navegador entra como salt da primeira
    # extração, amarrando o segredo a esta inscrição.
    key_info = "WebPush: info" <> <<0>> <> ua_public <> as_public
    ikm = hkdf(auth_secret, ecdh_secret, key_info, 32)

    cek = hkdf(salt, ikm, "Content-Encoding: aes128gcm" <> <<0>>, 16)
    nonce = hkdf(salt, ikm, "Content-Encoding: nonce" <> <<0>>, 12)

    # Registro único e último: o delimitador 0x02 fecha a mensagem, sem
    # preenchimento.
    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_128_gcm, cek, nonce, plaintext <> <<2>>, <<>>, true)

    salt <>
      <<@record_size::unsigned-big-32, byte_size(as_public)::8>> <>
      as_public <> ciphertext <> tag
  end

  @doc """
  O cabeçalho `Authorization` do VAPID para o serviço de push de `endpoint`.

  O `aud` do JWT é a origem do serviço (esquema + host + porta), não a URL
  inteira da inscrição.
  """
  @spec vapid_header(String.t(), vapid(), integer()) :: String.t()
  def vapid_header(endpoint, vapid, now \\ System.system_time(:second)) do
    jwt = vapid_jwt(audience(endpoint), vapid, now)
    "vapid t=#{jwt}, k=#{encode64(vapid.public_key)}"
  end

  @doc "O JWT ES256 do VAPID. A assinatura vai crua (`r || s`, 64 bytes), como o JWS manda."
  @spec vapid_jwt(String.t(), vapid(), integer()) :: String.t()
  def vapid_jwt(audience, vapid, now) do
    header = encode64(Jason.encode!(%{typ: "JWT", alg: "ES256"}))

    claims =
      encode64(
        Jason.encode!(%{aud: audience, exp: now + @jwt_lifetime_seconds, sub: vapid.subject})
      )

    signing_input = header <> "." <> claims
    der = :crypto.sign(:ecdsa, :sha256, signing_input, [vapid.private_key, :prime256v1])

    signing_input <> "." <> encode64(der_to_raw(der))
  end

  # O `:crypto` devolve a assinatura ECDSA em DER (`SEQUENCE { r, s }`); o JWS
  # quer os dois inteiros lado a lado, 32 bytes cada.
  defp der_to_raw(der) do
    {:"ECDSA-Sig-Value", r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", der)
    <<r::unsigned-big-256, s::unsigned-big-256>>
  end

  defp audience(endpoint) do
    uri = URI.parse(endpoint)
    default_port = URI.default_port(uri.scheme)
    port = if uri.port && uri.port != default_port, do: ":#{uri.port}", else: ""
    "#{uri.scheme}://#{uri.host}#{port}"
  end

  # HKDF-SHA-256 (RFC 5869) para até 32 bytes de saída: uma extração e um
  # único bloco de expansão.
  defp hkdf(salt, ikm, info, length) when length <= 32 do
    prk = :crypto.mac(:hmac, :sha256, salt, ikm)
    binary_part(:crypto.mac(:hmac, :sha256, prk, info <> <<1>>), 0, length)
  end

  defp encode64(binary), do: Base.url_encode64(binary, padding: false)

  # O navegador manda base64url sem preenchimento, mas variações com `=` ou no
  # alfabeto padrão aparecem em chaves coladas à mão.
  defp decode64(string) do
    string
    |> String.trim()
    |> String.trim_trailing("=")
    |> String.replace(["+", "/"], fn
      "+" -> "-"
      "/" -> "_"
    end)
    |> Base.url_decode64(padding: false)
  end
end
