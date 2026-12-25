import * as React from "react";
import { useForm } from "@inertiajs/react";
import { Trash2 } from "lucide-react";
import { AppLayout } from "@/layouts/AppLayout";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input, Textarea } from "@/components/ui/input";
import { Field } from "@/components/ui/label";
import { toast } from "@/components/ui/sonner";
import { Badge } from "@/components/ui/badge";
import { Switch } from "@/components/ui/switch";
import { useAuth } from "@/hooks/useAuth";
import { AddressPicker } from "@/components/AddressPicker";
import { PaymentFields } from "@/components/PaymentFields";
import { PaymentMethodPicker } from "@/components/PaymentMethodPicker";
import type { PaymentMethod } from "@/types";
import { ProductPicker, cartKey, previewDiscount, priceRange, type CartItem } from "@/components/ProductPicker";
import { MoneyInput } from "@/components/ui/money-input";
import { UnitToggle } from "@/components/UnitToggle";
import { fieldErrors } from "@/lib/errors";
import {
  dateLabel,
  dateTimeLabel,
  money,
  moneyInput,
  parseNumber,
  priceIn,
  toGrams,
  unitLabel,
  unitPrice,
  weight,
} from "@/lib/format";
import type { CustomerOption, Order, OrderItem, Product, Unit } from "@/types";
import { CustomerPicker } from "@/components/CustomerPicker";

type Props = {
  order: Order;
  /**
   * Produtos com lote em aberto, para incluir linha nova — e os que já estão
   * no pedido, para a faixa de preço de cada linha.
   */
  products: Product[];
  /** Hoje no fuso da loja: um vencimento novo parte daqui. */
  today: string;
  /** O cadastro de clientes, para trocar o cliente do pedido. */
  customers: CustomerOption[];
};

/**
 * Linha do pedido em edição. `id` existe na linha que já estava no pedido:
 * ela guarda o lote e o custo da venda, e o preço (`frozen`) enquanto ninguém
 * o muda. Linha sem `id` é nova.
 *
 * Quem gerencia o estoque muda o preço dentro da faixa do produto (`min` a
 * `max`, por grama), ou passa a linha pelo custo. `price` é o que está no
 * campo, na unidade do produto; só vai ao servidor se a pessoa mexeu nele.
 */
type Line = {
  key: string;
  id: string | null;
  productId: string;
  batchId: string | null;
  name: string;
  batchLabel: string | null;
  quantity: string;
  unit: Unit;
  atCost: boolean;
  wasAtCost: boolean;
  frozen: number;
  price: string;
  priceUnit: Unit;
  priceEdited: boolean;
  min: number | null;
  max: number | null;
};

/** Peso como a pessoa leria: 1500g aparece como "1,5" kg. */
function quantityIn(grams: number, unit: Unit): string {
  const value = unit === "kg" ? grams / 1000 : grams;
  return String(Number(value.toFixed(3))).replace(".", ",");
}

const gramsOf = (line: Line) => toGrams(parseNumber(line.quantity) ?? 0, line.unit);

/**
 * Prévia do preço por grama, com as mesmas regras do servidor: pelo custo é
 * o valor de custo de agora (ou o que a linha já tinha, se já era); preço
 * digitado vale o digitado; quem sai do custo sem preço volta ao de venda; o
 * resto guarda o da venda.
 */
function priceOf(line: Line): number {
  if (line.atCost) return line.wasAtCost ? line.frozen : (line.min ?? line.frozen);

  if (line.priceEdited) {
    const typed = parseNumber(line.price) ?? 0;
    return line.priceUnit === "kg" ? typed / 1000 : typed;
  }

  return line.wasAtCost ? (line.max ?? line.frozen) : line.frozen;
}

const keyOf = (line: Line) => cartKey({ ...line, pricePerGram: priceOf(line) });

