defmodule Core.Notifications.Validations.PushKeys do
  @moduledoc """
  As chaves da inscrição precisam ser as que a cifra do push usa: `p256dh` um
  ponto P-256 não comprimido (65 bytes, começando em `0x04`) e `auth` 16
  bytes, ambos em base64url. Chave errada aceita aqui viraria uma mensagem
  que nunca decifra — e nenhum erro em lugar nenhum.
  """
  use Ash.Resource.Validation

  @impl true
  def validate(changeset, _opts, _context) do
    with :ok <- check(changeset, :p256dh, &match?(<<4, _::binary-size(64)>>, &1)) do
      check(changeset, :auth, &(byte_size(&1) == 16))
    end
  end

  defp check(changeset, field, valid?) do
    value = Ash.Changeset.get_attribute(changeset, field)

    with true <- is_binary(value),
         {:ok, bytes} <- Base.url_decode64(String.trim_trailing(value, "="), padding: false),
         true <- valid?.(bytes) do
      :ok
    else
      _ -> {:error, field: field, message: "chave inválida"}
    end
  end
end
