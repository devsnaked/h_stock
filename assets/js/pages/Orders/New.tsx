import * as React from "react";
import { useForm } from "@inertiajs/react";
import { Trash2 } from "lucide-react";
import { AppLayout } from "@/layouts/AppLayout";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input, Textarea } from "@/components/ui/input";
import { MoneyInput } from "@/components/ui/money-input";
import { Field } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { AddressPicker } from "@/components/AddressPicker";
import { PaymentFields } from "@/components/PaymentFields";
import { PaymentMethodPicker } from "@/components/PaymentMethodPicker";
import type { PaymentMethod } from "@/types";
import { ProductPicker, cartKey, previewDiscount, type CartItem } from "@/components/ProductPicker";
import { Badge } from "@/components/ui/badge";
import { useAuth } from "@/hooks/useAuth";
import { toast } from "@/components/ui/sonner";
import { dateLabel, money, parseNumber, unitPrice, weight } from "@/lib/format";
import { fieldErrors } from "@/lib/errors";
import { cn } from "@/lib/utils";
import type { CustomerOption, DiscountType, Driver, Product, Unit } from "@/types";
import { CustomerPicker } from "@/components/CustomerPicker";

// O Radix não aceita `value=""` num item de Select (string vazia é o estado
// "sem seleção"), então "sem entregador" precisa de um valor próprio.
const UNASSIGNED = "sem-entregador";

type Props = {
  products: Product[];
  /** Entregadores ativos, para a venda já sair com dono. */
  drivers: Driver[];
  /** Hoje no fuso da loja: o vencimento da venda a prazo parte daqui. */
  today: string;
  /** O cadastro de clientes, quem deve primeiro. */
  customers: CustomerOption[];
};

