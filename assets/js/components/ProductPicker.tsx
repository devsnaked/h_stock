import * as React from "react";
import { Plus } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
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
import { UnitToggle } from "@/components/UnitToggle";
import {
  moneyInput,
  parseNumber,
  priceIn,
  toGrams,
  unitLabel,
  unitPrice,
  weight,
} from "@/lib/format";
import type { Batch, DiscountType, Product, Unit } from "@/types";

/**
 * Linha do carrinho. A chave é o **lote** e o **preço**: dois lotes do mesmo
 * produto custaram preços diferentes e são duas linhas no pedido; o mesmo
 * lote a preços diferentes (escolhido, ou pelo custo) também.
 */
export type CartItem = {
  productId: string;
  batchId: string;
  name: string;
  batchLabel: string;
  grams: number;
  /** Prévia: o preço que vale é o que o servidor grava. */
  pricePerGram: number;
  total: number;
  /** Pelo valor de custo do produto (o mínimo da faixa). */
  atCost: boolean;
  /**
   * Preço escolhido por quem gerencia o estoque, como foi digitado ("55,00")
   * na unidade do produto. `null`: o preço de venda, que é o do balcão.
   */
  price: string | null;
  priceUnit: Unit;
};

/** Chave da linha no carrinho: lote e preço. */
export const cartKey = (item: { batchId: string | null; atCost: boolean; pricePerGram: number }) =>
  `${item.batchId}:${item.atCost ? "custo" : item.pricePerGram.toFixed(6)}`;

/** A faixa de preço do produto, por grama: valor de custo até o preço de venda. */
export const priceRange = (product: Product) => ({
  min: product.minPricePerGram ?? product.pricePerGram,
  max: product.pricePerGram,
});

/**
 * Escolher produto, dizer de qual lote sai, pesar e adicionar — o gesto que
 * mais se repete na tela.
 *
 * O lote é escolhido aqui porque é ele que carrega o custo daquela
 * mercadoria: sem essa escolha o lucro da venda seria um chute. Produto com
 * um lote só já vem escolhido, para não custar um toque a mais no balcão.
 *
 * Quem gerencia o estoque escolhe também o **preço**, dentro da faixa do
 * produto (do valor de custo ao preço de venda). "Pelo custo" (o mínimo) é
 * desconto, e aparece para todo mundo que vende.
 */
