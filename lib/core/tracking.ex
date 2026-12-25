defmodule Core.Tracking do
  @moduledoc """
  Acompanhamento da entrega em tempo real: o link público do cliente e a
  posição do entregador.

  **A posição não é dado do pedido, é um sinal.** O celular do entregador
  manda o GPS a cada poucos segundos (`report_position/2`, pelo
  `Web.DriverChannel`); guardamos só a última, em memória
  (`Core.Tracking.Positions`), e a repassamos na hora pelo PubSub. Não existe
  histórico de trajeto, e reiniciar o servidor só apaga um ponto que o
  próximo envio repõe.

  **Quem vê a posição é o pedido a caminho.** O link (`/acompanhar/<token>`)
  só assina o tópico do entregador enquanto o pedido dele está
  `:out_for_delivery`; entregue, cancelado ou reaberto, a página mostra o
  estágio e mais nada. Ver `Web.TrackingChannel`.

  Tópicos do `Core.PubSub`:

    * `order_topic/1` — o estágio da entrega mudou (`{:delivery_changed, id}`);
    * `driver_topic/1` — nova posição do entregador (`{:position, map}`);
    * `user_topic/1` — avisos para uma pessoa da equipe
      (`{:order_out_for_delivery, map}`).
  """

  require Ash.Query

  alias Core.Orders.Order
  alias Core.Tracking.Positions

  # Posição mais velha que isso não é "onde ele está": a página diz que o
  # sinal caiu em vez de mostrar um ponto parado como se fosse agora.
  @stale_after_seconds 30 * 60

  def order_topic(order_id), do: "tracking:order:#{order_id}"
  def driver_topic(driver_id), do: "tracking:driver:#{driver_id}"
  def user_topic(user_id), do: "notify:user:#{user_id}"

  @doc "Caminho do link público. O endereço completo é montado por quem exibe."
  def path(%{tracking_token: token}) when is_binary(token), do: "/acompanhar/#{token}"
  def path(_order), do: nil

  @doc """
  Guarda e repassa a posição que o celular do entregador mandou.

  Coordenada fora do planeta, precisão negativa ou campo que não é número é
  recusado — é o navegador de alguém mandando, e o que passa daqui vai direto
  para a tela do cliente.
  """
  @spec report_position(Core.Accounts.User.t(), map()) :: {:ok, map()} | {:error, :invalid}
  def report_position(%{role: :driver, id: driver_id}, params) do
    with {:ok, lat} <- number(params["lat"], -90, 90),
         {:ok, lon} <- number(params["lon"], -180, 180),
         {:ok, accuracy} <- optional(params["accuracy"], 0, 100_000),
         {:ok, heading} <- optional(params["heading"], 0, 360),
         {:ok, speed} <- optional(params["speed"], 0, 200) do
      position = %{
        lat: lat,
        lon: lon,
        accuracy: accuracy,
        heading: heading,
        speed: speed,
        at: DateTime.utc_now()
      }

      Positions.put(driver_id, position)
      Phoenix.PubSub.broadcast(Core.PubSub, driver_topic(driver_id), {:position, position})
      {:ok, position}
    end
  end

  def report_position(_user, _params), do: {:error, :invalid}

  @doc "A última posição do entregador, se for recente."
  @spec last_position(String.t() | nil) :: map() | nil
  def last_position(nil), do: nil

  def last_position(driver_id) do
    case Positions.get(driver_id) do
      %{at: at} = position ->
        if DateTime.diff(DateTime.utc_now(), at) <= @stale_after_seconds, do: position

      nil ->
        nil
    end
  end

  @doc """
  O pedido do link público. Sem ator de propósito: quem tem o token é o
  cliente, e o token é a autorização — 192 bits aleatórios, não um id.
  """
  @spec order_by_token(String.t()) :: {:ok, Order.t()} | :error
  def order_by_token(token) when is_binary(token) and byte_size(token) >= 20 do
    Order
    |> Ash.Query.filter(tracking_token == ^token)
    |> Ash.Query.load(:driver)
    |> Ash.read_one(authorize?: false)
    |> case do
      {:ok, %Order{} = order} -> {:ok, order}
      _ -> :error
    end
  end

  def order_by_token(_token), do: :error

  @doc """
  O que a página do cliente mostra. Só o necessário: código, estágio, horas,
  primeiro nome do entregador, o ponto de entrega (que é dele) e a posição —
  esta só enquanto o pedido está a caminho.
  """
  @spec public_view(Order.t()) :: map()
  def public_view(%Order{} = order) do
    stage = stage(order)

    %{
      code: Core.Orders.code(order),
      stage: stage,
      driver_name: first_name(order.driver),
      destination: destination(order),
      out_for_delivery_at: order.out_for_delivery_at,
      delivered_at: order.delivered_at,
      position: if(stage == :on_the_way, do: last_position(order.driver_id))
    }
  end

  @doc "O estágio como o cliente o entende."
  def stage(%Order{status: :cancelled}), do: :cancelled
  def stage(%Order{delivery_status: :delivered}), do: :delivered
  def stage(%Order{delivery_status: :out_for_delivery}), do: :on_the_way
  def stage(%Order{}), do: :preparing

  defp destination(%{delivery_lat: %Decimal{} = lat, delivery_lon: %Decimal{} = lon}),
    do: %{lat: Decimal.to_float(lat), lon: Decimal.to_float(lon)}

  defp destination(_order), do: nil

  defp first_name(%{name: name}) when is_binary(name),
    do: name |> String.split() |> List.first()

  defp first_name(_driver), do: nil

  defp number(value, min, max) when is_number(value) and value >= min and value <= max,
    do: {:ok, value / 1}

  defp number(_value, _min, _max), do: {:error, :invalid}

  defp optional(nil, _min, _max), do: {:ok, nil}
  defp optional(value, min, max), do: number(value, min, max)
end
