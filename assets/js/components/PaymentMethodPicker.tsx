import * as React from "react";
import { cn } from "@/lib/utils";
import type { PaymentMethod } from "@/types";

export const PAYMENT_METHOD_LABEL: Record<PaymentMethod, string> = {
  cash: "Dinheiro",
  pix: "Pix",
  card: "Cartão",
  transfer: "Transferência",
};

/**
 * Como o cliente paga — o mesmo seletor na venda, na edição e na
 * finalização. Botões em vez de lista: são quatro, e cabem num toque.
 */
export const PaymentMethodPicker: React.FC<{
  value: PaymentMethod | "";
  onChange: (method: PaymentMethod) => void;
  error?: string;
}> = ({ value, onChange, error }) => (
  <div className="space-y-1.5">
    <div
      role="radiogroup"
      aria-label="Como o cliente paga"
      className="grid grid-cols-2 gap-1 rounded-lg bg-muted p-1 sm:grid-cols-4"
    >
      {(Object.keys(PAYMENT_METHOD_LABEL) as PaymentMethod[]).map((method) => (
        <button
          key={method}
          type="button"
          role="radio"
          aria-checked={value === method}
          onClick={() => onChange(method)}
          className={cn(
            "h-10 rounded-md text-sm font-medium transition-colors",
            value === method ? "bg-card shadow-sm" : "text-muted-foreground",
          )}
        >
          {PAYMENT_METHOD_LABEL[method]}
        </button>
      ))}
    </div>
    {error ? (
      <p className="text-xs font-medium text-destructive">{error}</p>
    ) : (
      <p className="text-xs text-muted-foreground">
        {value === "cash"
          ? "Para finalizar o pedido, o comprovante precisa estar anexado — uma foto das notas serve."
          : "Para finalizar o pedido, o comprovante precisa estar anexado (em dinheiro, uma foto das notas serve)."}
      </p>
    )}
  </div>
);