export const ProductPicker: React.FC<{
  products: Product[];
  /** Quem gerencia o estoque escolhe o preço; para os outros o campo nem aparece. */
  choosesPrice?: boolean;
  onAdd: (item: CartItem) => void;
}> = ({ products, choosesPrice = false, onAdd }) => {
  const [productId, setProductId] = React.useState<string>("");
  const [batchId, setBatchId] = React.useState<string>("");
  const [quantity, setQuantity] = React.useState("");
  const [unit, setUnit] = React.useState<Unit>("kg");
  const [price, setPrice] = React.useState("");
  const [atCost, setAtCost] = React.useState(false);
  const [error, setError] = React.useState<string | undefined>();
  const [priceError, setPriceError] = React.useState<string | undefined>();

  const product = products.find((entry) => entry.id === productId);
  const batches: Batch[] = product?.batches ?? [];
  const batch = batches.find((entry) => entry.id === batchId);
  const range = product ? priceRange(product) : null;
  const hasRange = product?.minPricePerGram != null;

  React.useEffect(() => {
    if (!product) return;

    setUnit(product.unit);
    // Cada produto começa no preço de venda: é o normal, e baixar é escolha.
    setPrice(moneyInput(priceIn(product.pricePerGram, product.unit)));
    setAtCost(false);
    // Um lote só: escolhe sozinho. Vários: a pessoa decide de qual tira.
    setBatchId(product.batches?.length === 1 ? product.batches[0].id : "");
  }, [product]);

  const add = () => {
    const parsed = parseNumber(quantity);

    if (!product || !range) return setError("Escolha um produto.");
    if (!batch) return setError("Escolha o lote.");
    if (parsed === null || parsed <= 0) return setError("Informe um peso válido.");

    const grams = toGrams(parsed, unit);

    if (grams > batch.remainingGrams) {
      return setError(`Neste lote há ${weight(batch.remainingGrams)}.`);
    }

    let pricePerGram = product.pricePerGram;

    if (atCost) {
      pricePerGram = range.min;
    } else if (choosesPrice) {
      const typed = parseNumber(price);
      if (typed === null) return setPriceError("Informe o preço.");

      pricePerGram = product.unit === "kg" ? typed / 1000 : typed;

      // Meio centavo de folga: a conta em ponto flutuante não pode recusar o
      // próprio mínimo. Quem confere de verdade é o servidor, em decimal.
      const slack = product.unit === "kg" ? 0.000005 : 0.005;
      if (pricePerGram < range.min - slack || pricePerGram > range.max + slack) {
        return setPriceError(
          `O preço tem de ficar entre ${unitPrice(priceIn(range.min, product.unit))} e ${unitPrice(priceIn(range.max, product.unit))} por ${unitLabel(product.unit)}.`,
        );
      }
    }

    onAdd({
      productId: product.id,
      batchId: batch.id,
      name: product.name,
      batchLabel: batch.label,
      grams,
      pricePerGram,
      total: grams * pricePerGram,
      atCost,
      price: choosesPrice && !atCost ? price : null,
      priceUnit: product.unit,
    });

    setQuantity("");
    setError(undefined);
    setPriceError(undefined);
  };

  return (
    <Card>
      <CardContent className="space-y-3 p-4">
        <Field label="Produto">
          <Select value={productId} onValueChange={setProductId}>
            <SelectTrigger aria-label="Produto">
              <SelectValue placeholder="Escolher produto" />
            </SelectTrigger>
            <SelectContent>
              {products.map((entry) => (
                <SelectItem key={entry.id} value={entry.id}>
                  {entry.name} · {weight(entry.stockGrams)}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </Field>

        {product && (
          <p className="text-xs text-muted-foreground">
            {unitPrice(priceIn(product.pricePerGram, product.unit))} / {unitLabel(product.unit)} ·
            disponível {weight(product.stockGrams)}
          </p>
        )}

        {product && batches.length > 1 && (
          <Field label="Lote" hint="De qual compra está saindo.">
            <Select value={batchId} onValueChange={setBatchId}>
              <SelectTrigger aria-label="Lote">
                <SelectValue placeholder="Escolher lote" />
              </SelectTrigger>
              <SelectContent>
                {batches.map((entry) => (
                  <SelectItem key={entry.id} value={entry.id}>
                    {entry.label} · {weight(entry.remainingGrams)}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </Field>
        )}

        {product && batches.length === 1 && (
          <p className="text-xs text-muted-foreground">lote {batches[0].label}</p>
        )}

        <Field label="Peso" htmlFor="quantity" error={error}>
          <div className="space-y-2">
            <Input
              id="quantity"
              inputMode="decimal"
              placeholder="0"
              value={quantity}
              onChange={(e) => setQuantity(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter") {
                  e.preventDefault();
                  add();
                }
              }}
              aria-invalid={Boolean(error)}
            />
            <UnitToggle value={unit} onChange={setUnit} />
          </div>
        </Field>

        {/* "Pelo custo" é desconto, e desconto todo mundo que vende dá; o
            preço livre dentro da faixa é só de quem gerencia o estoque. */}
        {product && range && (choosesPrice || hasRange) && (
          <div className="space-y-3 rounded-lg border border-border p-3">
            {choosesPrice && (
              <Field
                label={`Preço por ${unitLabel(product.unit)}`}
                htmlFor="item_price"
                error={priceError}
                hint={
                  hasRange
                    ? `De ${unitPrice(priceIn(range.min, product.unit))} (valor de custo) a ${unitPrice(priceIn(range.max, product.unit))} (preço de venda).`
                    : "Produto sem valor de custo cadastrado: vende pelo preço de venda."
                }
              >
                <MoneyInput
                  id="item_price"
                  value={atCost ? moneyInput(priceIn(range.min, product.unit)) : price}
                  onChange={setPrice}
                  disabled={atCost || !hasRange}
                />
              </Field>
            )}

            {hasRange && (
              <label className="flex items-center justify-between gap-3">
                <span className="space-y-0.5">
                  <span className="block text-sm font-medium">Pelo custo</span>
                  <span className="block text-xs text-muted-foreground">
                    {`Cobra o valor de custo: ${unitPrice(priceIn(range.min, product.unit))} / ${unitLabel(product.unit)}.`}
                  </span>
                </span>
                <Switch checked={atCost} onCheckedChange={setAtCost} aria-label="Pelo custo" />
              </label>
            )}
          </div>
        )}

        <Button variant="secondary" className="w-full" onClick={add}>
          <Plus className="size-4" />
          Adicionar ao pedido
        </Button>
      </CardContent>
    </Card>
  );
};

/**
 * Prévia do desconto. É só para a tela — quem calcula o valor gravado é o
 * `Core.Orders.Changes.BuildOrder` (e, na edição, o `EditItems`).
 */
export function previewDiscount(subtotal: number, type: DiscountType, rawValue: string): number {
  const value = parseNumber(rawValue) ?? 0;
  if (value <= 0) return 0;

  if (type === "percent") return Math.min((subtotal * value) / 100, subtotal);
  if (type === "amount") return Math.min(value, subtotal);
  return 0;
}
