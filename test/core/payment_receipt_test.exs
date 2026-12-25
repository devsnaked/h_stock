defmodule Core.PaymentReceiptTest do
  use Core.DataCase, async: false

  import Core.Fixtures

  alias Core.Audit.Entry
  alias Core.Orders
  alias Core.Orders.PaymentReceipt

  @pdf "%PDF-1.4\n1 0 obj << >> endobj\n%%EOF"
  @png <<0x89, "PNG\r\n", 0x1A, "\n", 0, 0, 0, 13, "IHDR">>

  setup do
    seller = user_fixture()

    {:ok, order} =
      Orders.register_order(%{items: [sale_item(product_fixture(), 100)]}, actor: seller)

    %{seller: seller, order: order, manager: user_fixture(can_manage_orders: true)}
  end

  defp attach(order, actor, content, filename \\ "pix.pdf") do
    Orders.attach_receipt(%{order_id: order.id, filename: filename, content: content},
      actor: actor
    )
  end

  test "o gestor anexa; o tipo sai dos bytes e o arquivo volta inteiro", %{
    order: order,
    manager: manager
  } do
    # Nome e extensão mentem; quem decide são os bytes.
    {:ok, receipt} = attach(order, manager, @png, "C:\\fotos\\comprovante.pdf")

    assert receipt.content_type == "image/png"
    assert receipt.size == byte_size(@png)
    assert receipt.filename == "comprovante.pdf"

    assert {:ok, file} = Orders.receipt_file(order.id, receipt.id, actor: manager)
    assert file.content == @png
    assert file.content_type == "image/png"

    # A leitura normal não traz o conteúdo.
    [listed] = Ash.read!(PaymentReceipt, actor: manager)
    assert %Ash.NotLoaded{} = listed.content
  end

  test "recusa o que não é foto nem PDF, e o que passa do limite", %{
    order: order,
    manager: manager
  } do
    assert {:error, error} =
             attach(order, manager, "<html><script>alert(1)</script></html>", "a.jpg")

    assert Exception.message(error) =~ "envie uma foto"

    too_big = @pdf <> :binary.copy("0", PaymentReceipt.max_bytes())
    assert {:error, error} = attach(order, manager, too_big)
    assert Exception.message(error) =~ "passa de"

    assert Ash.read!(PaymentReceipt, authorize?: false) == []
  end

  test "só o admin e quem gerencia pedidos anexam, abrem e removem", %{
    order: order,
    seller: seller,
    manager: manager
  } do
    # Quem registrou a venda alcança o pedido, mas não o comprovante.
    assert {:error, %Ash.Error.Forbidden{}} = attach(order, seller, @pdf)
    assert {:error, %Ash.Error.Forbidden{}} = attach(order, driver_fixture(), @pdf)
    assert {:ok, _} = attach(order, admin_fixture(), @pdf)

    {:ok, receipt} = attach(order, manager, @pdf)

    assert Orders.receipt_file(order.id, receipt.id, actor: seller) == :error
    assert {:error, %Ash.Error.Forbidden{}} = Orders.remove_receipt(receipt, actor: seller)

    # O id de outro pedido na URL não abre o comprovante.
    {:ok, other} =
      Orders.register_order(%{items: [sale_item(product_fixture(), 100)]}, actor: seller)

    assert Orders.receipt_file(other.id, receipt.id, actor: manager) == :error
  end

  test "anexar e remover ficam no log do pedido, com quem fez", %{order: order, manager: manager} do
    {:ok, receipt} = attach(order, manager, @pdf, "pix do Zé.pdf")
    :ok = Orders.remove_receipt(receipt, actor: manager)

    assert Ash.read!(PaymentReceipt, authorize?: false) == []

    entries =
      Entry
      |> Ash.read!(authorize?: false)
      |> Enum.filter(&(&1.action in [:order_receipt_attached, :order_receipt_removed]))
      |> Enum.sort_by(& &1.inserted_at, DateTime)

    assert [
             %{action: :order_receipt_attached, subject_id: id, user_id: user_id} = attached,
             %{action: :order_receipt_removed, details: details} = removed
           ] = entries

    assert id == order.id
    assert user_id == manager.id
    assert attached.summary =~ "pix do Zé.pdf"
    assert removed.summary =~ "Comprovante removido: pix do Zé.pdf"
    assert details["content_type"] == "application/pdf"
  end
end
