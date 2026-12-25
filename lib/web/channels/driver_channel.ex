defmodule Web.DriverChannel do
  @moduledoc """
  O celular do entregador manda a posição por aqui (`driver:<id>`, só o
  próprio entregador). O que fazer com ela é do `Core.Tracking`.
  """
  use Phoenix.Channel

  @impl true
  def join("driver:" <> id, _params, %{assigns: %{user: %{id: id, role: :driver}}} = socket),
    do: {:ok, socket}

  def join(_topic, _params, _socket), do: {:error, %{reason: "unauthorized"}}

  @impl true
  def handle_in("position", params, socket) when is_map(params) do
    case Core.Tracking.report_position(socket.assigns.user, params) do
      {:ok, _position} -> {:reply, :ok, socket}
      {:error, :invalid} -> {:reply, {:error, %{reason: "invalid"}}, socket}
    end
  end
end
