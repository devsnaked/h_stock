import * as React from "react";
import { Field } from "@/components/ui/label";
import { MoneyInput } from "@/components/ui/money-input";
import { DueDatePicker } from "@/components/DueDatePicker";
import { money, parseNumber } from "@/lib/format";

/**
 * À vista ou a prazo, o dia combinado e a entrada — o mesmo bloco no
 * registro e na edição do pedido.
 *
 * A prazo, o pagamento se divide: uma entrada paga agora, no balcão
 * (opcional), e o restante no dia combinado. O restante mostrado aqui é só
 * prévia; quem calcula e confere (entrada menor que o total) é o servidor.
 *
 * Voltar para à vista não apaga a data nem a entrada: se a pessoa mudar de
 * ideia de novo, o que ela escolheu continua lá. Quem decide o que vale é o
 * servidor, que ignora os dois na venda à vista.
 */
export const PaymentFields: React.FC<{
  today: string;
  onCredit: boolean;
  dueOn: string;
  /** Entrada no formato canônico do `MoneyInput` ("50,00"); vazio é sem entrada. */
  downPayment: string;
  /** Total do pedido (prévia da tela), para mostrar o restante. */
  total: number;
  error?: string;
  downPaymentError?: string;
  onCreditChange: (onCredit: boolean) => void;
  onDueOnChange: (dueOn: string) => void;
  onDownPaymentChange: (downPayment: string) => void;
}> = ({
  today,
  onCredit,
  dueOn,
  downPayment,
  total,
  error,
  downPaymentError,
  onCreditChange,
  onDueOnChange,
  onDownPaymentChange,
}) => {
  const down = parseNumber(downPayment) ?? 0;
  const tooBig = down > 0 && down >= total - 0.005;

  return (
    <div className="space-y-3">
      <div
        role="group"
        aria-label="Forma de pagamento"
        className="grid grid-cols-2 gap-1 rounded-lg bg-muted p-1"
      >
        {(
          [
            [false, "À vista"],
            [true, "A prazo"],
          ] as const
        ).map(([value, label]) => (
          <button
            key={label}
            type="button"
            onClick={() => onCreditChange(value)}
            aria-pressed={onCredit === value}
            className={
              onCredit === value
                ? "h-9 rounded-md bg-card text-sm font-medium shadow-sm"
                : "h-9 rounded-md text-sm font-medium text-muted-foreground"
            }
          >
            {label}
          </button>
        ))}
      </div>

      {onCredit && (
        <>
          <Field label="Vence em" error={error}>
            <DueDatePicker today={today} value={dueOn} onChange={onDueOnChange} />
          </Field>

          <Field
            label="Entrada (pago agora)"
            htmlFor="down_payment"
            error={
              downPaymentError ??
              (tooBig ? "A entrada precisa ser menor que o total; pago tudo agora, é à vista." : undefined)
            }
            hint={
              down > 0 && !tooBig
                ? `Restante de ${money(total - down)} no dia combinado.`
                : "Opcional. Em branco, o total inteiro fica para o dia combinado."
            }
          >
            <MoneyInput id="down_payment" value={downPayment} onChange={onDownPaymentChange} />
          </Field>
        </>
      )}
    </div>
  );
};
