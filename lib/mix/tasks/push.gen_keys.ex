defmodule Mix.Tasks.Push.GenKeys do
  @shortdoc "Gera um par de chaves VAPID para o Web Push"

  @moduledoc """
  Gera um par de chaves VAPID (P-256) novo e imprime no formato do
  `.env.prod`:

      mix push.gen_keys
      mix push.gen_keys mailto:contato@exemplo.com.br

  O argumento opcional é o `VAPID_SUBJECT` — um `mailto:` ou uma URL
  `https://` de contato, que os serviços de push usam para falar com quem
  envia. Sem ele sai um exemplo para trocar.

  Gere **uma vez por servidor** e guarde: trocar as chaves invalida todos os
  aparelhos inscritos, e cada pessoa precisa ligar as notificações de novo.
  Não sobe nada nem lê o banco.
  """
  use Mix.Task

  alias Core.Notifications.WebPush

  @impl Mix.Task
  def run(args) do
    subject = List.first(args) || "mailto:contato@exemplo.com.br"

    unless String.starts_with?(subject, ["mailto:", "https://"]) do
      Mix.raise("O subject precisa começar com mailto: ou https:// (recebido: #{subject})")
    end

    %{public_key: public, private_key: private} = WebPush.generate_keys()

    Mix.shell().info("""
    VAPID_PUBLIC_KEY=#{public}
    VAPID_PRIVATE_KEY=#{private}
    VAPID_SUBJECT=#{subject}\
    """)
  end
end
