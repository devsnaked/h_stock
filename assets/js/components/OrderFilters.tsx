import * as React from "react";
import { SlidersHorizontal, X } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Calendar } from "@/components/ui/calendar";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { cn } from "@/lib/utils";
import { dateLabel, money } from "@/lib/format";
import type { CustomerOption } from "@/types";

/**
 * Os filtros da lista de pedidos, com os nomes dos parâmetros da URL (é o
 * que o `Web.OrderController.index/2` lê e devolve). `null` é "todos".
 */
export type OrderFilterValues = {
  entrega: string | null;
  situacao: string | null;
  pagamento: string | null;
  /** O id do cliente no cadastro. */
  cliente: string | null;
  vendedor: string | null;
  entregador: string | null;
  produto: string | null;
  de: string | null;
  ate: string | null;
};

type Option = { id: string; name: string };

export type OrderFilterOptions = {
  customers: CustomerOption[];
  /** Vazio para quem só vê os próprios pedidos: o filtro nem aparece. */
  sellers: Option[];
  drivers: Option[];
  products: Option[];
};

export const EMPTY_FILTERS: OrderFilterValues = {
  entrega: null,
  situacao: null,
  pagamento: null,
  cliente: null,
  vendedor: null,
  entregador: null,
  produto: null,
  de: null,
  ate: null,
};

const DELIVERY = [
  { id: "pendentes", label: "A entregar" },
  { id: "caminho", label: "A caminho" },
  { id: "entregues", label: "Entregues" },
];

const STATUS = [
  { id: "concluidos", label: "Concluídos" },
  { id: "a-finalizar", label: "A finalizar" },
  { id: "finalizados", label: "Finalizados" },
  { id: "cancelados", label: "Cancelados" },
];

const PAYMENT = [
  { id: "a-vista", label: "À vista" },
  { id: "pendente", label: "A prazo em aberto" },
  { id: "vencidos", label: "Vencidos" },
  { id: "pagos", label: "A prazo pagos" },
];

// O Radix não aceita `value=""` num item de Select, então "todos" tem nome.
const ALL = "todos";

/** Atalhos de período, a partir do "hoje" da loja. */
function presets(today: string) {
  const shift = (days: number) => {
    const date = new Date(`${today}T12:00:00`);
    date.setDate(date.getDate() - days);
    return date.toISOString().slice(0, 10);
  };

  return [
    { id: "hoje", label: "Hoje", de: today, ate: today },
    { id: "ontem", label: "Ontem", de: shift(1), ate: shift(1) },
    { id: "7d", label: "7 dias", de: shift(6), ate: today },
    { id: "mes", label: "Mês", de: `${today.slice(0, 7)}-01`, ate: today },
  ];
}

/**
 * O que está ligado, como chips que se desligam com um toque. Fica acima da
 * lista: a pessoa vê por que a lista é aquela sem abrir a folha.
 */
export function activeFilters(
  filters: OrderFilterValues,
  options: OrderFilterOptions,
): { key: (keyof OrderFilterValues)[]; label: string }[] {
  const nameIn = (list: Option[], id: string | null) =>
    list.find((option) => option.id === id)?.name ?? "—";
  const labelIn = (list: { id: string; label: string }[], id: string | null) =>
    list.find((option) => option.id === id)?.label ?? id ?? "";

  const chips: { key: (keyof OrderFilterValues)[]; label: string }[] = [];

  if (filters.de && filters.ate) {
    chips.push({
      key: ["de", "ate"],
      label:
        filters.de === filters.ate
          ? dateLabel(filters.de)
          : `${dateLabel(filters.de).slice(0, 5)} – ${dateLabel(filters.ate).slice(0, 5)}`,
    });
  }

  if (filters.situacao) chips.push({ key: ["situacao"], label: labelIn(STATUS, filters.situacao) });
  if (filters.entrega) chips.push({ key: ["entrega"], label: labelIn(DELIVERY, filters.entrega) });
  if (filters.pagamento)
    chips.push({ key: ["pagamento"], label: labelIn(PAYMENT, filters.pagamento) });
  if (filters.cliente)
    chips.push({ key: ["cliente"], label: `Cliente: ${nameIn(options.customers, filters.cliente)}` });
  if (filters.vendedor)
    chips.push({ key: ["vendedor"], label: `Vendeu: ${nameIn(options.sellers, filters.vendedor)}` });
  if (filters.entregador)
    chips.push({
      key: ["entregador"],
      label: `Entregador: ${nameIn(options.drivers, filters.entregador)}`,
    });
  if (filters.produto)
    chips.push({ key: ["produto"], label: nameIn(options.products, filters.produto) });

  return chips;
}

