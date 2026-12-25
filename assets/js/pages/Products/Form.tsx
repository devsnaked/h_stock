import * as React from "react";
import { useForm } from "@inertiajs/react";
import { AppLayout } from "@/layouts/AppLayout";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { MoneyInput } from "@/components/ui/money-input";
import { Field } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { UnitToggle } from "@/components/UnitToggle";
import { moneyInput, priceIn, unitLabel } from "@/lib/format";
import { fieldErrors } from "@/lib/errors";
import type { Product, Unit } from "@/types";

type Props = { product: Product | null };

type Form = {
  name: string;
  unit: Unit;
  /**
   * Preço de venda na unidade escolhida — o máximo da faixa e o que o balcão
   * cobra. O servidor converte para preço por grama.
   */
  price: string;
  /** Valor de custo: o mínimo por que o produto pode ser vendido. */
  min_price: string;
  min_stock: string;
  initial_stock: string;
  /** Custo do estoque inicial, na unidade escolhida. */
  initial_cost: string;
  initial_batch_label: string;
  active: boolean;
};

export default function ProductForm({ product }: Props) {
  const editing = product !== null;

  const form = useForm<Form>({
    name: product?.name ?? "",
    unit: product?.unit ?? "kg",
    price: product
      ? moneyInput(priceIn(product.pricePerGram, product.unit))
      : "",
    min_price:
      product?.minPricePerGram != null
        ? moneyInput(priceIn(product.minPricePerGram, product.unit))
        : "",
    min_stock: product
      ? String(product.unit === "kg" ? product.minStockGrams / 1000 : product.minStockGrams)
      : "",
    initial_stock: "",
    initial_cost: "",
    initial_batch_label: "",
    active: product?.active ?? true,
  });

  const { data, setData, post, put, processing } = form;
  const errors = fieldErrors(form.errors);

  // Trocar a unidade troca o que o número quer dizer (62,00 por kg não é
  // 62,00 por grama), mas não o número: quem digitou decide o resto. Dinheiro
  // é sempre reais e centavos, nas duas.
  const chooseUnit = (unit: Unit) => setData("unit", unit);

  const submit = (event: React.FormEvent) => {
    event.preventDefault();
    if (editing) {
      put(`/produtos/${product.id}`);
    } else {
      post("/produtos");
    }
  };

  return (
    <AppLayout
      title={editing ? "Editar produto" : "Novo produto"}
      back={editing ? `/produtos/${product.id}` : "/produtos"}
    >
      <form className="space-y-4" onSubmit={submit}>
        <Card>
          <CardContent className="space-y-4 p-4">
            <Field label="Nome" htmlFor="name" error={errors.name}>
              <Input
                id="name"
                required
                autoFocus={!editing}
                value={data.name}
                onChange={(e) => setData("name", e.target.value)}
                aria-invalid={Boolean(errors.name)}
              />
            </Field>

            <Field
              label="Unidade de venda"
              hint="Como o produto é pesado no balcão. O preço é guardado sempre por grama."
            >
              <UnitToggle value={data.unit} onChange={chooseUnit} />
            </Field>

            <Field
              label={`Preço de venda por ${unitLabel(data.unit)} (máximo)`}
              htmlFor="price"
              error={errors.price_per_gram ?? errors.price}
              hint={
                data.unit === "kg"
                  ? "O que o balcão cobra, e o máximo do pedido. Ex.: 62,00 por kg."
                  : "O que o balcão cobra, e o máximo do pedido. Ex.: 0,85 por grama."
              }
            >
              <MoneyInput
                id="price"
                required
                value={data.price}
                onChange={(value) => setData("price", value)}
                aria-invalid={Boolean(errors.price_per_gram ?? errors.price)}
              />
            </Field>

            {/* A faixa do pedido: quem gerencia o estoque escolhe o preço de
                cada linha entre este e o de venda. Não é o custo do lote —
                o lucro continua saindo do que a compra custou. */}
            <Field
              label={`Valor de custo por ${unitLabel(data.unit)} (mínimo)`}
              htmlFor="min_price"
              error={errors.min_price_per_gram ?? errors.min_price}
              hint="O menor preço pelo qual o produto pode ser vendido no pedido."
            >
              <MoneyInput
                id="min_price"
                required
                value={data.min_price}
                onChange={(value) => setData("min_price", value)}
                aria-invalid={Boolean(errors.min_price_per_gram ?? errors.min_price)}
              />
            </Field>

            <Field
              label={`Estoque mínimo (${unitLabel(data.unit)})`}
              htmlFor="min_stock"
              error={errors.min_stock_grams}
              hint="Abaixo disso o produto aparece como estoque baixo."
            >
              <Input
                id="min_stock"
                inputMode="decimal"
                placeholder="0"
                value={data.min_stock}
                onChange={(e) => setData("min_stock", e.target.value)}
              />
            </Field>

            {!editing && (
              <>
                <Field
                  label={`Estoque inicial (${unitLabel(data.unit)})`}
                  htmlFor="initial_stock"
                  error={errors.initial_stock_grams}
                  hint="Vira o primeiro lote do produto."
                >
                  <Input
                    id="initial_stock"
                    inputMode="decimal"
                    placeholder="0"
                    value={data.initial_stock}
                    onChange={(e) => setData("initial_stock", e.target.value)}
                  />
                </Field>

                {/* Sem custo não há lucro: o campo aparece junto do estoque
                    inicial, e não numa tela separada depois. */}
                <Field
                  label={`Quanto pagou no estoque inicial (por ${unitLabel(data.unit)})`}
                  htmlFor="initial_cost"
                  error={errors.initial_cost_per_gram ?? errors.initial_cost}
                  hint="O custo desse primeiro lote. É dele que sai o lucro; sem isso, o lucro sai cheio."
                >
                  <MoneyInput
                    id="initial_cost"
                    value={data.initial_cost}
                    onChange={(value) => setData("initial_cost", value)}
                  />
                </Field>

                <Field
                  label="Nome do primeiro lote"
                  htmlFor="initial_batch_label"
                  hint="Opcional. Em branco vira a data de hoje."
                >
                  <Input
                    id="initial_batch_label"
                    placeholder="Compra de estreia"
                    value={data.initial_batch_label}
                    onChange={(e) => setData("initial_batch_label", e.target.value)}
                  />
                </Field>
              </>
            )}

            <label className="flex items-center justify-between gap-3 pt-1">
              <span className="space-y-0.5">
                <span className="block text-sm font-medium">À venda</span>
                <span className="block text-xs text-muted-foreground">
                  Produtos inativos não aparecem em novos pedidos.
                </span>
              </span>
              <Switch
                checked={data.active}
                onCheckedChange={(checked) => setData("active", checked)}
              />
            </label>
          </CardContent>
        </Card>

        {errors.form && (
          <p className="text-sm font-medium text-destructive">{errors.form}</p>
        )}

        <Button type="submit" size="lg" className="w-full" disabled={processing}>
          {processing ? "Salvando..." : editing ? "Salvar alterações" : "Cadastrar produto"}
        </Button>
      </form>
    </AppLayout>
  );
}
