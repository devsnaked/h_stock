import * as React from "react";
import { cn } from "@/lib/utils";

/**
 * Abas: uma tela com mais de um assunto, um de cada vez.
 *
 * Escrito à mão, como o `Collapsible`: é um seletor segmentado (o mesmo
 * desenho do "À vista / A prazo") com os papéis de ARIA de abas — `tablist`,
 * `tab`, `tabpanel` — e as setas do teclado andando entre elas. A faixa toda
 * tem 44px de altura: no celular, aba é alvo de polegar.
 *
 * O conteúdo de uma aba fechada não é montado: o que ela carregaria (um
 * formulário, uma lista longa) só existe quando alguém a abre.
 */
type TabsContextValue = {
  value: string;
  setValue: (value: string) => void;
  id: string;
};

const TabsContext = React.createContext<TabsContextValue | null>(null);

function useTabs(): TabsContextValue {
  const context = React.useContext(TabsContext);
  if (!context) throw new Error("Tabs.* precisa estar dentro de <Tabs>.");
  return context;
}

export const Tabs: React.FC<{
  defaultValue: string;
  className?: string;
  children: React.ReactNode;
}> = ({ defaultValue, className, children }) => {
  const [value, setValue] = React.useState(defaultValue);
  const id = React.useId();

  return (
    <TabsContext.Provider value={{ value, setValue, id }}>
      <div className={cn("space-y-4", className)}>{children}</div>
    </TabsContext.Provider>
  );
};

export const TabsList: React.FC<{ label: string; children: React.ReactNode }> = ({
  label,
  children,
}) => {
  const ref = React.useRef<HTMLDivElement>(null);

  // Setas andam entre as abas e já as abrem — é o padrão de abas do ARIA
  // ("ativação automática"), e é o que a pessoa espera de um seletor.
  const onKeyDown = (event: React.KeyboardEvent) => {
    if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;

    const tabs = Array.from(
      ref.current?.querySelectorAll<HTMLButtonElement>('[role="tab"]') ?? [],
    );
    const current = tabs.findIndex((tab) => tab === document.activeElement);
    if (current < 0) return;

    event.preventDefault();

    const next =
      event.key === "Home"
        ? 0
        : event.key === "End"
          ? tabs.length - 1
          : (current + (event.key === "ArrowRight" ? 1 : -1) + tabs.length) % tabs.length;

    tabs[next].focus();
    tabs[next].click();
  };

  return (
    <div
      ref={ref}
      role="tablist"
      aria-label={label}
      onKeyDown={onKeyDown}
      className="grid auto-cols-fr grid-flow-col gap-1 rounded-lg bg-muted p-1"
    >
      {children}
    </div>
  );
};

export const TabsTrigger: React.FC<{ value: string; children: React.ReactNode }> = ({
  value,
  children,
}) => {
  const tabs = useTabs();
  const selected = tabs.value === value;

  return (
    <button
      type="button"
      role="tab"
      id={`${tabs.id}-tab-${value}`}
      aria-selected={selected}
      aria-controls={`${tabs.id}-panel-${value}`}
      tabIndex={selected ? 0 : -1}
      onClick={() => tabs.setValue(value)}
      className={cn(
        "inline-flex h-9 items-center justify-center gap-1.5 rounded-md px-2 text-sm font-medium transition-colors",
        "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
        selected ? "bg-card shadow-sm" : "text-muted-foreground hover:text-foreground",
      )}
    >
      {children}
    </button>
  );
};

export const TabsContent: React.FC<{
  value: string;
  className?: string;
  children: React.ReactNode;
}> = ({ value, className, children }) => {
  const tabs = useTabs();
  if (tabs.value !== value) return null;

  return (
    <div
      role="tabpanel"
      id={`${tabs.id}-panel-${value}`}
      aria-labelledby={`${tabs.id}-tab-${value}`}
      className={className}
    >
      {children}
    </div>
  );
};
