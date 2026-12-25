import * as React from "react";
import { Link, router, usePage } from "@inertiajs/react";
import { Plus, Receipt, Search, X } from "lucide-react";
import { AppLayout } from "@/layouts/AppLayout";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Badge } from "@/components/ui/badge";
import { DeliveryBadge } from "@/components/DeliveryBadge";
import {
  ActiveFilterChips,
  OrderFiltersSheet,
  type OrderFilterOptions,
  type OrderFilterValues,
} from "@/components/OrderFilters";
import { PaymentBadge } from "@/components/PaymentBadge";
import { Pagination, type Page } from "@/components/Pagination";
import { cn } from "@/lib/utils";
import { useAuth } from "@/hooks/useAuth";
import { dateLabel, dateTimeLabel, money } from "@/lib/format";
import type { Order } from "@/types";

type Props = {
  orders: Order[];
  /** Os filtros em vigor, como o servidor os entendeu (a lista mora na URL). */
  filters: OrderFilterValues;
  options: OrderFilterOptions;
  /** Hoje no fuso da loja, para os atalhos de período. */
  today: string;
  /** O termo em vigor, devolvido pelo servidor — a busca mora na URL. */
  search: string;
  page: Page;
  /**
   * Com "a prazo em aberto" ou "vencidos": quanto falta receber do recorte
   * inteiro (todas as páginas). Com o filtro de cliente, o que ele deve.
   */
  owed: { orders: number; total: number } | null;
};

export default function OrdersIndex({
  orders,
  filters,
  options,
  today,
  search,
  page,
  owed,
}: Props) {
  const { url } = usePage();
  const { registersOrders, seesOrders } = useAuth();

  /**
   * A lista inteira mora na URL: filtro, busca, período e página. Assim o
   * botão de voltar funciona, o link é compartilhável e recarregar não perde
   * o que a pessoa estava vendo.
   *
   * `preserveState` mantém o componente vivo — sem isso o campo de busca
   * perderia o foco a cada tecla.
   */
  const navigate = (changes: Record<string, string | null>) => {
    const params = new URLSearchParams(url.split("?")[1] ?? "");

    for (const [key, value] of Object.entries(changes)) {
      if (value === null || value === "") params.delete(key);
      else params.set(key, value);
    }

    router.get("/pedidos", Object.fromEntries(params), {
      preserveState: true,
      preserveScroll: true,
      replace: true,
    });
  };

  // Trocar filtro ou busca volta para a primeira página: continuar na página
  // 4 de um resultado que agora tem duas seria uma tela vazia.
  const applyFilters = (next: OrderFilterValues) =>
    navigate({ ...next, pagina: null });

  const filtering = Object.values(filters).some((value) => value !== null);

  return (
    <AppLayout
      title="Pedidos"
      subtitle={seesOrders ? "Todos os pedidos da loja" : "Os pedidos que você registrou"}
    >
      <div className="space-y-4">
        {/* Filtros à esquerda, registrar à direita: as duas coisas que se faz
            ao abrir a tela ficam na mesma linha. */}
        <div className="flex items-center gap-2">
          <OrderFiltersSheet
            filters={filters}
            options={options}
            today={today}
            onApply={applyFilters}
          />

          <div className="flex-1" />

          {registersOrders && (
            <Button asChild size="sm" className="shrink-0">
              <Link href="/pedidos/novo">
                <Plus className="size-4" />
                <span>
                  Novo<span className="hidden sm:inline"> pedido</span>
                </span>
              </Link>
            </Button>
          )}
        </div>

        <ActiveFilterChips
          filters={filters}
          options={options}
          onRemove={(keys) =>
            navigate({ ...Object.fromEntries(keys.map((key) => [key, null])), pagina: null })
          }
        />

        <SearchField
          value={search}
          onSearch={(term) => navigate({ busca: term || null, pagina: null })}
        />

        {owed && owed.orders > 0 && (
          <Card>
            <CardContent className="flex items-center justify-between gap-3 p-4">
              <div className="min-w-0">
                <p className="text-sm text-muted-foreground">
                  {filters.pagamento === "vencidos" ? "Vencido" : "Falta receber"}
                  {filters.cliente
                    ? ` de ${options.customers.find((customer) => customer.id === filters.cliente)?.name ?? "cliente"}`
                    : ""}
                </p>
                <p className="text-xs text-muted-foreground">
                  {owed.orders === 1 ? "1 pedido" : `${owed.orders} pedidos`}
                </p>
              </div>
              <p className="shrink-0 text-lg font-semibold tabular-nums">{money(owed.total)}</p>
            </CardContent>
          </Card>
        )}

        {orders.length === 0 ? (
          <Card>
            <CardContent className="flex flex-col items-center gap-3 py-10 text-center">
              <Receipt className="size-8 text-muted-foreground/60" />
              <p className="text-sm text-muted-foreground">
                {search !== ""
                  ? `Nada encontrado para "${search}".`
                  : filtering
                    ? "Nenhum pedido com esses filtros."
                    : "Nenhum pedido registrado."}
              </p>
            </CardContent>
          </Card>
        ) : (
          <ul className="space-y-2">
            {orders.map((order) => (
              <li key={order.id}>
                <Link href={`/pedidos/${order.id}`}>
                  <Card className="transition-colors active:bg-accent">
                    <CardContent className="flex items-center justify-between gap-3 p-4">
                      <div className="min-w-0 space-y-1">
                        <p className="truncate font-medium">
                          {order.customerName ?? `Pedido ${order.code}`}
                        </p>
                        <p className="text-xs text-muted-foreground">
                          {dateTimeLabel(order.insertedAt)}
                          {order.itemsCount
                            ? ` · ${order.itemsCount} ${order.itemsCount === 1 ? "item" : "itens"}`
                            : ""}
                          {seesOrders && order.userName ? ` · ${order.userName}` : ""}
                        </p>

                        {/* Para quem foi mandado: é a pergunta do balcão
                            quando o cliente liga perguntando da entrega. */}
                        {order.driverName && order.deliveryStatus !== "delivered" && (
                          <p className="truncate text-xs text-muted-foreground">
                            com {order.driverName}
                          </p>
                        )}

                        {/* Na lista de cobrança, o vencimento é a primeira
                            coisa que se procura. */}
                        {order.status === "completed" &&
                          order.paymentDueOn &&
                          order.paidAt === null && (
                            <p
                              className={cn(
                                "text-xs",
                                order.paymentOverdue
                                  ? "font-medium text-warning-foreground"
                                  : "text-muted-foreground",
                              )}
                            >
                              vence {dateLabel(order.paymentDueOn)}
                            </p>
                          )}
                      </div>

                      <div className="flex shrink-0 flex-col items-end gap-1">
                        <span
                          className={cn(
                            "text-sm font-semibold tabular-nums",
                            order.status === "cancelled" &&
                              "text-muted-foreground line-through",
                          )}
                        >
                          {money(order.total)}
                        </span>
                        {order.status === "cancelled" ? (
                          <Badge variant="destructive">cancelado</Badge>
                        ) : (
                          <div className="flex flex-wrap justify-end gap-1">
                            <PaymentBadge order={order} />
                            <DeliveryBadge order={order} />
                            {order.finalizedAt && <Badge>finalizado</Badge>}
                          </div>
                        )}
                      </div>
                    </CardContent>
                  </Card>
                </Link>
              </li>
            ))}
          </ul>
        )}

        <Pagination
          page={page}
          label="pedido"
          onPage={(number) => navigate({ pagina: String(number) })}
        />
      </div>
    </AppLayout>
  );
}

