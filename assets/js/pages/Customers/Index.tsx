import * as React from "react";
import { Link, router, usePage } from "@inertiajs/react";
import { Contact, Plus, Search, X } from "lucide-react";
import { AppLayout } from "@/layouts/AppLayout";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Badge } from "@/components/ui/badge";
import { CustomerFormDialog } from "@/components/CustomerFormDialog";
import { cn } from "@/lib/utils";
import { money } from "@/lib/format";
import type { CustomerOption } from "@/types";

type Situation = "devendo" | "vencidos";

type Props = {
  /** Já filtrados e ordenados pelo servidor: vencidos, devendo, o resto. */
  customers: CustomerOption[];
  filters: { situacao: Situation | null };
  search: string;
  /** O cadastro inteiro, não só o recorte: o resumo não muda com o filtro. */
  totals: {
    customers: number;
    owing: number;
    owed: number;
    overdueCustomers: number;
    overdue: number;
  };
  canManage: boolean;
};

const SITUATIONS: { id: Situation | null; label: string }[] = [
  { id: null, label: "Todos" },
  { id: "devendo", label: "Devendo" },
  { id: "vencidos", label: "Vencidos" },
];

const clients = (count: number) => (count === 1 ? "1 cliente" : `${count} clientes`);

export default function CustomersIndex({ customers, filters, search, totals, canManage }: Props) {
  const { url } = usePage();

  // Busca e filtro moram na URL, como na lista de pedidos: voltar funciona
  // e `preserveState` não tira o foco do campo a cada tecla.
  const navigate = (changes: Record<string, string | null>) => {
    const params = new URLSearchParams(url.split("?")[1] ?? "");

    for (const [key, value] of Object.entries(changes)) {
      if (value === null || value === "") params.delete(key);
      else params.set(key, value);
    }

    router.get("/clientes", Object.fromEntries(params), {
      preserveState: true,
      preserveScroll: true,
      replace: true,
    });
  };

  return (
    <AppLayout
      title="Clientes"
      subtitle={clients(totals.customers)}
      action={
        canManage ? (
          <CustomerFormDialog
            trigger={
              <Button size="sm">
                <Plus className="size-4" />
                Novo cliente
              </Button>
            }
          />
        ) : undefined
      }
    >
      <div className="space-y-4">
        <div className="grid grid-cols-2 gap-2">
          <Card>
            <CardContent className="space-y-1 p-4">
              <p className="text-sm text-muted-foreground">A receber</p>
              <p className="text-lg font-semibold tabular-nums">{money(totals.owed)}</p>
              <p className="text-xs text-muted-foreground">{clients(totals.owing)}</p>
            </CardContent>
          </Card>
          <Card>
            <CardContent className="space-y-1 p-4">
              <p className="text-sm text-muted-foreground">Vencido</p>
              <p
                className={cn(
                  "text-lg font-semibold tabular-nums",
                  totals.overdue > 0 && "text-warning-foreground",
                )}
              >
                {money(totals.overdue)}
              </p>
              <p className="text-xs text-muted-foreground">{clients(totals.overdueCustomers)}</p>
            </CardContent>
          </Card>
        </div>

        <div className="flex flex-wrap gap-2">
          {SITUATIONS.map((situation) => {
            const active = filters.situacao === situation.id;
            return (
              <button
                key={situation.label}
                type="button"
                aria-pressed={active}
                onClick={() => navigate({ situacao: situation.id })}
                className={cn(
                  "h-9 rounded-full border px-3.5 text-sm font-medium transition-colors",
                  active
                    ? "border-transparent bg-primary text-primary-foreground"
                    : "border-border bg-card text-muted-foreground",
                )}
              >
                {situation.label}
              </button>
            );
          })}
        </div>

        <SearchField value={search} onSearch={(term) => navigate({ busca: term || null })} />

        {customers.length === 0 ? (
          <Card>
            <CardContent className="flex flex-col items-center gap-3 py-10 text-center">
              <Contact className="size-8 text-muted-foreground/60" />
              <p className="text-sm text-muted-foreground">
                {search !== ""
                  ? `Nada encontrado para "${search}".`
                  : filters.situacao === "vencidos"
                    ? "Nenhum cliente com pagamento vencido."
                    : filters.situacao === "devendo"
                      ? "Ninguém devendo."
                      : "Nenhum cliente cadastrado. Eles entram aqui na primeira venda."}
              </p>
            </CardContent>
          </Card>
        ) : (
          <ul className="space-y-2">
            {customers.map((customer) => (
              <li key={customer.id}>
                <Link href={`/clientes/${customer.id}`}>
                  <Card className="transition-colors active:bg-accent">
                    <CardContent className="flex items-center justify-between gap-3 p-4">
                      <div className="min-w-0 space-y-1">
                        <p className="truncate font-medium">{customer.name}</p>
                        {customer.phone && (
                          <p className="text-xs text-muted-foreground">{customer.phone}</p>
                        )}
                      </div>

                      {customer.owed > 0 && (
                        <div className="flex shrink-0 flex-col items-end gap-1">
                          <span className="text-sm font-semibold tabular-nums">
                            {money(customer.owed)}
                          </span>
                          {customer.overdue > 0 ? (
                            <Badge variant="warning">vencido</Badge>
                          ) : (
                            <Badge variant="outline">em dia</Badge>
                          )}
                        </div>
                      )}
                    </CardContent>
                  </Card>
                </Link>
              </li>
            ))}
          </ul>
        )}
      </div>
    </AppLayout>
  );
}

/** Busca com pausa de 350ms antes de ir para a URL; Enter manda na hora. */
const SearchField: React.FC<{ value: string; onSearch: (term: string) => void }> = ({
  value,
  onSearch,
}) => {
  const [term, setTerm] = React.useState(value);

  React.useEffect(() => setTerm(value), [value]);

  React.useEffect(() => {
    if (term === value) return;

    const timer = setTimeout(() => onSearch(term.trim()), 350);
    return () => clearTimeout(timer);
    // `onSearch` muda a cada render; incluí-la reiniciaria o timer sem parar.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [term, value]);

  return (
    <div className="relative">
      <Search className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />

      <Input
        type="search"
        inputMode="search"
        aria-label="Buscar clientes"
        placeholder="Nome ou telefone"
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