export default function NewOrder({ products, drivers, today, customers }: Props) {
  const [cart, setCart] = React.useState<CartItem[]>([]);
  const { managesStock } = useAuth();

  const form = useForm({
    // Cliente do cadastro pelo id; cliente novo vai pelo nome (id vazio) e o
    // servidor cadastra dentro da mesma transação do pedido.
    customer_id: "",
    customer_name: "",
    note: "",
    discount_type: "none" as DiscountType,
    discount_value: "",
    // Entrega ligada por padrão: é o fluxo comum. Desligar marca o pedido
    // como retirada e o tira da fila de entrega.
    needs_delivery: true,
    delivery_address: "",
    // Vazio quer dizer "decide depois": o pedido entra na fila sem dono e
    // alguém despacha da tela do pedido.
    driver_id: "",
    // Coordenadas do endereço escolhido no mapa. Vão como texto porque é
    // assim que o formulário viaja; o servidor converte para decimal.
    delivery_lat: "",
    delivery_lon: "",
    // À vista por padrão: é o fluxo comum. A prazo leva o dia combinado com
    // o cliente, e o pedido fica em aberto até alguém dar baixa. A entrada é
    // a parte que o cliente já paga agora; o resto vence no dia combinado.
    on_credit: false,
    payment_due_on: "",
    down_payment: "",
    // Sem padrão de propósito: é o que decide se a finalização pede
    // comprovante, e um "Dinheiro" pré-marcado passaria sem ninguém escolher.
    payment_method: "" as PaymentMethod | "",
  });
  const { data, setData, post, processing } = form;
  const errors = fieldErrors(form.errors);

  // "Custo" no desconto: o pedido inteiro sai pelo valor de custo de cada
  // produto (o mínimo da faixa), em vez de um desconto sobre o total. É o
  // atalho "pelo custo" aplicado a todas as linhas — desconto como os outros,
  // e de qualquer um que vende.
  const [allAtCost, setAllAtCost] = React.useState(false);

  const minimumOf = (item: CartItem) =>
    products.find((product) => product.id === item.productId)?.minPricePerGram ?? null;

  const priceOf = (item: CartItem) =>
    allAtCost ? (minimumOf(item) ?? item.pricePerGram) : item.pricePerGram;

  // Produto cadastrado antes da faixa não tem valor de custo: não há como
  // vendê-lo "pelo custo", e o servidor recusaria.
  const withoutMinimum = allAtCost
    ? [...new Set(cart.filter((item) => minimumOf(item) === null).map((item) => item.name))]
    : [];

  const subtotal = cart.reduce((acc, item) => acc + item.grams * priceOf(item), 0);
  const discount = previewDiscount(subtotal, data.discount_type, data.discount_value);
  const total = Math.max(subtotal - discount, 0);

  // A prazo, a entrada sai agora e o resto vence no dia combinado. Prévia:
  // o servidor refaz e confere (entrada menor que o total).
  const downPayment = data.on_credit ? (parseNumber(data.down_payment) ?? 0) : 0;
  const downPaymentTooBig = downPayment > 0 && downPayment >= total - 0.005;

  // O piso do desconto, como o servidor confere: o total não fica abaixo da
  // soma dos valores de custo. Produto sem valor de custo não entra.
  const floor = cart.reduce((acc, item) => acc + item.grams * (minimumOf(item) ?? 0), 0);
  const maxDiscount = Math.max(subtotal - floor, 0);
  const discountTooBig = discount > maxDiscount + 0.005;

  const addItem = (item: CartItem) => {
    // Mesmo lote ao mesmo preço vira uma linha só — é o que o servidor faz,
    // então a tela precisa mostrar o mesmo. Lotes diferentes, ou o mesmo lote
    // a outro preço, ficam separados.
    const next = [...cart];
    const existing = next.findIndex((entry) => cartKey(entry) === cartKey(item));

    if (existing >= 0) {
      const grams = next[existing].grams + item.grams;
      next[existing] = { ...next[existing], grams, total: grams * item.pricePerGram };
    } else {
      next.push(item);
    }

    setCart(next);
  };

  const removeItem = (key: string) => setCart(cart.filter((item) => cartKey(item) !== key));

  const submit = (event: React.FormEvent) => {
    event.preventDefault();

    if (cart.length === 0) {
      toast.error("Adicione ao menos um produto ao pedido.");
      return;
    }

    if (withoutMinimum.length > 0) {
      toast.error(`Sem valor de custo cadastrado: ${withoutMinimum.join(", ")}.`);
      return;
    }

    if (discountTooBig) {
      toast.error(`O desconto passa do valor de custo dos produtos: até ${money(maxDiscount)}.`);
      return;
    }

    if (data.payment_method === "") {
      toast.error("Escolha como o cliente paga.");
      return;
    }

    if (data.on_credit && data.payment_due_on === "") {
      toast.error("Escolha o dia do pagamento da venda a prazo.");
      return;
    }

    if (downPaymentTooBig) {
      toast.error("A entrada precisa ser menor que o total; pago tudo agora, é à vista.");
      return;
    }

    // O carrinho é a fonte da verdade da tela; os itens vão em gramas, para
    // o servidor não refazer a conversão. O preço escolhido vai como foi
    // digitado, na unidade do produto: o servidor converte em decimal, sem a
    // imprecisão da conta em ponto flutuante. Pelo custo, preço nenhum: o
    // servidor lê o valor de custo do produto.
    form.transform((current) => ({
      ...current,
      items: cart.map((item) => ({
        product_id: item.productId,
        batch_id: item.batchId,
        quantity: String(item.grams),
        unit: "g" as Unit,
        at_cost: allAtCost || item.atCost,
        price: allAtCost ? null : item.price,
        price_unit: item.priceUnit,
      })),
    }));

    post("/pedidos");
  };

  return (
    <AppLayout title="Novo pedido" back="/pedidos">
      <form className="space-y-4" onSubmit={submit}>
        <ProductPicker products={products} choosesPrice={managesStock} onAdd={addItem} />

        <Card>
          <CardHeader>
            <CardTitle className="text-sm">
              Itens {cart.length > 0 && `(${cart.length})`}
            </CardTitle>
          </CardHeader>
          <CardContent>
            {cart.length === 0 ? (
              <p className="py-6 text-center text-sm text-muted-foreground">
                Nenhum item ainda. Escolha um produto acima.
              </p>
            ) : (
              <ul className="divide-y divide-border">
                {cart.map((item) => (
                  <li key={cartKey(item)} className="flex items-center gap-3 py-3">
                    <div className="min-w-0 flex-1">
                      <p className="truncate text-sm font-medium">{item.name}</p>
                      <p className="truncate text-xs text-muted-foreground">
                        {weight(item.grams)} × {unitPrice(priceOf(item))}/g ·{" "}
                        {item.batchLabel}
                      </p>
                      {(item.atCost || (allAtCost && minimumOf(item) !== null)) && (
                        <Badge variant="outline">pelo custo</Badge>
                      )}
                    </div>

                    <span className="shrink-0 text-sm font-semibold tabular-nums">
                      {money(item.grams * priceOf(item))}
                    </span>

                    <Button
                      variant="ghost"
                      size="icon"
                      className="shrink-0 text-muted-foreground hover:text-destructive"
                      onClick={() => removeItem(cartKey(item))}
                      aria-label={`Remover ${item.name}`}
                    >
                      <Trash2 className="size-4" />
                    </Button>
                  </li>
                ))}
              </ul>
            )}

            {errors.items && (
              <p className="pt-2 text-sm font-medium text-destructive">{errors.items}</p>
            )}
          </CardContent>
        </Card>

        <Card>
          <CardHeader>
            <CardTitle className="text-sm">Desconto</CardTitle>
          </CardHeader>
          <CardContent className="space-y-3">
            <div
              role="group"
              aria-label="Tipo de desconto"
              className="grid grid-cols-4 gap-1 rounded-lg bg-muted p-1"
            >
              {(
                [
                  ["none", "Nenhum"],
                  ["percent", "%"],
                  ["amount", "R$"],
                ] as const
              ).map(([value, label]) => (
                <button
                  key={value}
                  type="button"
                  onClick={() => {
                    setAllAtCost(false);
                    // Trocar % por R$ zera o campo: "10" quer dizer coisas
                    // muito diferentes nos dois, e aproveitar o número
                    // anterior daria um desconto que ninguém pediu.
                    setData((current) => ({
                      ...current,
                      discount_type: value,
                      discount_value: "",
                    }));
                  }}
                  aria-pressed={!allAtCost && data.discount_type === value}
                  className={
                    !allAtCost && data.discount_type === value
                      ? "h-9 rounded-md bg-card text-sm font-medium shadow-sm"
                      : "h-9 rounded-md text-sm font-medium text-muted-foreground"
                  }
                >
                  {label}
                </button>
              ))}

              <button
                type="button"
                onClick={() => {
                  // Pelo custo já é o preço mínimo: desconto por cima disso
                  // seria vender abaixo do que o produto pode sair.
                  setAllAtCost(true);
                  setData((current) => ({
                    ...current,
                    discount_type: "none",
                    discount_value: "",
                  }));
                }}
                aria-pressed={allAtCost}
                className={
                  allAtCost
                    ? "h-9 rounded-md bg-card text-sm font-medium shadow-sm"
                    : "h-9 rounded-md text-sm font-medium text-muted-foreground"
                }
              >
                Custo
              </button>
            </div>

            {allAtCost && (
              <p className="text-xs text-muted-foreground">
                Todos os itens saem pelo valor de custo do produto, o mínimo da faixa.
              </p>
            )}

            {withoutMinimum.length > 0 && (
              <p className="rounded-lg border border-warning/30 bg-warning/10 p-3 text-xs text-warning-foreground">
                Sem valor de custo cadastrado: {withoutMinimum.join(", ")}. Cadastre no produto
                ou tire o item.
              </p>
            )}

            {data.discount_type !== "none" && (
              <Field
                label={data.discount_type === "percent" ? "Porcentagem" : "Valor em reais"}
                htmlFor="discount_value"
                error={
                  errors.discount_value ??
                  (discountTooBig
                    ? `O desconto passa do valor de custo dos produtos: até ${money(maxDiscount)}.`
                    : undefined)
                }
                hint={
                  floor > 0 && cart.length > 0
                    ? `Até ${money(maxDiscount)}: o total não fica abaixo do valor de custo.`
                    : undefined
                }
              >
                {data.discount_type === "amount" ? (
                  <MoneyInput
                    id="discount_value"
                    value={data.discount_value}
                    onChange={(value) => setData("discount_value", value)}
                  />
                ) : (
                  <Input
                    id="discount_value"
                    inputMode="decimal"
                    placeholder="10"
                    value={data.discount_value}
                    onChange={(e) => setData("discount_value", e.target.value)}
                  />
                )}
              </Field>
            )}
          </CardContent>
        </Card>

        <Card>
          <CardHeader>
            <CardTitle className="text-sm">Pagamento</CardTitle>
          </CardHeader>
          <CardContent className="space-y-4">
            <PaymentMethodPicker
              value={data.payment_method}
              onChange={(method) => setData("payment_method", method)}
              error={errors.payment_method}
            />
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
          </CardContent>
        </Card>

        <Card>
          <CardContent className="space-y-4 p-4">
            <Field
              label="Cliente"
              htmlFor="customer_id"
              hint={
                data.on_credit
                  ? "Obrigatório: na venda a prazo é quem vai pagar."
                  : "Obrigatório. Não achou? Digite o nome para cadastrar."
              }
              error={errors.customer_id ?? errors.customer_name}
            >
              <CustomerPicker
                id="customer_id"
                customers={customers}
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

            <Field label="Observação" htmlFor="note" hint="Opcional.">
              <Textarea
                id="note"
                rows={2}
                value={data.note}
                onChange={(e) => setData("note", e.target.value)}
              />
            </Field>

            <label className="flex items-center justify-between gap-3 pt-1">
              <span className="space-y-0.5">
                <span className="block text-sm font-medium">Vai ser entregue</span>
                <span className="block text-xs text-muted-foreground">
                  Desligue para retirada no balcão — assim o pedido não entra na
                  fila de entrega.
                </span>
              </span>
              <Switch
                checked={data.needs_delivery}
                onCheckedChange={(checked) => setData("needs_delivery", checked)}
              />
            </label>

            {/* Endereço e entregador só existem quando há entrega: numa
                retirada seriam perguntas sem resposta. */}
            {data.needs_delivery && (
              <div className="space-y-4 border-t border-border pt-4">
                {/* O campo existe mesmo sem entregador cadastrado: escondê-lo
                    faria a venda parecer não ter essa escolha, quando o que
                    falta é gente na equipe. */}
                <Field
                  label="Entregador"
                  htmlFor="driver_id"
                  hint={
                    drivers.length > 0
                      ? "Opcional. Em branco, o pedido entra na fila e você escolhe depois, na tela do pedido."
                      : "Nenhum entregador ativo na equipe. O pedido entra na fila e espera — quem cadastra entregador é o administrador, em Equipe."
                  }
                  error={errors.driver_id}
                >
                  <Select
                    value={data.driver_id}
                    disabled={drivers.length === 0}
                    onValueChange={(value) =>
                      setData("driver_id", value === UNASSIGNED ? "" : value)
                    }
                  >
                    <SelectTrigger id="driver_id" aria-label="Entregador">
                      <SelectValue
                        placeholder={
                          drivers.length > 0 ? "Definir depois" : "Nenhum entregador cadastrado"
                        }
                      />
                    </SelectTrigger>
                    <SelectContent>
                      <SelectItem value={UNASSIGNED}>Definir depois</SelectItem>
                      {drivers.map((driver) => (
                        <SelectItem key={driver.id} value={driver.id}>
                          {driver.name}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </Field>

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
              </div>
            )}
          </CardContent>
        </Card>

        {/* Resumo fixo acima da barra de navegação: no celular, o total tem de
            estar sempre visível enquanto se monta o pedido. */}
        <div className="sticky bottom-16 z-20 rounded-xl border border-border bg-card p-4 shadow-lg">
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
            {downPayment > 0 && (
              <div className="flex justify-between text-muted-foreground">
                <dt>Entrada agora</dt>
                <dd className="tabular-nums">{money(downPayment)}</dd>
              </div>
            )}
            {data.on_credit && (
              <div className="flex justify-between text-muted-foreground">
                <dt>A prazo</dt>
                <dd className="tabular-nums">
                  {data.payment_due_on === ""
                    ? "escolha o dia"
                    : `${money(Math.max(total - downPayment, 0))} vence ${dateLabel(data.payment_due_on)}`}
                </dd>
              </div>
            )}
          </dl>

          <Button
            type="submit"
            size="lg"
            className="mt-3 w-full"
            disabled={processing || cart.length === 0}
          >
            {processing ? "Registrando..." : "Registrar pedido"}
          </Button>
        </div>
      </form>
    </AppLayout>
  );
}