/**
 * Busca da lista.
 *
 * O que a pessoa digita fica no estado local e vai para a URL depois de uma
 * pausa de 350ms: no celular, buscar a cada tecla seria uma requisição por
 * letra. Enter manda na hora, para quem já sabe o que quer.
 */
const SearchField: React.FC<{ value: string; onSearch: (term: string) => void }> = ({
  value,
  onSearch,
}) => {
  const [term, setTerm] = React.useState(value);

  // O servidor é quem manda: voltar pelo histórico ou limpar o filtro tem de
  // aparecer no campo.
  React.useEffect(() => setTerm(value), [value]);

  React.useEffect(() => {
    if (term === value) return;

    const timer = setTimeout(() => onSearch(term.trim()), 350);
    return () => clearTimeout(timer);
    // `onSearch` muda a cada render (fecha sobre a URL atual); incluí-la aqui
    // reiniciaria o timer sem parar.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [term, value]);

  return (
    <div className="relative">
      <Search className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />

      <Input
        type="search"
        inputMode="search"
        aria-label="Buscar pedidos"
        placeholder="Cliente, endereço, código, entregador..."
        className="px-9"
        value={term}
        onChange={(event) => setTerm(event.target.value)}
        onKeyDown={(event) => {
          if (event.key === "Enter") {
            event.preventDefault();
            onSearch(term.trim());
          }
        }}
      />

      {term !== "" && (
        <button
          type="button"
          aria-label="Limpar busca"
          onClick={() => {
            setTerm("");
            onSearch("");
          }}
          className="absolute right-2 top-1/2 -translate-y-1/2 rounded-md p-1.5 text-muted-foreground hover:text-foreground"
        >
          <X className="size-4" />
        </button>
      )}
    </div>
  );
};