function fromItem(item: OrderItem, products: Product[]): Line {
  const unit: Unit = item.grams >= 1000 ? "kg" : "g";
  const product = products.find((entry) => entry.id === item.productId);
  const priceUnit = product?.unit ?? "kg";
  const range = product ? priceRange(product) : null;

  return {
    key: item.id,
    id: item.id,
    productId: item.productId,
    batchId: item.batchId,
    name: item.productName,
    batchLabel: item.batchLabel,
    quantity: quantityIn(item.grams, unit),
    unit,
    atCost: item.atCost,
    wasAtCost: item.atCost,
    frozen: item.pricePerGram,
    price: moneyInput(priceIn(item.pricePerGram, priceUnit)),
    priceUnit,
    priceEdited: false,
    min: product?.minPricePerGram != null ? (range?.min ?? null) : null,
    max: range?.max ?? null,
  };
}

/**
 * Editar o pedido: dados do cliente, entrega, pagamento e os itens.
 *
 * Os itens mexem no estoque de verdade — peso a mais sai do lote, peso a
 * menos e linha removida voltam ao mesmo lote —, mas só quando a pessoa
 * salva, e tudo de uma vez. Linha que já estava mantém o preço da venda;
 * linha nova entra com o preço de agora. O desconto continua o mesmo,
 * refeito sobre o novo subtotal pelo servidor (o resumo aqui é só prévia).
 *
 * Quem editou e o que havia antes ficam no log de auditoria, que é do admin.
 */
