defmodule Web.OrderReceiptControllerTest do
  use Web.ConnCase, async: true

  import Inertia.Testing
  import Core.Fixtures

  alias Core.Orders

  @pdf "%PDF-1.4\n%%EOF"

  setup %{conn: conn} do
    seller = user_fixture()
    manager = user_fixture(can_manage_orders: true)

    {:ok, order} =
      Orders.register_order(%{items: [sale_item(product_fixture(), 100)]}, actor: seller)

    %{conn: conn, seller: seller, manager: manager, order: order}
  end

  defp upload(content, filename) do
    path = Path.join(System.tmp_dir!(), "receipt-#{System.unique_integer([:positive])}")
    File.write!(path, content)
    on_exit(fn -> File.rm(path) end)
    %Plug.Upload{path: path, filename: filename, content_type: "text/html"}
  end

  test "o gestor anexa pela tela e abre o arquivo com o tipo detectado", %{
    conn: conn,
    manager: manager,
    order: order
  } do
    conn = log_in(conn, manager)

    conn = post(conn, ~p"/pedidos/#{order.id}/comprovantes", %{"file" => upload(@pdf, "pix.pdf")})
    assert redirected_to(conn) == ~p"/pedidos/#{order.id}"

    conn = get(recycle(conn), ~p"/pedidos/#{order.id}")
    assert [%{id: receipt_id, filename: "pix.pdf"}] = inertia_props(conn).order.receipts

    conn = get(recycle(conn), ~p"/pedidos/#{order.id}/comprovantes/#{receipt_id}")
    assert response(conn, 200) == @pdf
    assert response_content_type(conn, :pdf) =~ "application/pdf"
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "inline"
  end

  test "para quem não gerencia pedidos, o comprovante não sai do servidor", %{
    conn: conn,
    seller: seller,
    manager: manager,
    order: order
  } do
    {:ok, receipt} =
      Orders.attach_receipt(%{order_id: order.id, filename: "pix.pdf", content: @pdf},
        actor: manager
      )

    conn = log_in(conn, seller)

    conn = get(conn, ~p"/pedidos/#{order.id}")
    refute Map.has_key?(inertia_props(conn).order, :receipts)

    conn = get(recycle(conn), ~p"/pedidos/#{order.id}/comprovantes/#{receipt.id}")
    assert redirected_to(conn) == ~p"/pedidos/#{order.id}"

    conn = delete(recycle(conn), ~p"/pedidos/#{order.id}/comprovantes/#{receipt.id}")
    assert redirected_to(conn) == ~p"/pedidos/#{order.id}"
    assert {:ok, _} = Orders.receipt_file(order.id, receipt.id, actor: manager)
  end

  test "a prazo, o valor do comprovante abate o restante; o último tira da lista de não pagos",
       %{conn: conn, seller: seller, manager: manager} do
    product = product_fixture(price_per_gram: "5", stock_grams: 1_000)

    {:ok, order} =
      Orders.register_order(
        %{
          items: [sale_item(product, 100)],
          customer_name: "Dona Marta",
          payment_due_on: Core.Clock.today()
        },
        actor: seller
      )

    path = ~p"/pedidos/#{order.id}/comprovantes"

    # R$ 500,00 a prazo; o cliente pagou R$ 200,00.
    conn =
      conn
      |> log_in(manager)
      |> post(path, %{"file" => upload(@pdf, "pix.pdf"), "amount" => "200,00"})

    assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "R$ 200,00"

    props = inertia_props(get(recycle(conn), ~p"/pedidos/#{order.id}"))
    assert props.order.amountReceived == 200.0
    assert props.order.balanceDue == 300.0
    assert props.order.paidAt == nil
    assert [%{amount: 200.0}] = props.order.receipts

    # Mais do que falta volta com o motivo e não anexa.
    conn = post(recycle(conn), path, %{"file" => upload(@pdf, "pix.pdf"), "amount" => "300,01"})
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "passa do que falta"

    conn = post(recycle(conn), path, %{"file" => upload(@pdf, "pix2.pdf"), "amount" => "300,00"})

    props = inertia_props(get(recycle(conn), ~p"/pedidos/#{order.id}"))
    assert props.order.balanceDue == 0.0
    assert props.order.paidAt
    assert length(props.order.receipts) == 2

    assert %{orders: []} = inertia_props(get(recycle(conn), ~p"/pedidos?pagamento=pendente"))
  end
end
