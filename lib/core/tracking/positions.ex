defmodule Core.Tracking.Positions do
  @moduledoc """
  A última posição de cada entregador, em memória (ETS).

  Só a última: é o que a página do cliente precisa, e guardar trajeto seria
  guardar por onde a pessoa anda sem que ninguém tenha pedido isso. O
  processo só é dono da tabela; leitura e escrita vão direto nela.
  """
  use GenServer

  @table __MODULE__

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @spec put(String.t(), map()) :: true
  def put(driver_id, position), do: :ets.insert(@table, {driver_id, position})

  @spec get(String.t()) :: map() | nil
  def get(driver_id) do
    case :ets.lookup(@table, driver_id) do
      [{_id, position}] -> position
      [] -> nil
    end
  end

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, nil}
  end
end