/**
 * A folha de filtros. Tudo o que se escolhe aqui é rascunho até "Aplicar":
 * mudar três coisas não faz três requisições, e fechar a folha desiste.
 */
export const OrderFiltersSheet: React.FC<{
  filters: OrderFilterValues;
  options: OrderFilterOptions;
  today: string;
  onApply: (filters: OrderFilterValues) => void;
}> = ({ filters, options, today, onApply }) => {
  const [open, setOpen] = React.useState(false);
  const [draft, setDraft] = React.useState(filters);
  const [customPeriod, setCustomPeriod] = React.useState(false);

  const shortcuts = presets(today);
  const activePreset = shortcuts.find(
    (preset) => preset.de === draft.de && preset.ate === draft.ate,
  );
  const count = activeFilters(filters, options).length;

  // Reabrir mostra o que está em vigor, não o rascunho abandonado.
  React.useEffect(() => {
    if (open) {
      setDraft(filters);
      setCustomPeriod(false);
    }
  }, [open, filters]);

  const set = (changes: Partial<OrderFilterValues>) =>
    setDraft((current) => ({ ...current, ...changes }));

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button variant={count > 0 ? "default" : "outline"} size="sm" className="shrink-0">
          <SlidersHorizontal className="size-4" />
          Filtros{count > 0 ? ` (${count})` : ""}
        </Button>
      </DialogTrigger>

      <DialogContent className="max-h-[90dvh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>Filtrar pedidos</DialogTitle>
          <DialogDescription>Os filtros se somam.</DialogDescription>
        </DialogHeader>

        <div className="space-y-5">
          <Group label="Período">
            <Chip active={draft.de === null} onClick={() => set({ de: null, ate: null })}>
              Sempre
            </Chip>
            {shortcuts.map((preset) => (
              <Chip
                key={preset.id}
                active={activePreset?.id === preset.id}
                onClick={() => {
                  setCustomPeriod(false);
                  set({ de: preset.de, ate: preset.ate });
                }}
              >
                {preset.label}
              </Chip>
            ))}
            <Chip
              active={customPeriod || (draft.de !== null && !activePreset)}
              onClick={() => setCustomPeriod(true)}
            >
              {draft.de !== null && !activePreset && draft.ate
                ? `${dateLabel(draft.de).slice(0, 5)} – ${dateLabel(draft.ate).slice(0, 5)}`
                : "Outro"}
            </Chip>
          </Group>

          {customPeriod && (
            <Calendar
              selected={{ from: draft.de ?? today, to: draft.ate ?? today }}
              onSelect={(range) => set({ de: range.from, ate: range.to })}
              max={today}
            />
          )}

          <Group label="Situação">
            <Choices
              value={draft.situacao}
              options={STATUS}
              allLabel="Todas"
              onChange={(situacao) => set({ situacao })}
            />
          </Group>

          <Group label="Entrega">
            <Choices
              value={draft.entrega}
              options={DELIVERY}
              allLabel="Todas"
              onChange={(entrega) => set({ entrega })}
            />
          </Group>

          <Group label="Pagamento">
            <Choices
              value={draft.pagamento}
              options={PAYMENT}
              allLabel="Todos"
              onChange={(pagamento) => set({ pagamento })}
            />
          </Group>

          {options.customers.length > 0 && (
            <Picker
              label="Cliente"
              value={draft.cliente}
              options={options.customers.map((customer) => ({
                id: customer.id,
                name:
                  customer.owed > 0
                    ? `${customer.name} · deve ${money(customer.owed)}`
                    : customer.name,
              }))}
              allLabel="Todos os clientes"
              onChange={(cliente) => set({ cliente })}
            />
          )}

          {options.sellers.length > 0 && (
            <Picker
              label="Quem vendeu"
              value={draft.vendedor}
              options={options.sellers}
              allLabel="Toda a equipe"
              onChange={(vendedor) => set({ vendedor })}
            />
          )}

          {options.drivers.length > 0 && (
            <Picker
              label="Entregador"
              value={draft.entregador}
              options={options.drivers}
              allLabel="Qualquer entregador"
              onChange={(entregador) => set({ entregador })}
            />
          )}

          <Picker
            label="Produto"
            value={draft.produto}
            options={options.products}
            allLabel="Qualquer produto"
            onChange={(produto) => set({ produto })}
          />
        </div>

        <DialogFooter className="gap-2">
          <Button variant="outline" onClick={() => setDraft(EMPTY_FILTERS)}>
            Limpar
          </Button>
          <Button
            onClick={() => {
              onApply(draft);
              setOpen(false);
            }}
          >
            Aplicar
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
};

