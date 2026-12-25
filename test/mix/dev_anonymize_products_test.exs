defmodule Mix.Tasks.Dev.AnonymizeProductsTest do
  use Core.DataCase, async: false

  import Core.Fixtures

  alias Core.Audit.Entry
  alias Core.Inventory
  alias Core.Orders

  setup do
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
  end

  test "o nome real some de todo lugar para onde foi copiado, e só ele" do
    admin = admin_fixture()
    # "Sal" está dentro de "Saldo inicial", frase do log do próprio cadastro.
    sal = product_fixture(name: "Sal")
    cafe = product_fixture(name: "Café", batch_label: "café da feira")

    {:ok, order} =
      Orders.register_order(
        %{note: "cliente quer o Café moído", items: [sale_item(cafe, 100)]},
        actor: admin
      )

    {:ok, _} =
      Orders.edit_order(order, %{items: [%{id: hd(order.items).id, grams: 200}]}, actor: admin)

    # Renomeado depois da venda: o item e o log guardam o nome antigo.
    {:ok, _} = Inventory.update_product(cafe, %{name: "Café Especial"}, actor: admin)

    Mix.Tasks.Dev.AnonymizeProducts.run([])

    novo = fn product -> Inventory.get_product!(product.id, authorize?: false).name end
    assert Enum.sort([novo.(sal), novo.(cafe)]) == ["Produto 01", "Produto 02"]

    [item] = Ash.read!(Core.Orders.OrderItem, authorize?: false)
    assert item.product_name == novo.(cafe)
    assert item.batch_label == "#{novo.(cafe)} da feira"
    assert batch_of(cafe).label == "#{novo.(cafe)} da feira"

    assert Orders.get_order!(order.id, authorize?: false).note ==
             "cliente quer o #{novo.(cafe)} moído"

    log = Ash.read!(Entry, authorize?: false)

    texto =
      Enum.map_join(log, "\n", &"#{&1.subject_label} #{&1.summary} #{Jason.encode!(&1.details)}")

    refute texto =~ ~r/caf[eé]|\bsal\b/iu
    assert texto =~ "Saldo inicial"
    assert texto =~ "Nome alterado de #{novo.(cafe)} para #{novo.(cafe)}"

    # Rodar de novo não muda nada: mesma ordem, mesmos nomes.
    Mix.Tasks.Dev.AnonymizeProducts.run([])
    assert Enum.sort([novo.(sal), novo.(cafe)]) == ["Produto 01", "Produto 02"]
  end
end
