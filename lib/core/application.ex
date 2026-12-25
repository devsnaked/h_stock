defmodule Core.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      Web.Telemetry,
      Core.Repo,
      {DNSCluster, query: Application.get_env(:h_stock, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Core.PubSub},
      # Última posição de cada entregador, para o link de acompanhamento.
      Core.Tracking.Positions,
      # Envios de Web Push (`Core.Notifications.notify_user/2`): rodam fora de
      # quem pediu o aviso, e um envio que falha não derruba nada.
      {Task.Supervisor, name: Core.Notifications.TaskSupervisor},
      # Start to serve requests, typically the last entry
      Web.Endpoint,
      {AshAuthentication.Supervisor, [otp_app: :h_stock]}
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Core.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    Web.Endpoint.config_change(changed, removed)
    :ok
  end
end
