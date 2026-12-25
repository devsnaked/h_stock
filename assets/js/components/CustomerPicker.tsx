import * as React from "react";
import { Link } from "@inertiajs/react";
import { Plus, Search, UserRound } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { Input } from "@/components/ui/input";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { cn } from "@/lib/utils";
import { money } from "@/lib/format";
import type { CustomerOption } from "@/types";

/**
 * O cliente escolhido: um do cadastro (`customerId`) ou um nome novo, que o
 * servidor cadastra junto com o pedido.
 */
export type CustomerChoice = { customerId: string | null; newName: string | null };

/**
 * Mesma comparação do servidor: sem acento, sem caixa, espaços colapsados.
 * "joão  silva" e "Joao Silva" são a mesma pessoa.
 */
export const normalizeName = (text: string) =>
  text
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/\s+/g, " ")
    .trim()
    .toLowerCase();

const digits = (text: string) => text.replace(/\D/g, "");

const plural = (count: number) => (count === 1 ? "1 pedido" : `${count} pedidos`);

export const CustomerDebtBadge: React.FC<{ customer: CustomerOption }> = ({ customer }) => {
  if (customer.overdue > 0) return <Badge variant="warning">vencido {money(customer.overdue)}</Badge>;
  if (customer.owed > 0) return <Badge variant="warning">deve {money(customer.owed)}</Badge>;
  return null;
};

/**
 * Escolha do cliente da venda. Abre uma folha com busca: nome sem acento e
 * caixa, telefone pelos dígitos. Nome que não está no cadastro vira a opção
 * "Cadastrar" — a venda não para por falta de cadastro prévio.
 */
export const CustomerPicker: React.FC<{
  customers: CustomerOption[];
  value: CustomerChoice;
  onChange: (value: CustomerChoice) => void;
  /** Nome a mostrar quando o id não está na lista (pedido antigo). */
  fallbackName?: string | null;
  id?: string;
}> = ({ customers, value, onChange, fallbackName, id }) => {
  const [open, setOpen] = React.useState(false);
  const [term, setTerm] = React.useState("");

  React.useEffect(() => {
    if (open) setTerm("");
  }, [open]);

  const selected = customers.find((customer) => customer.id === value.customerId) ?? null;
  const query = normalizeName(term);
  const queryDigits = digits(term);

  const matches = customers.filter(
    (customer) =>
      query === "" ||
      normalizeName(customer.name).includes(query) ||
      (queryDigits.length > 0 && digits(customer.phone ?? "").includes(queryDigits)),
  );
  const exact = customers.some((customer) => normalizeName(customer.name) === query);
  const typed = term.replace(/\s+/g, " ").trim();

  const choose = (next: CustomerChoice) => {
    onChange(next);
    setOpen(false);
  };

  const label = selected
    ? selected.name
    : value.newName
      ? `${value.newName} · cliente novo`
      : value.customerId && fallbackName
        ? fallbackName
        : null;

  return (
    <div className="space-y-1.5">
      <Button
        id={id}
        type="button"
        variant="outline"
        className={cn("h-11 w-full justify-start", !label && "text-muted-foreground")}
        onClick={() => setOpen(true)}
      >
        <UserRound className="size-4" />
        <span className="truncate">{label ?? "Escolher cliente"}</span>
      </Button>

      {/* O que o cliente já deve aparece antes de vender mais a prazo. */}
      {selected && selected.overdue > 0 ? (
        <Link
          href={`/clientes/${selected.id}`}
          className="block text-xs font-medium text-warning-foreground underline underline-offset-4"
        >
          Tem {money(selected.overdue)} vencido em {plural(selected.overdueOrders)}
        </Link>
      ) : selected && selected.owed > 0 ? (
        <Link
          href={`/clientes/${selected.id}`}
          className="block text-xs text-muted-foreground underline underline-offset-4"
        >
          Deve {money(selected.owed)} em {plural(selected.openOrders)}
        </Link>
      ) : null}

      <Dialog open={open} onOpenChange={setOpen}>
        <DialogContent className="max-h-[90dvh] overflow-y-auto">
          <DialogHeader>
            <DialogTitle>Cliente</DialogTitle>
            <DialogDescription>Busque pelo nome ou telefone.</DialogDescription>
          </DialogHeader>

          <div className="relative">
            <Search className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
            <Input
              type="search"
              aria-label="Buscar cliente"
              placeholder="Nome ou telefone"
              className="pl-9"
              value={term}
              onChange={(event) => setTerm(event.target.value)}
            />
          </div>

          <ul className="divide-y divide-border">
            {matches.map((customer) => (
              <li key={customer.id}>
                <button
                  type="button"
                  className={cn(
                    "flex min-h-11 w-full items-center justify-between gap-3 py-2 text-left",
                    customer.id === value.customerId && "font-semibold",
                  )}
                  onClick={() => choose({ customerId: customer.id, newName: null })}
                >
                  <span className="min-w-0">
                    <span className="block truncate text-sm">{customer.name}</span>
                    {customer.phone && (
                      <span className="block text-xs text-muted-foreground">{customer.phone}</span>
                    )}
                  </span>
                  <CustomerDebtBadge customer={customer} />
                </button>
              </li>
            ))}

            {/* Por último: quem digita meio nome vê antes o cliente que já existe,
                em vez de cadastrar um segundo com o nome pela metade. */}
            {typed !== "" && !exact && queryDigits.length < typed.length && (
              <li>
                <button
                  type="button"
                  className="flex min-h-11 w-full items-center gap-2 py-2 text-left text-sm font-medium"
                  onClick={() => choose({ customerId: null, newName: typed })}
                >
                  <Plus className="size-4" />
                  Cadastrar “{typed}”
                </button>
              </li>
            )}

            {matches.length === 0 && typed === "" && (
              <li className="py-6 text-center text-sm text-muted-foreground">
                Nenhum cliente cadastrado. Digite o nome para cadastrar.
              </li>
            )}
          </ul>
        </DialogContent>
      </Dialog>
    </div>
  );
};
