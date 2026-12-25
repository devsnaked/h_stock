defmodule Web.OrderControllerTest do
  use Web.ConnCase, async: true

  import Inertia.Testing
  import Core.Fixtures

  alias Core.Inventory.Product
  alias Core.Orders

  describe "registrar pedido" do
    setup %{conn: conn} do
      employee = user_fixture()

      %{
        conn: log_in(conn, employee),
        employee: employee,
        product: product_fixture(price_per_gram: "0.06", stock_grams: 5_000)
      }
    end

    test "converte kg em gramas e aplica o desconto", %{conn: conn, product: product} do
      conn =
        post(conn, ~p"/pedidos", %{
          "payment_method" => "cash",
          "items" => [
            %{
              "product_id" => product.id,
              "batch_id" => batch_of(product).id,
              "quantity" => "1,5",
              "unit" => "kg"
            }
          ],
          "customer_name" => "Seu Zé",
          "discount_type" => "percent",
          "discount_value" => "10"
        })

      assert %{id: id} = redirected_params(conn)
      order = Ash.get!(Orders.Order, id, authorize?: false, load: :items)

      assert [%{grams: grams}] = order.items
      assert Decimal.equal?(grams, 1_500)
      # 1500g x 0,06 = 90,00 - 10% = 81,00
      assert Decimal.equal?(order.subtotal, "90.00")
      assert Decimal.equal?(order.total, "81.00")
      assert order.customer_name == "Seu Zé"

      assert Decimal.equal?(Ash.get!(Product, product.id, authorize?: false).stock_grams, 3_500)
    end

    test "pedido sem itens é recusado", %{conn: conn} do
      conn = post(conn, ~p"/pedidos", %{"payment_method" => "cash", "items" => []})

      assert redirected_to(conn) == ~p"/pedidos/novo"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "ao menos um produto"
    end

    test "item sem lote é recusado", %{conn: conn, product: product} do
      conn =
        post(conn, ~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [%{"product_id" => product.id, "quantity" => "100", "unit" => "g"}]
        })

      assert redirected_to(conn) == ~p"/pedidos/novo"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "lote"
      assert Decimal.equal?(Ash.get!(Product, product.id, authorize?: false).stock_grams, 5_000)
    end

    test "vender de dois lotes gera dois itens com custos diferentes", %{
      conn: conn,
      product: product
    } do
      caro = batch_fixture(product, grams: 1_000, cost_per_gram: "0.05", label: "Caro")

      conn =
        post(conn, ~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [
            %{
              "product_id" => product.id,
              "batch_id" => batch_of(product).id,
              "quantity" => "100",
              "unit" => "g"
            },
            %{
              "product_id" => product.id,
              "batch_id" => caro.id,
              "quantity" => "100",
              "unit" => "g"
            }
          ]
        })

      assert %{id: id} = redirected_params(conn)
      order = Ash.get!(Orders.Order, id, authorize?: false, load: :items)

      assert [_, _] = order.items
      # 100g a 0,02 + 100g a 0,05 (o fixture entra com 0,02 no lote inicial).
      assert Decimal.equal?(order.cost_total, "7.00")
      assert Enum.all?(order.items, & &1.batch_id)
    end

    test "estoque insuficiente volta com o motivo", %{conn: conn, product: product} do
      conn =
        post(conn, ~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [
            %{
              "product_id" => product.id,
              "batch_id" => batch_of(product).id,
              "quantity" => "50",
              "unit" => "kg"
            }
          ]
        })

      assert redirected_to(conn) == ~p"/pedidos/novo"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "insuficiente"
      assert Decimal.equal?(Ash.get!(Product, product.id, authorize?: false).stock_grams, 5_000)
    end

    test "guarda o endereço e o ponto escolhido no mapa", %{conn: conn, product: product} do
      conn =
        post(conn, ~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [
            %{
              "product_id" => product.id,
              "batch_id" => batch_of(product).id,
              "quantity" => "100",
              "unit" => "g"
            }
          ],
          "delivery_address" => "Rua das Flores, 100 - Centro",
          "delivery_lat" => "-23.55052",
          "delivery_lon" => "-46.633308"
        })

      assert %{id: id} = redirected_params(conn)
      order = Ash.get!(Orders.Order, id, authorize?: false)

      assert order.delivery_address == "Rua das Flores, 100 - Centro"
      assert Decimal.equal?(order.delivery_lat, "-23.55052")
      assert Decimal.equal?(order.delivery_lon, "-46.633308")
    end

    test "a venda já sai com entregador quando o balcão escolhe um", %{
      conn: conn,
      product: product
    } do
      driver = driver_fixture(name: "Joana Correia")

      conn =
        post(conn, ~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [
            %{
              "product_id" => product.id,
              "batch_id" => batch_of(product).id,
              "quantity" => "100",
              "unit" => "g"
            }
          ],
          "delivery_address" => "Rua das Flores, 100",
          "driver_id" => driver.id
        })

      assert %{id: id} = redirected_params(conn)
      order = Ash.get!(Orders.Order, id, authorize?: false)

      assert order.driver_id == driver.id
      # Despachado na venda, mas ainda não saiu: quem marca a saída é quem
      # está com a mercadoria.
      assert order.delivery_status == :pending
      assert order.assigned_at
    end

    test "retirada no balcão não guarda endereço", %{conn: conn, product: product} do
      conn =
        post(conn, ~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [
            %{
              "product_id" => product.id,
              "batch_id" => batch_of(product).id,
              "quantity" => "100",
              "unit" => "g"
            }
          ],
          "needs_delivery" => false,
          "delivery_address" => "Rua das Flores, 100"
        })

      assert %{id: id} = redirected_params(conn)
      order = Ash.get!(Orders.Order, id, authorize?: false)

      assert order.delivery_status == :not_required
      refute order.delivery_address
    end
  end

  describe "tela de novo pedido" do
    test "traz os lotes com saldo de cada produto", %{conn: conn} do
      product = product_fixture(stock_grams: 1_000)
      batch_fixture(product, grams: 500, label: "Segundo lote")

      conn = conn |> log_in(user_fixture()) |> get(~p"/pedidos/novo")

      assert inertia_component(conn) == "Orders/New"
      assert %{products: [%{batches: batches}]} = inertia_props(conn)

      assert ["Lote inicial", "Segundo lote"] = Enum.map(batches, & &1.label)
      # O funcionário precisa do lote para vender, mas não do que ele custou.
      refute Enum.any?(batches, &Map.has_key?(&1, :costPerGram))
    end

    test "lote acabado não aparece para vender", %{conn: conn} do
      admin = admin_fixture()
      product = product_fixture(stock_grams: 1_000)
      vazio = batch_fixture(product, grams: 100, label: "Acabou")

      {:ok, _} =
        Core.Inventory.remove_stock(product, Decimal.new(100), vazio.id, %{}, actor: admin)

      conn = conn |> log_in(admin) |> get(~p"/pedidos/novo")

      assert %{products: [%{batches: batches}]} = inertia_props(conn)
      assert ["Lote inicial"] = Enum.map(batches, & &1.label)
    end
  end

  describe "listagem" do
    setup do
      product = product_fixture(stock_grams: 10_000)
      autor = user_fixture()
      colega = user_fixture()
      admin = admin_fixture()

      {:ok, order} =
        Orders.register_order(
          %{items: [sale_item(product, 100)]},
          actor: autor
        )

      %{order: order, autor: autor, colega: colega, admin: admin}
    end

    test "funcionário vê só os próprios pedidos", %{conn: conn, order: order, autor: autor} do
      conn = conn |> log_in(autor) |> get(~p"/pedidos")

      assert inertia_component(conn) == "Orders/Index"
      assert %{orders: [%{id: id}]} = inertia_props(conn)
      assert id == order.id
    end

    test "colega não vê o pedido alheio", %{conn: conn, colega: colega} do
      conn = conn |> log_in(colega) |> get(~p"/pedidos")

      assert %{orders: []} = inertia_props(conn)
    end

    test "admin vê o pedido de todo mundo", %{conn: conn, order: order, admin: admin} do
      conn = conn |> log_in(admin) |> get(~p"/pedidos")

      assert %{orders: [%{id: id}]} = inertia_props(conn)
      assert id == order.id
    end

    test "abrir pedido de outro funcionário devolve para a lista", %{
      conn: conn,
      order: order,
      colega: colega
    } do
      conn = conn |> log_in(colega) |> get(~p"/pedidos/#{order.id}")

      assert redirected_to(conn) == ~p"/pedidos"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "não encontrado"
    end
  end

  describe "busca" do
    setup do
      product = product_fixture(stock_grams: 50_000)
      autor = user_fixture()

      pedido = fn attrs ->
        {:ok, order} =
          Orders.register_order(
            Map.merge(%{items: [sale_item(product, 100)]}, attrs),
            actor: autor
          )

        order
      end

      %{pedido: pedido, autor: autor}
    end

    test "acha pelo nome do cliente", %{conn: conn, pedido: pedido, autor: autor} do
      marta = pedido.(%{customer_name: "Dona Marta"})
      _ze = pedido.(%{customer_name: "Seu Zé"})

      conn = conn |> log_in(autor) |> get(~p"/pedidos?busca=marta")

      assert %{orders: [%{id: id}], search: "marta"} = inertia_props(conn)
      assert id == marta.id
    end

    test "acha pelo endereço e pelo código", %{conn: conn, pedido: pedido, autor: autor} do
      order = pedido.(%{delivery_address: "Rua das Flores, 100 — Centro"})
      conn = log_in(conn, autor)

      assert %{orders: [%{id: achado}]} = inertia_props(get(conn, ~p"/pedidos?busca=flores"))
      assert achado == order.id

      codigo = Orders.code(order)
      assert %{orders: [%{id: achado}]} = inertia_props(get(conn, ~p"/pedidos?busca=#{codigo}"))
      assert achado == order.id
    end

    test "acha pelo entregador", %{conn: conn, pedido: pedido, autor: autor} do
      driver = driver_fixture(name: "Joana Correia")
      order = pedido.(%{customer_name: "Alguém"})
      {:ok, _} = Orders.assign_driver(order, driver.id, actor: autor)
      _outro = pedido.(%{customer_name: "Outro"})

      conn = conn |> log_in(autor) |> get(~p"/pedidos?busca=joana")

      assert %{orders: [%{id: id}]} = inertia_props(conn)
      assert id == order.id
    end

    test "busca sem resultado devolve lista vazia, não erro", %{conn: conn, autor: autor} do
      conn = conn |> log_in(autor) |> get(~p"/pedidos?busca=zzzzz")

      assert %{orders: [], page: %{count: 0}} = inertia_props(conn)
    end

    test "a busca convive com o filtro de entrega", %{conn: conn, pedido: pedido, autor: autor} do
      entregue = pedido.(%{customer_name: "Dona Marta"})
      _na_fila = pedido.(%{customer_name: "Dona Marta"})
      {:ok, _} = Orders.mark_delivered(entregue, actor: autor)

      conn = conn |> log_in(autor) |> get(~p"/pedidos?busca=marta&entrega=entregues")

      assert %{orders: [%{id: id}]} = inertia_props(conn)
      assert id == entregue.id
    end
  end

  describe "paginação" do
    setup do
      product = product_fixture(stock_grams: 100_000)
      autor = user_fixture()

      for _ <- 1..25 do
        {:ok, _} = Orders.register_order(%{items: [sale_item(product, 100)]}, actor: autor)
      end

      %{autor: autor}
    end

    test "a primeira página traz 20 e conta o resto", %{conn: conn, autor: autor} do
      conn = conn |> log_in(autor) |> get(~p"/pedidos")

      assert %{orders: orders, page: page} = inertia_props(conn)
      assert length(orders) == 20
      assert page == %{number: 1, size: 20, count: 25, pages: 2}
    end

    test "a segunda página traz o que sobrou, sem repetir", %{conn: conn, autor: autor} do
      conn = log_in(conn, autor)

      primeira = inertia_props(get(conn, ~p"/pedidos"))
      segunda = inertia_props(get(conn, ~p"/pedidos?pagina=2"))

      assert length(segunda.orders) == 5
      assert segunda.page.number == 2

      ids = fn props -> Enum.map(props.orders, & &1.id) end
      assert ids.(primeira) -- ids.(segunda) == ids.(primeira)
    end

    test "página inválida cai na primeira", %{conn: conn, autor: autor} do
      conn = conn |> log_in(autor) |> get(~p"/pedidos?pagina=abacaxi")

      assert %{page: %{number: 1}} = inertia_props(conn)
    end
  end

  describe "entrega" do
    setup %{conn: conn} do
      employee = user_fixture()
      product = product_fixture(stock_grams: 5_000)

      {:ok, order} =
        Orders.register_order(
          %{items: [sale_item(product, 100)]},
          actor: employee
        )

      %{conn: log_in(conn, employee), employee: employee, order: order}
    end

    test "marca saída e entrega", %{conn: conn, order: order} do
      conn = post(conn, ~p"/pedidos/#{order.id}/entrega/saiu")
      assert redirected_to(conn) == ~p"/pedidos/#{order.id}"

      recarregado = Ash.get!(Orders.Order, order.id, authorize?: false)
      assert recarregado.delivery_status == :out_for_delivery
      assert recarregado.out_for_delivery_at

      conn = post(recycle(conn), ~p"/pedidos/#{order.id}/entrega/entregue")
      assert redirected_to(conn) == ~p"/pedidos/#{order.id}"

      recarregado = Ash.get!(Orders.Order, order.id, authorize?: false)
      assert recarregado.delivery_status == :delivered
      assert recarregado.delivered_at
    end

    test "estágio desconhecido não explode", %{conn: conn, order: order} do
      conn = post(conn, ~p"/pedidos/#{order.id}/entrega/voando")

      assert redirected_to(conn) == ~p"/pedidos/#{order.id}"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "inválido"
    end

    test "pedido de outro funcionário não é alcançável", %{order: order} do
      conn =
        build_conn()
        |> log_in(user_fixture())
        |> post(~p"/pedidos/#{order.id}/entrega/saiu")

      assert redirected_to(conn) == ~p"/pedidos"
      assert Ash.get!(Orders.Order, order.id, authorize?: false).delivery_status == :pending
    end

    test "filtro da lista separa a fila", %{conn: conn, order: order, employee: employee} do
      {:ok, _} = Orders.mark_delivered(order, actor: employee)

      conn = get(conn, ~p"/pedidos?entrega=entregues")
      assert %{orders: [%{id: id}], filters: %{entrega: "entregues"}} = inertia_props(conn)
      assert id == order.id

      conn = get(recycle(conn), ~p"/pedidos?entrega=pendentes")
      assert %{orders: []} = inertia_props(conn)
    end

    test "pedido de retirada nasce fora da fila", %{conn: conn} do
      product = product_fixture(stock_grams: 1_000)

      conn =
        post(conn, ~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [
            %{
              "product_id" => product.id,
              "batch_id" => batch_of(product).id,
              "quantity" => "100",
              "unit" => "g"
            }
          ],
          "needs_delivery" => false
        })

      assert %{id: id} = redirected_params(conn)
      assert Ash.get!(Orders.Order, id, authorize?: false).delivery_status == :not_required
    end
  end

  describe "cancelamento" do
    test "devolve o estoque e marca o pedido", %{conn: conn} do
      employee = user_fixture()
      product = product_fixture(stock_grams: 1_000)

      {:ok, order} =
        Orders.register_order(
          %{items: [sale_item(product, 400)]},
          actor: employee
        )

      conn =
        conn
        |> log_in(employee)
        |> post(~p"/pedidos/#{order.id}/cancelar", %{"reason" => "cliente desistiu"})

      assert redirected_to(conn) == ~p"/pedidos/#{order.id}"
      assert Ash.get!(Orders.Order, order.id, authorize?: false).status == :cancelled
      assert Decimal.equal?(Ash.get!(Product, product.id, authorize?: false).stock_grams, 1_000)
    end
  end

  describe "venda a prazo" do
    setup %{conn: conn} do
      employee = user_fixture()
      product = product_fixture(stock_grams: 5_000)

      %{conn: log_in(conn, employee), employee: employee, product: product}
    end

    defp venda(conn, product, params) do
      post(
        conn,
        ~p"/pedidos",
        Map.merge(
          %{
            "items" => [
              %{
                "product_id" => product.id,
                "batch_id" => batch_of(product).id,
                "quantity" => "100",
                "unit" => "g"
              }
            ],
            "customer_name" => "Dona Marta",
            "payment_method" => "pix"
          },
          params
        )
      )
    end

    defp a_prazo(employee, product, due) do
      {:ok, order} =
        Orders.register_order(
          %{items: [sale_item(product, 100)], customer_name: "Seu Zé", payment_due_on: due},
          actor: employee
        )

      order
    end

    test "registra com o dia combinado", %{conn: conn, product: product} do
      due = Date.add(Core.Clock.today(), 30)

      conn =
        venda(conn, product, %{"on_credit" => true, "payment_due_on" => Date.to_iso8601(due)})

      assert %{id: id} = redirected_params(conn)
      order = Ash.get!(Orders.Order, id, authorize?: false)
      assert order.payment_due_on == due
      assert order.paid_at == nil
    end

    test "à vista ignora a data que ficou no formulário", %{conn: conn, product: product} do
      due = Date.to_iso8601(Date.add(Core.Clock.today(), 30))
      conn = venda(conn, product, %{"on_credit" => false, "payment_due_on" => due})

      assert %{id: id} = redirected_params(conn)
      assert Ash.get!(Orders.Order, id, authorize?: false).payment_due_on == nil
    end

    test "a prazo sem data volta com o motivo e não vende", %{conn: conn, product: product} do
      conn = venda(conn, product, %{"on_credit" => true, "payment_due_on" => ""})

      assert redirected_to(conn) == ~p"/pedidos/novo"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "dia do pagamento"
      assert Decimal.equal?(Ash.get!(Product, product.id, authorize?: false).stock_grams, 5_000)
    end

    test "sem forma de pagamento volta com o motivo e não vende", %{conn: conn, product: product} do
      conn = venda(conn, product, %{"payment_method" => ""})

      assert redirected_to(conn) == ~p"/pedidos/novo"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "forma de pagamento"
      assert Decimal.equal?(Ash.get!(Product, product.id, authorize?: false).stock_grams, 5_000)
    end

    test "o filtro de não pagos traz só o que falta receber, o que vence antes primeiro", %{
      conn: conn,
      employee: employee,
      product: product
    } do
      today = Core.Clock.today()
      depois = a_prazo(employee, product, Date.add(today, 20))
      antes = a_prazo(employee, product, Date.add(today, 5))
      pago = a_prazo(employee, product, Date.add(today, 1))
      pay(pago)
      cancelado = a_prazo(employee, product, Date.add(today, 2))
      {:ok, _} = Orders.cancel_order(cancelado, %{}, actor: employee)

      {:ok, _a_vista} =
        Orders.register_order(%{items: [sale_item(product, 100)]}, actor: employee)

      conn = get(conn, ~p"/pedidos?pagamento=pendente")

      assert %{orders: orders, filters: %{pagamento: "pendente"}} = inertia_props(conn)
      assert Enum.map(orders, & &1.id) == [antes.id, depois.id]
    end
  end

  describe "edição" do
    setup %{conn: conn} do
      employee = user_fixture()
      product = product_fixture(stock_grams: 5_000)

      {:ok, order} =
        Orders.register_order(
          %{
            items: [sale_item(product, 100)],
            customer_name: "Dona Marta",
            delivery_status: :pending,
            delivery_address: "Rua A, 1"
          },
          actor: employee
        )

      %{conn: log_in(conn, employee), employee: employee, order: order, product: product}
    end

    test "abre o formulário e salva", %{conn: conn, order: order} do
      assert inertia_component(get(conn, ~p"/pedidos/#{order.id}/editar")) == "Orders/Edit"

      due = Date.add(Core.Clock.today(), 7)

      conn =
        put(conn, ~p"/pedidos/#{order.id}", %{
          "customer_name" => "Dona Rita",
          "note" => "",
          "delivery_address" => "Rua B, 2",
          "delivery_lat" => "-23.5",
          "delivery_lon" => "-46.6",
          "on_credit" => true,
          "payment_due_on" => Date.to_iso8601(due)
        })

      assert redirected_to(conn) == ~p"/pedidos/#{order.id}"
      order = Ash.get!(Orders.Order, order.id, authorize?: false)
      assert order.customer_name == "Dona Rita"
      assert order.delivery_address == "Rua B, 2"
      assert Decimal.equal?(order.delivery_lat, "-23.5")
      assert order.payment_due_on == due
    end

    test "retirada ignora endereço e conta paga ignora pagamento", %{
      conn: conn,
      employee: employee,
      product: product
    } do
      {:ok, order} =
        Orders.register_order(
          %{
            items: [sale_item(product, 100)],
            customer_name: "Seu Zé",
            delivery_status: :not_required,
            payment_due_on: Date.add(Core.Clock.today(), 3)
          },
          actor: employee
        )

      order = pay(order)

      conn =
        put(conn, ~p"/pedidos/#{order.id}", %{
          "customer_name" => "Seu Zé",
          "note" => "pagou no pix",
          "delivery_address" => "Rua C, 3",
          "on_credit" => false
        })

      assert redirected_to(conn) == ~p"/pedidos/#{order.id}"
      saved = Ash.get!(Orders.Order, order.id, authorize?: false)
      assert saved.note == "pagou no pix"
      assert saved.delivery_address == nil
      assert saved.payment_due_on == order.payment_due_on
    end

    test "quem editou só aparece para o admin", %{conn: conn, order: order} do
      put(conn, ~p"/pedidos/#{order.id}", %{"customer_name" => "Dona Rita"})

      props = inertia_props(get(conn, ~p"/pedidos/#{order.id}"))
      refute Map.has_key?(props.order, :editedAt)
      refute Map.has_key?(props.order, :editedByName)

      admin_conn = log_in(build_conn(), admin_fixture())
      admin_props = inertia_props(get(admin_conn, ~p"/pedidos/#{order.id}"))
      assert admin_props.order.editedAt
      assert admin_props.order.editedByName
    end

    test "o entregador não chega à edição", %{employee: employee, order: order} do
      driver = driver_fixture()
      {:ok, order} = Orders.assign_driver(order, driver.id, actor: employee)

      build_conn()
      |> log_in(driver)
      |> put(~p"/pedidos/#{order.id}", %{"customer_name" => "Outro"})

      assert Ash.get!(Orders.Order, order.id, authorize?: false).customer_name == "Dona Marta"
    end

    test "itens: muda o peso em kg, inclui produto e o estoque acompanha", %{
      conn: conn,
      order: order,
      product: product
    } do
      outro = product_fixture(stock_grams: 1_000)
      [item] = Ash.load!(order, :items, authorize?: false).items

      props = inertia_props(get(conn, ~p"/pedidos/#{order.id}/editar"))
      assert Enum.any?(props.products, &(&1.id == outro.id))

      conn =
        put(conn, ~p"/pedidos/#{order.id}", %{
          "customer_name" => "Dona Marta",
          "delivery_address" => "Rua A, 1",
          "items" => [
            %{"id" => item.id, "quantity" => "0,4", "unit" => "kg"},
            %{
              "product_id" => outro.id,
              "batch_id" => batch_of(outro).id,
              "quantity" => "250",
              "unit" => "g"
            }
          ]
        })

      assert redirected_to(conn) == ~p"/pedidos/#{order.id}"
      edited = Ash.get!(Orders.Order, order.id, authorize?: false, load: :items)
      assert length(edited.items) == 2
      assert Decimal.equal?(Ash.get!(Product, product.id, authorize?: false).stock_grams, 4_600)
      assert Decimal.equal?(Ash.get!(Product, outro.id, authorize?: false).stock_grams, 750)
    end

    test "itens sem saldo voltam com o motivo no formulário", %{conn: conn, order: order} do
      [item] = Ash.load!(order, :items, authorize?: false).items

      conn =
        put(conn, ~p"/pedidos/#{order.id}", %{
          "items" => [%{"id" => item.id, "quantity" => "50", "unit" => "kg"}]
        })

      assert redirected_to(conn) == ~p"/pedidos/#{order.id}/editar"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "estoque insuficiente"
    end
  end

  describe "venda pelo custo" do
    setup do
      product = product_fixture(price_per_gram: "0.10", stock_grams: 1_000, cost_per_gram: "0.04")

      item = %{
        "product_id" => product.id,
        "batch_id" => batch_of(product).id,
        "quantity" => "100",
        "unit" => "g",
        "at_cost" => true
      }

      %{product: product, item: item}
    end

    test "quem gerencia o estoque registra a linha pelo custo", %{conn: conn, item: item} do
      conn =
        conn
        |> log_in(user_fixture(can_manage_stock: true))
        |> post(~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [item]
        })

      assert %{id: id} = redirected_params(conn)
      order = Ash.get!(Orders.Order, id, authorize?: false, load: :items)
      assert [%{at_cost: true}] = order.items
      assert Decimal.equal?(order.total, "4.00")
    end

    test "o balconista vende pelo custo, mas não escolhe preço nem mandando à mão", %{
      conn: conn,
      item: item,
      product: product
    } do
      conn = log_in(conn, user_fixture())

      assert %{id: _} =
               redirected_params(
                 post(conn, ~p"/pedidos", %{
                   "customer_name" => "Cliente Balcão",
                   "payment_method" => "cash",
                   "items" => [item]
                 })
               )

      priced = Map.merge(item, %{"at_cost" => false, "price" => "70,00", "price_unit" => "kg"})

      refute redirected_params(
               post(conn, ~p"/pedidos", %{
                 "customer_name" => "Cliente Balcão",
                 "payment_method" => "cash",
                 "items" => [priced]
               })
             )[:id]

      assert Decimal.equal?(Ash.get!(Product, product.id, authorize?: false).stock_grams, 900)
    end

    test "o preço escolhido chega na unidade do produto e respeita a faixa", %{
      conn: conn,
      item: item
    } do
      conn = log_in(conn, user_fixture(can_manage_stock: true))
      item = Map.merge(item, %{"at_cost" => false, "price" => "70,00", "price_unit" => "kg"})

      created =
        post(conn, ~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [item]
        })

      assert %{id: id} = redirected_params(created)
      [line] = Ash.get!(Orders.Order, id, authorize?: false, load: :items).items
      assert Decimal.equal?(line.price_per_gram, "0.07")

      refused =
        post(conn, ~p"/pedidos", %{
          "customer_name" => "Cliente Balcão",
          "payment_method" => "cash",
          "items" => [%{item | "price" => "120,00"}]
        })

      assert redirected_to(refused) == ~p"/pedidos/novo"

      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~
               "entre R$ 40,00/kg e R$ 100,00/kg"
    end
  end

  describe "filtros da lista" do
    setup do
      joana = user_fixture(name: "Joana")
      pedro = user_fixture(name: "Pedro")
      gerente = user_fixture(can_manage_orders: true)
      bruno = driver_fixture(name: "Bruno")
      cafe = product_fixture(name: "Café", stock_grams: 10_000)
      cha = product_fixture(name: "Chá", stock_grams: 10_000)
      today = Core.Clock.today()

      venda = fn actor, product, attrs ->
        {:ok, order} =
          Orders.register_order(Map.merge(%{items: [sale_item(product, 100)]}, attrs),
            actor: actor
          )

        order
      end

      a_vista = venda.(joana, cafe, %{})
      a_prazo = venda.(joana, cha, %{customer_name: "Zé", payment_due_on: Date.add(today, 5)})
      vencido = venda.(pedro, cafe, %{customer_name: "Ana", payment_due_on: today})
      pago = venda.(pedro, cha, %{customer_name: "Lia", payment_due_on: today})
      pay(pago, actor: gerente)
      cancelado = venda.(pedro, cafe, %{})
      {:ok, _} = Orders.cancel_order(cancelado, %{}, actor: pedro)
      {:ok, _} = Orders.assign_driver(a_vista, bruno.id, actor: joana)

      Core.Repo.query!("update orders set payment_due_on = ? where id = ?", [
        Date.to_iso8601(Date.add(today, -3)),
        vencido.id
      ])

      %{
        gerente: gerente,
        joana: joana,
        bruno: bruno,
        cafe: cafe,
        ids: %{
          a_vista: a_vista.id,
          a_prazo: a_prazo.id,
          vencido: vencido.id,
          pago: pago.id,
          cancelado: cancelado.id
        }
      }
    end

    defp ids(conn, query) do
      conn
      |> get("/pedidos?" <> query)
      |> inertia_props()
      |> Map.fetch!(:orders)
      |> MapSet.new(& &1.id)
    end

    test "situação, pagamento, vendedor, entregador e produto", %{
      conn: conn,
      gerente: gerente,
      joana: joana,
      bruno: bruno,
      cafe: cafe,
      ids: ids
    } do
      conn = log_in(conn, gerente)

      assert ids(conn, "situacao=cancelados") == MapSet.new([ids.cancelado])
      assert ids(conn, "pagamento=a-vista") == MapSet.new([ids.a_vista])
      assert ids(conn, "pagamento=pendente") == MapSet.new([ids.a_prazo, ids.vencido])
      assert ids(conn, "pagamento=vencidos") == MapSet.new([ids.vencido])
      assert ids(conn, "pagamento=pagos") == MapSet.new([ids.pago])
      assert ids(conn, "vendedor=#{joana.id}") == MapSet.new([ids.a_vista, ids.a_prazo])
      assert ids(conn, "entregador=#{bruno.id}") == MapSet.new([ids.a_vista])

      assert ids(conn, "produto=#{cafe.id}") ==
               MapSet.new([ids.a_vista, ids.vencido, ids.cancelado])

      # Filtros se somam.
      assert ids(conn, "produto=#{cafe.id}&situacao=concluidos&vendedor=#{joana.id}") ==
               MapSet.new([ids.a_vista])
    end

    test "cliente: pelo cadastro, com quanto ele deve", %{
      conn: conn,
      gerente: gerente,
      joana: joana,
      cafe: cafe,
      ids: ids
    } do
      # "ze" é o "Zé" já cadastrado: a venda não cria outro cliente.
      {:ok, outro} =
        Orders.register_order(
          %{
            items: [sale_item(cafe, 100)],
            customer_name: "ze",
            payment_due_on: Date.add(Core.Clock.today(), 2)
          },
          actor: joana
        )

      a_prazo = Ash.get!(Orders.Order, ids.a_prazo, authorize?: false)
      assert outro.customer_id == a_prazo.customer_id
      assert outro.customer_name == "Zé"

      conn = log_in(conn, gerente)

      assert ids(conn, "cliente=#{a_prazo.customer_id}") == MapSet.new([ids.a_prazo, outro.id])
      assert ids(conn, "cliente=nao-e-uuid") |> MapSet.size() == 6

      devido =
        [a_prazo, outro]
        |> Orders.sum_balance()
        |> Decimal.to_float()

      props =
        inertia_props(get(conn, "/pedidos?cliente=#{a_prazo.customer_id}&pagamento=pendente"))

      assert props.owed == %{orders: 2, total: devido}
      assert props.filters.cliente == a_prazo.customer_id

      # O vencido primeiro, depois quem deve, quem quitou no fim.
      assert [
               %{name: "Ana", overdueOrders: 1},
               %{name: "Zé", openOrders: 2, overdueOrders: 0},
               %{name: "Lia", openOrders: 0}
             ] = props.options.customers

      assert inertia_props(get(conn, "/pedidos?cliente=#{a_prazo.customer_id}")).owed == nil
    end

    test "período pelo dia da loja, e valor que não existe é ignorado", %{
      conn: conn,
      gerente: gerente,
      ids: ids
    } do
      conn = log_in(conn, gerente)
      today = Date.to_iso8601(Core.Clock.today())
      ontem = Date.to_iso8601(Date.add(Core.Clock.today(), -1))

      assert MapSet.size(ids(conn, "de=#{today}&ate=#{today}")) == 5
      assert ids(conn, "de=#{ontem}&ate=#{ontem}") == MapSet.new()
      assert MapSet.size(ids(conn, "situacao=talvez&produto=nao-e-uuid")) == 5
    end

    test "pago e depois cancelado não conta como pago", %{conn: conn, gerente: gerente, ids: ids} do
      pago = Ash.get!(Orders.Order, ids.pago, authorize?: false)
      {:ok, _} = Orders.cancel_order(pago, %{}, actor: gerente)

      assert ids(log_in(conn, gerente), "pagamento=pagos") == MapSet.new()
    end

    test "quem gerencia pedidos vê quem vendeu cada um", %{
      conn: conn,
      gerente: gerente,
      ids: ids
    } do
      orders = inertia_props(get(log_in(conn, gerente), ~p"/pedidos")).orders
      vendedor = Map.new(orders, &{&1.id, &1.userName})

      assert vendedor[ids.a_vista] == "Joana"
      assert vendedor[ids.pago] == "Pedro"
    end

    test "funcionário comum não filtra por vendedor: vê os seus", %{
      conn: conn,
      joana: joana,
      ids: ids
    } do
      outro = user_fixture()
      conn = log_in(conn, joana)

      assert ids(conn, "vendedor=#{outro.id}") == MapSet.new([ids.a_vista, ids.a_prazo])
      assert %{options: %{sellers: []}} = inertia_props(get(conn, ~p"/pedidos"))
    end
  end
end