export default function OrderEdit({ order, products, today, customers }: Props) {
  const delivery = order.deliveryStatus !== "not_required";
  const paid = order.paidAt !== null;
  const { managesStock } = useAuth();

  const originals = React.useMemo(
    () => (order.items ?? []).map((item) => fromItem(item, products)),
    [order.items, products],
  );
  const [lines, setLines] = React.useState<Line[]>(originals);

  const form = useForm({
    // Mesmo id de antes não muda nada no servidor. Nome só vai para cliente
    // novo: o `customerName` do pedido é o nome congelado da venda.
    customer_id: order.customerId ?? "",
    customer_name: "",
    note: order.note ?? "",
    delivery_address: order.deliveryAddress ?? "",
    delivery_lat: order.deliveryLat === null ? "" : String(order.deliveryLat),
    delivery_lon: order.deliveryLon === null ? "" : String(order.deliveryLon),
    on_credit: order.paymentDueOn !== null,
    payment_due_on: order.paymentDueOn ?? "",
    down_payment: order.downPayment > 0 ? moneyInput(order.downPayment) : "",
    payment_method: (order.paymentMethod ?? "") as PaymentMethod | "",
  });
  const { data, setData, put, processing } = form;
  const errors = fieldErrors(form.errors);

  const subtotal = lines.reduce((acc, line) => acc + gramsOf(line) * priceOf(line), 0);
  const discount = previewDiscount(subtotal, order.discountType, String(order.discountValue));
  const total = Math.max(subtotal - discount, 0);
  const downPayment = data.on_credit ? (parseNumber(data.down_payment) ?? 0) : 0;

  const updateLine = (key: string, changes: Partial<Line>) =>
    setLines((current) =>
      current.map((line) => (line.key === key ? { ...line, ...changes } : line)),
    );

  /**
   * O mesmo lote ao mesmo preço nunca vira duas linhas — é o que o servidor
   * faz. Lote que já está na lista ao mesmo preço soma na linha dele; lote de
   * uma linha que a pessoa tirou nesta edição volta a ser aquela linha, com o
   * preço da venda.
   */
  const addItem = (item: CartItem) => {
    const same = (line: Line) => keyOf(line) === cartKey(item);
    const current = lines.find(same);

    if (current) {
      updateLine(current.key, {
        quantity: quantityIn(gramsOf(current) + item.grams, current.unit),
      });
      return;
    }

    const original = originals.find(same);
    const unit: Unit = item.grams >= 1000 ? "kg" : "g";
    const product = products.find((entry) => entry.id === item.productId);
    const range = product ? priceRange(product) : null;

    setLines([
      ...lines,
      original
        ? { ...original, quantity: quantityIn(item.grams, original.unit) }
        : {
            key: cartKey(item),
            id: null,
            productId: item.productId,
            batchId: item.batchId,
            name: item.name,
            batchLabel: item.batchLabel,
            quantity: quantityIn(item.grams, unit),
            unit,
            atCost: item.atCost,
            wasAtCost: false,
            frozen: item.pricePerGram,
            price: item.price ?? moneyInput(priceIn(item.pricePerGram, item.priceUnit)),
            priceUnit: item.priceUnit,
            priceEdited: item.price !== null,
            min: product?.minPricePerGram != null ? (range?.min ?? null) : null,
            max: range?.max ?? null,
          },
    ]);
  };

  const submit = (event: React.FormEvent) => {
    event.preventDefault();

    if (!paid) {
      if (lines.length === 0) {
        toast.error("O pedido precisa de ao menos um item.");
        return;
      }

      if (lines.some((line) => gramsOf(line) <= 0)) {
        toast.error("Informe um peso válido para cada item.");
        return;
      }

      if (data.on_credit && data.payment_due_on === "") {
        toast.error("Escolha o dia do pagamento da venda a prazo.");
        return;
      }

      if (downPayment > 0 && downPayment >= total - 0.005) {
        toast.error("A entrada precisa ser menor que o total; pago tudo agora, é à vista.");
        return;
      }
    }

    // Os itens vão em gramas, como no registro — o servidor não refaz a
    // conversão. Conta paga não manda itens: eles não mudam mais.
    form.transform((current) => ({
      ...current,
      // Pedido antigo sem cliente pode continuar sem: campo vazio não vai,
      // e o nome congelado da venda fica como está.
      customer_id: current.customer_id || undefined,
      customer_name: current.customer_id ? undefined : current.customer_name || undefined,
      // Pedido antigo sem forma de pagamento continua editável sem escolher
      // uma; finalizado não troca a forma (o campo nem aparece).
      payment_method:
        current.payment_method === "" || order.finalizedAt ? undefined : current.payment_method,
      ...(paid
        ? {}
        : {
            items: lines.map((line) => {
              // Preço só vai se alguém o escolheu: devolver o mesmo número
              // arredondado para centavos mudaria o preço da venda sem
              // ninguém ter pedido.
              const price = !line.atCost && line.priceEdited ? line.price : null;
              const common = {
                quantity: String(gramsOf(line)),
                unit: "g",
                at_cost: line.atCost,
                price,
                price_unit: line.priceUnit,
              };

              return line.id
                ? { id: line.id, ...common }
                : { product_id: line.productId, batch_id: line.batchId, ...common };
            }),
          }),
    }));

    put(`/pedidos/${order.id}`);
  };

  return (
    <AppLayout title={`Editar pedido ${order.code}`} back={`/pedidos/${order.id}`}>
      <form className="space-y-4" onSubmit={submit}>
        {paid ? (
          <Card>
            <CardHeader>
              <CardTitle className="text-sm">Itens</CardTitle>
            </CardHeader>
            <CardContent className="space-y-3">
              <ul className="divide-y divide-border">
                {originals.map((line) => (
                  <li key={line.key} className="flex justify-between gap-3 py-2 text-sm">
                    <span className="truncate">{line.name}</span>
                    <span className="shrink-0 tabular-nums text-muted-foreground">
                      {weight(gramsOf(line))}
                    </span>
                  </li>
                ))}
              </ul>
              <p className="text-xs text-muted-foreground">
                O pagamento já foi registrado: os itens não mudam mais, para não reescrever
                quanto foi recebido.
              </p>
            </CardContent>
          </Card>
        ) : (
          <>
            <Card>
              <CardHeader>
                <CardTitle className="text-sm">Itens ({lines.length})</CardTitle>
              </CardHeader>
              <CardContent>
                {lines.length === 0 ? (
                  <p className="py-6 text-center text-sm text-muted-foreground">
                    Nenhum item. Inclua um produto abaixo.
                  </p>
                ) : (
                  <ul className="divide-y divide-border">
                    {lines.map((line) => (
                      <li key={line.key} className="space-y-2 py-3">
                        <div className="flex items-start gap-3">
                          <div className="min-w-0 flex-1">
                            <p className="truncate text-sm font-medium">{line.name}</p>
                            <p className="truncate text-xs text-muted-foreground">
                              {unitPrice(priceIn(priceOf(line), line.priceUnit))}/
                              {unitLabel(line.priceUnit)}
                              {line.batchLabel ? ` · ${line.batchLabel}` : ""}
                              {line.id ? "" : " · novo"}
                            </p>
                            {line.atCost && (
                              <Badge variant="outline" className="mt-1">
                                pelo custo
                              </Badge>
                            )}
                          </div>

                          <span className="shrink-0 text-sm font-semibold tabular-nums">
                            {money(gramsOf(line) * priceOf(line))}
                          </span>

                          <Button
                            variant="ghost"
                            size="icon"
                            className="-mt-2 shrink-0 text-muted-foreground hover:text-destructive"
                            onClick={() =>
                              setLines(lines.filter((entry) => entry.key !== line.key))
                            }
                            aria-label={`Remover ${line.name}`}
                          >
                            <Trash2 className="size-4" />
                          </Button>
                        </div>

                        <div className="grid grid-cols-[1fr_auto] gap-2">
                          <Input
                            inputMode="decimal"
                            aria-label={`Peso de ${line.name}`}
                            value={line.quantity}
                            onChange={(e) => updateLine(line.key, { quantity: e.target.value })}
                            aria-invalid={gramsOf(line) <= 0}
                          />
                          {/* Trocar a unidade converte o que está digitado:
                              1,5 kg vira 1500 g, não 1,5 g. */}
                          <UnitToggle
                            value={line.unit}
                            onChange={(unit) =>
                              updateLine(line.key, {
                                unit,
                                quantity: quantityIn(gramsOf(line), unit),
                              })
                            }
                          />
                        </div>

                        {/* "Pelo custo" é desconto: qualquer um que vende
                            liga. O preço livre dentro da faixa é de quem
                            gerencia o estoque. Sem faixa conhecida (produto
                            sem valor de custo), não há o que escolher. */}
                        {line.max !== null && line.min !== null && (
                          <div className="grid grid-cols-[1fr_auto] items-center gap-3">
                            {managesStock ? (
                              <MoneyInput
                                aria-label={`Preço de ${line.name} por ${unitLabel(line.priceUnit)}`}
                                value={
                                  line.atCost
                                    ? moneyInput(priceIn(priceOf(line), line.priceUnit))
                                    : line.price
                                }
                                disabled={line.atCost}
                                onChange={(value) =>
                                  updateLine(line.key, { price: value, priceEdited: true })
                                }
                              />
                            ) : (
                              <span />
                            )}
                            <label className="flex items-center gap-2 text-xs text-muted-foreground">
                              Pelo custo
                              <Switch
                                checked={line.atCost}
                                // Saindo do custo uma linha que veio assim, o
                                // campo mostra o preço de venda — é o que o
                                // servidor aplica sem preço escolhido.
                                onCheckedChange={(checked) =>
                                  updateLine(
                                    line.key,
                                    !checked && line.wasAtCost && line.max !== null
                                      ? {
                                          atCost: false,
                                          price: moneyInput(priceIn(line.max, line.priceUnit)),
                                          priceEdited: false,
                                        }
                                      : { atCost: checked },
                                  )
                                }
                                aria-label={`${line.name} pelo custo`}
                              />
                            </label>
                            {managesStock && (
                              <p className="col-span-2 text-xs text-muted-foreground">
                                De {unitPrice(priceIn(line.min, line.priceUnit))} a{" "}
                                {unitPrice(priceIn(line.max, line.priceUnit))} por{" "}
                                {unitLabel(line.priceUnit)}.
                              </p>
                            )}
                          </div>
                        )}
                      </li>
                    ))}
                  </ul>
                )}

                {errors.items && (
                  <p className="pt-2 text-sm font-medium text-destructive">{errors.items}</p>
                )}
              </CardContent>
            </Card>

            {/* A lista traz também os produtos do pedido (para a faixa de
                cada linha); incluir linha nova é só do que está à venda. */}
            <ProductPicker
              products={products.filter((product) => product.active && product.stockGrams > 0)}
              choosesPrice={managesStock}
              onAdd={addItem}
            />
          </>
        )}

        <Card>
          <CardContent className="space-y-4 p-4">
            <Field
              label="Cliente"
              htmlFor="customer_id"
              hint={
                data.on_credit && !paid
                  ? "Obrigatório na venda a prazo: é quem vai pagar."
                  : undefined
              }
              error={errors.customer_id ?? errors.customer_name}
            >
              <CustomerPicker
                id="customer_id"
                customers={customers}
                fallbackName={order.customerName}
                value={{
                  customerId: data.customer_id || null,
                  newName: data.customer_id ? null : data.customer_name || null,
                }}
                onChange={({ customerId, newName }) =>
                  setData((current) => ({
                    ...current,
                    customer_id: customerId ?? "",
                    customer_name: newName ?? "",
                  }))
                }
              />
            </Field>

            <Field label="Observação" htmlFor="note" hint="Opcional." error={errors.note}>
              <Textarea
                id="note"
                rows={2}
                value={data.note}
                onChange={(e) => setData("note", e.target.value)}
              />
            </Field>
          </CardContent>
        </Card>

        {delivery && (
          <Card>
            <CardHeader>
              <CardTitle className="text-sm">Entrega</CardTitle>
            </CardHeader>
            <CardContent className="space-y-2">
              <AddressPicker
                address={data.delivery_address}
                lat={parseNumber(data.delivery_lat)}
                lon={parseNumber(data.delivery_lon)}
                onChange={({ address, lat, lon }) =>
                  setData((current) => ({
                    ...current,
                    delivery_address: address,
                    delivery_lat: lat === null ? "" : String(lat),
                    delivery_lon: lon === null ? "" : String(lon),
                  }))
                }
              />
              {errors.delivery_address && (
                <p className="text-xs font-medium text-destructive">{errors.delivery_address}</p>
              )}
            </CardContent>
          </Card>
        )}

        <Card>
          <CardHeader>
            <CardTitle className="text-sm">Pagamento</CardTitle>
          </CardHeader>
          <CardContent className="space-y-4">
            {order.finalizedAt === null && (
              <PaymentMethodPicker
                value={data.payment_method}
                onChange={(method) => setData("payment_method", method)}
                error={errors.payment_method}
              />
            )}
            {/* Depois da baixa a forma de pagamento é história: trocar o
                vencimento de uma conta paga reescreveria se ela foi paga em
                dia. */}
            {paid ? (
              <p className="text-sm text-muted-foreground">
                A prazo, vencia em {dateLabel(order.paymentDueOn ?? "")}, pago em{" "}
                {dateTimeLabel(order.paidAt ?? "")}
                {order.downPayment > 0 ? ` (entrada de ${money(order.downPayment)} na venda)` : ""}
                . A forma de pagamento não muda mais.
              </p>
            ) : (
              <PaymentFields
                today={today}
                onCredit={data.on_credit}
                dueOn={data.payment_due_on}
                downPayment={data.down_payment}
                total={total}
                error={errors.payment_due_on}
                downPaymentError={errors.down_payment}
                onCreditChange={(value) => setData("on_credit", value)}
                onDueOnChange={(value) => setData("payment_due_on", value)}
                onDownPaymentChange={(value) => setData("down_payment", value)}
              />
            )}
          </CardContent>
        </Card>

        {errors.form && <p className="text-sm font-medium text-destructive">{errors.form}</p>}

        {/* Resumo fixo como no registro: mexendo nos itens, o total novo tem
            de estar à vista antes de salvar. */}
        <div className="sticky bottom-16 z-20 rounded-xl border border-border bg-card p-4 shadow-lg">
          {!paid && (
            <dl className="space-y-1 text-sm">
              <div className="flex justify-between text-muted-foreground">
                <dt>Subtotal</dt>
                <dd className="tabular-nums">{money(subtotal)}</dd>
              </div>
              {discount > 0 && (
                <div className="flex justify-between text-muted-foreground">
                  <dt>Desconto</dt>
                  <dd className="tabular-nums">- {money(discount)}</dd>
                </div>
              )}
              <div className="flex justify-between border-t border-border pt-1 text-base font-semibold">
                <dt>Total</dt>
                <dd className="tabular-nums">{money(total)}</dd>
              </div>
              {Math.abs(total - order.total) >= 0.005 && (
                <div className="flex justify-between text-xs text-muted-foreground">
                  <dt>Antes</dt>
                  <dd className="tabular-nums">{money(order.total)}</dd>
                </div>
              )}
            </dl>
          )}

          <Button
            type="submit"
            size="lg"
            className={paid ? "w-full" : "mt-3 w-full"}
            disabled={processing}
          >
            {processing ? "Salvando..." : "Salvar alterações"}
          </Button>
        </div>
      </form>
    </AppLayout>
  );
}
