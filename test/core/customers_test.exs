defmodule Core.CustomersTest do
  use Core.DataCase, async: true

  import Core.Fixtures

  alias Core.Orders
  alias Core.Orders.Customer

  defp sell(actor, product, attrs) do
    Orders.register_order(Map.merge(%{items: [sale_item(product, 100)]}, attrs), actor: actor)
  end

  defp customers, do: Ash.read!(Customer, authorize?: false)

  setup do
    %{
      employee: user_fixture(),
      manager: user_fixture(can_manage_orders: true),
      product: product_fixture(stock_grams: 10_000)
    }
  end

  describe "cliente na venda" do
    test "o nome novo vira cadastro; o mesmo nome escrito diferente é o mesmo cliente", %{
      employee: employee,
      product: product
    } do
      {:ok, first} = sell(employee, product, %{customer_name: "Dona Márta"})
      {:ok, again} = sell(employee, product, %{customer_name: "  dona   MARTA "})

      assert [%Customer{name: "Dona Márta", created_by_id: created_by} = customer] = customers()
      assert created_by == employee.id
      assert first.customer_id == customer.id
      assert again.customer_id == customer.id
      # O pedido guarda o nome do cadastro, não a grafia digitada.
      assert again.customer_name == "Dona Márta"
    end

    test "o escolhido na lista liga pelo id; id que não existe é recusado", %{
      employee: employee,
      manager: manager,
      product: product
    } do
      {:ok, customer} = Orders.create_customer(%{name: "Seu Zé"}, actor: manager)

      {:ok, order} = sell(employee, product, %{customer_id: customer.id})
      assert order.customer_id == customer.id
      assert order.customer_name == "Seu Zé"

      assert {:error, error} = sell(employee, product, %{customer_id: Ecto.UUID.generate()})
      assert Exception.message(error) =~ "cliente não encontrado"
    end

    test "venda que falha não deixa cliente cadastrado", %{employee: employee, product: product} do
      assert {:error, _} =
               Orders.register_order(
                 %{items: [sale_item(product, 999_999)], customer_name: "Fantasma"},
                 actor: employee
               )

      assert customers() == []
    end

    test "renomear o cliente não reescreve o nome gravado na venda", %{
      employee: employee,
      manager: manager,
      product: product
    } do
      {:ok, order} = sell(employee, product, %{customer_name: "Ze"})

      {:ok, customer} =
        Orders.update_customer(
          Ash.get!(Customer, order.customer_id, authorize?: false),
          %{name: "Zé Carlos"},
          actor: manager
        )

      assert customer.name == "Zé Carlos"
      assert Ash.get!(Orders.Order, order.id, authorize?: false).customer_name == "Ze"
    end

    test "a edição troca o cliente", %{employee: employee, manager: manager, product: product} do
      {:ok, order} = sell(employee, product, %{customer_name: "Ana"})
      {:ok, lia} = Orders.create_customer(%{name: "Lia"}, actor: manager)

      {:ok, edited} = Orders.edit_order(order, %{customer_id: lia.id}, actor: employee)
      assert edited.customer_id == lia.id
      assert edited.customer_name == "Lia"
    end
  end

  describe "cadastro" do
    test "nome repetido (sem caixa nem acento) é recusado, na criação e na correção", %{
      manager: manager
    } do
      {:ok, _} = Orders.create_customer(%{name: "João"}, actor: manager)

      {:ok, maria} =
        Orders.create_customer(%{name: "Maria", phone: "11 99999-0000"}, actor: manager)

      assert {:error, error} = Orders.create_customer(%{name: "joao"}, actor: manager)
      assert Exception.message(error) =~ "já existe um cliente com esse nome"

      assert {:error, error} = Orders.update_customer(maria, %{name: "JOÃO"}, actor: manager)
      assert Exception.message(error) =~ "já existe um cliente com esse nome"

      # Corrigir o próprio nome não esbarra nele mesmo.
      assert {:ok, %{name: "maria"}} =
               Orders.update_customer(maria, %{name: "maria"}, actor: manager)
    end

    test "cadastrar e corrigir é do gestor; ler é do balcão, não do entregador", %{
      employee: employee,
      manager: manager
    } do
      {:ok, customer} = Orders.create_customer(%{name: "Lia"}, actor: manager)
      admin = admin_fixture()
      viewer = user_fixture(role: :viewer)

      assert {:error, %Ash.Error.Forbidden{}} =
               Orders.create_customer(%{name: "Outra"}, actor: employee)

      assert {:error, %Ash.Error.Forbidden{}} =
               Orders.update_customer(customer, %{name: "Lia B"}, actor: employee)

      assert {:error, %Ash.Error.Forbidden{}} =
               Orders.create_customer(%{name: "Outra"}, actor: viewer)

      assert {:ok, _} = Orders.update_customer(customer, %{phone: "1199"}, actor: admin)

      assert [_] = Orders.list_customers!(actor: employee)
      assert [_] = Orders.list_customers!(actor: viewer)
      # Leitura com policy filtra: para o entregador, a lista vem vazia.
      assert {:ok, []} = Orders.list_customers(actor: driver_fixture())
    end
  end

  describe "quanto cada cliente deve" do
    test "em aberto e vencido; quitado, à vista e cancelado ficam de fora", %{
      employee: employee,
      manager: manager,
      product: product
    } do
      today = Core.Clock.today()
      due = %{customer_name: "Ana", payment_due_on: Date.add(today, 5)}

      {:ok, open} = sell(employee, product, due)
      {:ok, late} = sell(employee, product, due)
      {:ok, paid} = sell(employee, product, due)
      {:ok, cancelled} = sell(employee, product, due)
      {:ok, _cash} = sell(employee, product, %{customer_name: "Ana"})
      pay(paid, actor: manager)
      {:ok, _} = Orders.cancel_order(cancelled, %{}, actor: employee)

      Core.Repo.query!("update orders set payment_due_on = ? where id = ?", [
        Date.to_iso8601(Date.add(today, -2)),
        late.id
      ])

      late = Ash.get!(Orders.Order, late.id, authorize?: false)

      assert %{
               open_orders: 2,
               owed: owed,
               overdue_orders: 1,
               overdue: overdue,
               next_due_on: next_due_on
             } = Orders.customer_balances(manager)[open.customer_id]

      assert Decimal.equal?(owed, Orders.sum_balance([open, late]))
      assert Decimal.equal?(overdue, Orders.balance_due(late))
      assert next_due_on == late.payment_due_on
    end

    test "quem vende vê a dívida das vendas dele; o gestor, a da loja", %{
      employee: employee,
      manager: manager,
      product: product
    } do
      due = %{customer_name: "Ana", payment_due_on: Date.add(Core.Clock.today(), 5)}
      {:ok, mine} = sell(employee, product, due)
      {:ok, _other} = sell(user_fixture(), product, due)

      assert %{open_orders: 1} = Orders.customer_balances(employee)[mine.customer_id]
      assert %{open_orders: 2} = Orders.customer_balances(manager)[mine.customer_id]
    end
  end
end