const Group: React.FC<{ label: string; children: React.ReactNode }> = ({ label, children }) => (
  <div role="group" aria-label={label} className="space-y-2">
    <p className="text-sm font-medium">{label}</p>
    <div className="flex flex-wrap gap-2">{children}</div>
  </div>
);

const Chip: React.FC<{ active: boolean; onClick: () => void; children: React.ReactNode }> = ({
  active,
  onClick,
  children,
}) => (
  <button
    type="button"
    onClick={onClick}
    aria-pressed={active}
    className={cn(
      "h-9 rounded-full border px-3.5 text-sm font-medium transition-colors",
      active
        ? "border-transparent bg-primary text-primary-foreground"
        : "border-border bg-card text-muted-foreground",
    )}
  >
    {children}
  </button>
);

const Choices: React.FC<{
  value: string | null;
  options: { id: string; label: string }[];
  allLabel: string;
  onChange: (value: string | null) => void;
}> = ({ value, options, allLabel, onChange }) => (
  <>
    <Chip active={value === null} onClick={() => onChange(null)}>
      {allLabel}
    </Chip>
    {options.map((option) => (
      <Chip key={option.id} active={value === option.id} onClick={() => onChange(option.id)}>
        {option.label}
      </Chip>
    ))}
  </>
);

/** Lista longa (equipe, catálogo) vai num select, não em chips. */
const Picker: React.FC<{
  label: string;
  value: string | null;
  options: Option[];
  allLabel: string;
  onChange: (value: string | null) => void;
}> = ({ label, value, options, allLabel, onChange }) => (
  <div className="space-y-2">
    <p className="text-sm font-medium">{label}</p>
    <Select
      value={value ?? ALL}
      onValueChange={(next) => onChange(next === ALL ? null : next)}
    >
      <SelectTrigger aria-label={label}>
        <SelectValue />
      </SelectTrigger>
      <SelectContent>
        <SelectItem value={ALL}>{allLabel}</SelectItem>
        {options.map((option) => (
          <SelectItem key={option.id} value={option.id}>
            {option.name}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  </div>
);

/** Os filtros ligados, cada um com o seu X. */
export const ActiveFilterChips: React.FC<{
  filters: OrderFilterValues;
  options: OrderFilterOptions;
  onRemove: (keys: (keyof OrderFilterValues)[]) => void;
}> = ({ filters, options, onRemove }) => {
  const chips = activeFilters(filters, options);
  if (chips.length === 0) return null;

  return (
    <div className="flex flex-wrap gap-2">
      {chips.map((chip) => (
        <button
          key={chip.key.join("-")}
          type="button"
          onClick={() => onRemove(chip.key)}
          aria-label={`Tirar o filtro ${chip.label}`}
          className="inline-flex h-8 items-center gap-1 rounded-full border border-border bg-muted px-3 text-xs font-medium"
        >
          {chip.label}
          <X className="size-3.5 text-muted-foreground" />
        </button>
      ))}
    </div>
  );
};
