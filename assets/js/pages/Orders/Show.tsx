import * as React from "react";
import { Link, router, useForm } from "@inertiajs/react";
import { toast } from "sonner";
import {
  BadgeCheck,
  Bike,
  CalendarClock,
  Circle,
  CircleCheck,
  FileText,
  Image as ImageIcon,
  MapPin,
  Navigation,
  Paperclip,
  Pencil,
  Share2,
  Trash2,
} from "lucide-react";
import { AppLayout } from "@/layouts/AppLayout";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { Textarea } from "@/components/ui/input";
import { Field } from "@/components/ui/label";
import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { DeliveryBadge } from "@/components/DeliveryBadge";
import { PaymentBadge } from "@/components/PaymentBadge";
import { AddressMap } from "@/components/AddressMap";
import { MoneyInput } from "@/components/ui/money-input";
import { PAYMENT_METHOD_LABEL, PaymentMethodPicker } from "@/components/PaymentMethodPicker";
import { useAuth } from "@/hooks/useAuth";
import { fieldErrors } from "@/lib/errors";
import {
  dateLabel,
  dateTimeLabel,
  fileSize,
  money,
  moneyInput,
  parseNumber,
  unitPrice,
  weight,
} from "@/lib/format";
import { prepareReceipt } from "@/lib/receipt";
import { shareTrackingLink } from "@/lib/share";
import type { Driver, Order, PaymentMethod, PaymentReceipt } from "@/types";

type Props = { order: Order; drivers: Driver[]; receiptMaxBytes: number };

export default function OrderShow({ order, drivers, receiptMaxBytes }: Props) {
  const cancelled = order.status === "cancelled";
  const { isDriver, readOnly } = useAuth();

  return (
    <AppLayout
      title={`Pedido ${order.code}`}
      subtitle={dateTimeLabel(order.insertedAt)}
      back="/pedidos"
    >
      <div className="space-y-4">
        {cancelled && (
          <div className="rounded-xl border border-destructive/30 bg-destructive/10 p-4">
            <p className="text-sm font-medium text-destructive">Pedido cancelado</p>
            <p className="text-xs text-destructive/80">
              Os itens voltaram para o estoque
              {order.cancelledAt ? ` em ${dateTimeLabel(order.cancelledAt)}` : ""}.
            </p>
          </div>
        )}

        {!cancelled && order.deliveryStatus !== "not_required" && (
          <Delivery order={order} drivers={drivers} />
        )}

        {/* Link do cliente: só chega para o balcão, e só vale mandar enquanto
            o pedido está na rua. */}
        {!cancelled && order.deliveryStatus === "out_for_delivery" && order.trackingPath && (
          <TrackingLink order={order} trackingPath={order.trackingPath} />
        )}

        {/* Venda a prazo: quando vence, quanto já entrou e quanto falta. Fica
            logo abaixo da entrega porque, num pedido a prazo, receber é a
            outra coisa que se vem fazer nesta tela. */}
        {order.paymentDueOn !== null && <Payment order={order} />}

        {/* Comprovantes: o campo só chega para quem gerencia pedidos. */}
        {order.receipts !== undefined && (
          <Receipts order={order} receipts={order.receipts} maxBytes={receiptMaxBytes} />
        )}

        {/* Finalizar: o mesmo público dos comprovantes (quem gerencia pedidos),
            que é quem confere se o dinheiro entrou. O visualizador vê a
            situação na linha "Situação" — o cartão é só a ação. */}
        {!cancelled &&
          !readOnly &&
          order.finalizedAt === null &&
          order.receipts !== undefined && <Finalize order={order} receipts={order.receipts} />}

        <Card>
          <CardHeader>
            <CardTitle className="text-sm">Itens</CardTitle>
          </CardHeader>
          <CardContent>
            <ul className="divide-y divide-border">
              {(order.items ?? []).map((item) => (
                <li key={item.id} className="flex items-center justify-between gap-3 py-3">
                  <div className="min-w-0">
                    <p className="truncate text-sm font-medium">{item.productName}</p>
                    <p className="truncate text-xs text-muted-foreground">
                      {weight(item.grams)} × {unitPrice(item.pricePerGram)}/g
                      {item.batchLabel ? ` · ${item.batchLabel}` : ""}
                    </p>
                    {item.atCost && (
                      <Badge variant="outline" className="mt-1">
                        pelo custo
                      </Badge>
                    )}
                    {item.totalCost !== undefined && (
                      <p className="text-xs text-muted-foreground">
                        custo {money(item.totalCost)}
                      </p>
                    )}
                  </div>
                  <span className="shrink-0 text-sm font-semibold tabular-nums">
                    {money(item.total)}
                  </span>
                </li>
              ))}
            </ul>

            <dl className="space-y-1 border-t border-border pt-3 text-sm">
              <div className="flex justify-between text-muted-foreground">
                <dt>Subtotal</dt>
                <dd className="tabular-nums">{money(order.subtotal)}</dd>
              </div>
              {order.discountTotal > 0 && (
                <div className="flex justify-between text-muted-foreground">
                  <dt>
                    Desconto
                    {order.discountType === "percent" && ` (${order.discountValue}%)`}
                  </dt>
                  <dd className="tabular-nums">- {money(order.discountTotal)}</dd>
                </div>
              )}
              <div className="flex justify-between border-t border-border pt-1 text-base font-semibold">
                <dt>Total</dt>
                <dd className="tabular-nums">{money(order.total)}</dd>
              </div>

              {/* Custo e lucro só chegam para quem gerencia estoque — o
                  backend simplesmente não manda os campos para os outros. */}
              {order.profit !== undefined && (
                <>
                  <div className="flex justify-between pt-1 text-muted-foreground">
                    <dt>Custo da mercadoria</dt>
                    <dd className="tabular-nums">{money(order.costTotal ?? 0)}</dd>
                  </div>
                  <div className="flex justify-between font-medium">
                    <dt>Lucro</dt>
                    <dd className="tabular-nums">{money(order.profit)}</dd>
                  </div>
                </>
              )}
            </dl>
          </CardContent>
        </Card>

        <Card>
          <CardContent className="space-y-2 p-4 text-sm">
            <Row
              label="Cliente"
              value={
                order.customerId ? (
                  <Link
                    href={`/clientes/${order.customerId}`}
                    className="underline underline-offset-4"
                  >
                    {order.customerName ?? "ver cliente"}
                  </Link>
                ) : (
                  (order.customerName ?? "não informado")
                )
              }
            />
            <Row label="Registrado por" value={order.userName ?? "—"} />
            <Row
              label="Pagamento"
              value={[
                order.paymentDueOn === null ? "à vista" : "a prazo",
                order.paymentMethod && PAYMENT_METHOD_LABEL[order.paymentMethod],
              ]
                .filter(Boolean)
                .join(" · ")}
            />
            {order.deliveryStatus === "not_required" && (
              <Row label="Entrega" value="retirada no balcão" />
            )}
            {order.note && <Row label="Observação" value={order.note} />}
            <Row
              label="Situação"
              value={
                cancelled ? (
                  <Badge variant="destructive">cancelado</Badge>
                ) : order.finalizedAt ? (
                  <Badge>finalizado</Badge>
                ) : (
                  <Badge variant="outline">a finalizar</Badge>
                )
              }
            />
            {order.finalizedAt && (
              <Row
                label="Finalizado"
                value={`${order.finalizedByName ?? "—"} · ${dateTimeLabel(order.finalizedAt)}`}
              />
            )}

            {/* Só o admin recebe estes campos — para os outros o servidor nem
                os manda. O que havia antes de cada edição está no log. */}
            {order.editedAt && (
              <div className="border-t border-border pt-2">
                <Row
                  label="Editado"
                  value={`${order.editedByName ?? "—"} · ${dateTimeLabel(order.editedAt)}`}
                />
                <Link
                  href={`/auditoria?tipo=pedidos&busca=${order.code}`}
                  className="mt-1 block text-right text-xs font-medium underline underline-offset-4"
                >
                  ver o que mudou
                </Link>
              </div>
            )}
          </CardContent>
        </Card>

        {/* O entregador abre esta tela para saber para onde ir; editar e
            cancelar venda são do balcão (e o visualizador só consulta). */}
        {!cancelled && !isDriver && !readOnly && (
          <div className="grid gap-2">
            <Button asChild variant="outline" className="w-full">
              <Link href={`/pedidos/${order.id}/editar`}>
                <Pencil className="size-4" />
                Editar pedido
              </Link>
            </Button>
            <CancelDialog order={order} />
          </div>
        )}
      </div>
    </AppLayout>
  );
}

/**
 * Fechar o pedido: o gestor confere e finaliza. A lista mostra o que falta,
 * na ordem em que costuma faltar; o botão só acende quando nada falta (o
 * servidor confere de novo — a lista é para a pessoa saber o que fazer).
 * Comprovante é sempre exigido — em dinheiro, a foto das notas serve.
 * Pedido antigo, sem forma de pagamento, a escolhe no diálogo.
 */
const Finalize: React.FC<{ order: Order; receipts: PaymentReceipt[] }> = ({
  order,
  receipts,
}) => {
  const [open, setOpen] = React.useState(false);
  const form = useForm({ payment_method: (order.paymentMethod ?? "") as PaymentMethod | "" });
  const method = form.data.payment_method === "" ? null : form.data.payment_method;

  const delivered = order.deliveryStatus === "delivered" || order.deliveryStatus === "not_required";
  const paid = order.paymentDueOn === null || order.paidAt !== null;
  const receiptOk = receipts.length > 0;

  const checks = [
    {
      ok: delivered,
      label: order.deliveryStatus === "not_required" ? "Retirada no balcão" : "Entrega concluída",
    },
    ...(order.paymentDueOn !== null
      ? [
          {
            ok: paid,
            label: paid
              ? "Comprovantes cobrem o restante"
              : `Comprovantes cobrem o restante (falta ${money(order.balanceDue)})`,
          },
        ]
      : []),
    {
      ok: receiptOk,
      label:
        method === "cash" ? "Comprovante anexado (foto do dinheiro serve)" : "Comprovante anexado",
    },
    ...(order.paymentMethod === null
      ? [{ ok: method !== null, label: "Forma de pagamento (escolha ao finalizar)" }]
      : []),
  ];

  // A forma de pagamento ainda pode ser escolhida no diálogo; o resto não se resolve aqui.
  const ready = delivered && paid && receiptOk;

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center gap-2 text-sm">
          <BadgeCheck className="size-4 text-muted-foreground" />
          Finalizar pedido
        </CardTitle>
      </CardHeader>

      <CardContent className="space-y-3">
        <ul className="space-y-1.5 text-sm">
          {checks.map((check) => (
            <li key={check.label} className="flex items-center gap-2">
              {check.ok ? (
                <CircleCheck className="size-4 shrink-0 text-success" />
              ) : (
                <Circle className="size-4 shrink-0 text-muted-foreground" />
              )}
              <span className={check.ok ? "" : "text-muted-foreground"}>{check.label}</span>
            </li>
          ))}
        </ul>

        <Dialog open={open} onOpenChange={setOpen}>
          <DialogTrigger asChild>
            <Button className="h-11 w-full" disabled={!ready}>
              Finalizar pedido
            </Button>
          </DialogTrigger>

          <DialogContent>
            <DialogHeader>
              <DialogTitle>Finalizar o pedido {order.code}?</DialogTitle>
              <DialogDescription>
                O pedido fecha com o seu nome: a forma de pagamento e os comprovantes não mudam
                mais, e a entrega não volta para a fila.
              </DialogDescription>
            </DialogHeader>

            {order.paymentMethod === null && (
              <PaymentMethodPicker
                value={form.data.payment_method}
                onChange={(value) => form.setData("payment_method", value)}
                error={fieldErrors(form.errors).payment_method}
              />
            )}

            <DialogFooter>
              <DialogClose asChild>
                <Button variant="outline">Voltar</Button>
              </DialogClose>
              <Button
                disabled={form.processing || method === null || !ready}
                onClick={() =>
                  form.post(`/pedidos/${order.id}/finalizar`, {
                    preserveScroll: true,
                    onSuccess: () => setOpen(false),
                  })
                }
              >
                {form.processing ? "Finalizando..." : "Finalizar"}
              </Button>
            </DialogFooter>
          </DialogContent>
        </Dialog>
      </CardContent>
    </Card>
  );
};

/**
 * O link de acompanhamento do cliente: o botão principal manda pelo
 * compartilhar do celular (WhatsApp, SMS…); o outro abre a mesma página que o
 * cliente vê, para conferir. Só chega a quem vende — o servidor não manda
 * `trackingPath` para o entregador nem para o visualizador que só consulta.
 */
const TrackingLink: React.FC<{ order: Order; trackingPath: string }> = ({
  order,
  trackingPath,
}) => (
  <Card>
    <CardContent className="space-y-3 p-4">
      <div className="flex items-start gap-3">
        <Navigation className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
        <p className="text-sm">
          O pedido está a caminho. Mande o link para o cliente acompanhar o entregador no mapa.
        </p>
      </div>
      <div className="grid grid-cols-[1fr_auto] gap-2">
        <Button className="h-11" onClick={() => void shareTrackingLink({ ...order, trackingPath })}>
          <Share2 className="size-4" />
          Enviar link ao cliente
        </Button>
        <Button asChild variant="outline" className="h-11">
          <a href={trackingPath} target="_blank" rel="noopener">
            Abrir
          </a>
        </Button>
      </div>
    </CardContent>
  </Card>
);

/**
 * Venda a prazo: o dia combinado, quanto já entrou e quanto falta.
 *
 * Receber é anexar comprovante com o valor pago (cartão de comprovantes);
 * quando os comprovantes cobrem o restante, o servidor marca o pedido como
 * quitado. Pedido cancelado mostra o vencimento só como histórico.
 */
const Payment: React.FC<{ order: Order }> = ({ order }) => (
  <Card>
    <CardHeader className="flex-row items-center justify-between">
      <CardTitle className="flex items-center gap-2 text-sm">
        <CalendarClock className="size-4 text-muted-foreground" />
        Pagamento a prazo
      </CardTitle>
      <PaymentBadge order={order} />
    </CardHeader>

    <CardContent className="space-y-3 text-sm">
      <Row label="Vence em" value={dateLabel(order.paymentDueOn ?? "")} />
      {/* A entrada foi paga no balcão, na venda; os comprovantes abatem o
          resto aos poucos. Restante é o que ainda falta. */}
      {order.downPayment > 0 && (
        <Row label="Entrada (paga na venda)" value={money(order.downPayment)} />
      )}
      {order.amountReceived > 0 && (
        <Row label="Recebido (comprovantes)" value={money(order.amountReceived)} />
      )}
      {(order.downPayment > 0 || order.amountReceived > 0) && (
        <Row label="Restante" value={money(order.balanceDue)} />
      )}
      {order.paidAt !== null && <Row label="Quitado em" value={dateTimeLabel(order.paidAt)} />}

      {order.paymentOverdue && (
        <p className="rounded-lg border border-warning/30 bg-warning/10 p-3 text-xs text-warning-foreground">
          O dia combinado já passou e ainda faltam {money(order.balanceDue)}. Quando o cliente
          pagar, anexe o comprovante com o valor.
        </p>
      )}
    </CardContent>
  </Card>
);

/**
 * Comprovantes de pagamento: a foto ou o PDF que o cliente mandou (em
 * dinheiro, a foto das notas).
 *
 * A prazo, com saldo em aberto, cada comprovante leva o valor pago, que sai
 * do restante — escolher o arquivo abre a folha que pergunta quanto. O
 * servidor confere o valor de novo e quita o pedido quando cobre tudo.
 *
 * Tocar no arquivo abre em outra aba (o navegador do celular já sabe mostrar
 * foto e PDF). A foto é reduzida aqui antes de subir — ver `prepareReceipt`.
 * Remover pede confirmação: o arquivo não volta, só a linha no log.
 */
const Receipts: React.FC<{ order: Order; receipts: PaymentReceipt[]; maxBytes: number }> = ({
  order,
  receipts,
  maxBytes,
}) => {
  const { readOnly } = useAuth();
  const input = React.useRef<HTMLInputElement>(null);
  const [uploading, setUploading] = React.useState(false);
  // Arquivo já preparado esperando o valor pago (só a prazo, com saldo).
  const [pending, setPending] = React.useState<File | null>(null);
  const [amount, setAmount] = React.useState("");

  const credit = order.paymentDueOn !== null && order.status !== "cancelled";
  const asksAmount = credit && order.balanceDue > 0;

  const parsedAmount = parseNumber(amount);
  const amountError =
    parsedAmount === null || parsedAmount <= 0
      ? "Informe quanto o cliente pagou."
      : Math.round(parsedAmount * 100) > Math.round(order.balanceDue * 100)
        ? `Passa do restante (${money(order.balanceDue)}).`
        : undefined;

  const send = (file: File, paid: string | null) => {
    setUploading(true);
    router.post(
      `/pedidos/${order.id}/comprovantes`,
      paid === null ? { file } : { file, amount: paid },
      {
        forceFormData: true,
        preserveScroll: true,
        onSuccess: () => setPending(null),
        onFinish: () => setUploading(false),
      },
    );
  };

  const pick = async (picked: File | undefined) => {
    if (!picked) return;
    setUploading(true);

    const file = await prepareReceipt(picked);
    setUploading(false);

    if (file.size > maxBytes) {
      toast.error(`O arquivo tem ${fileSize(file.size)}; o limite é ${fileSize(maxBytes)}.`);
      return;
    }

    if (asksAmount) {
      setAmount(moneyInput(order.balanceDue));
      setPending(file);
    } else {
      send(file, null);
    }
  };

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center gap-2 text-sm">
          <Paperclip className="size-4 text-muted-foreground" />
          Comprovantes
        </CardTitle>
      </CardHeader>

      <CardContent className="space-y-3">
        {credit && (
          <p className="text-sm">
            {order.balanceDue <= 0
              ? "Quitado"
              : `Recebido ${money(order.amountReceived)} de ${money(order.total - order.downPayment)} · falta ${money(order.balanceDue)}`}
          </p>
        )}

        {receipts.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhum comprovante anexado.</p>
        ) : (
          <ul className="divide-y divide-border">
            {receipts.map((receipt) => (
              <ReceiptRow key={receipt.id} order={order} receipt={receipt} />
            ))}
          </ul>
        )}

        {!readOnly && (
          <>
            <input
              ref={input}
              type="file"
              accept="image/*,application/pdf"
              className="hidden"
              onChange={(event) => {
                const file = event.target.files?.[0];
                event.target.value = "";
                void pick(file);
              }}
            />
            <Button
              variant="outline"
              className="h-11 w-full"
              disabled={uploading}
              onClick={() => input.current?.click()}
            >
              <Paperclip className="size-4" />
              {uploading ? "Enviando..." : "Anexar comprovante"}
            </Button>
            <p className="text-xs text-muted-foreground">
              Foto ou PDF, até {fileSize(maxBytes)}.
              {asksAmount && " Cada comprovante abate o valor pago do restante."}
              {order.paymentMethod === "cash" &&
                " Em dinheiro, uma foto das notas serve de comprovante."}
            </p>

            <Dialog
              open={pending !== null}
              onOpenChange={(open) => {
                if (!open && !uploading) setPending(null);
              }}
            >
              <DialogContent>
                <DialogHeader>
                  <DialogTitle>Quanto o cliente pagou?</DialogTitle>
                  <DialogDescription>
                    {pending?.name}: o valor sai do restante. Quando os comprovantes cobrem tudo,
                    o pedido fica quitado.
                  </DialogDescription>
                </DialogHeader>

                <Field
                  label="Valor pago"
                  htmlFor="receipt_amount"
                  hint={`Restante: ${money(order.balanceDue)}`}
                  error={amount === "" ? undefined : amountError}
                >
                  <MoneyInput
                    id="receipt_amount"
                    className="h-11"
                    value={amount}
                    onChange={setAmount}
                  />
                </Field>

                <DialogFooter>
                  <DialogClose asChild>
                    <Button variant="outline" disabled={uploading}>
                      Voltar
                    </Button>
                  </DialogClose>
                  <Button
                    disabled={uploading || amountError !== undefined}
                    onClick={() => pending && send(pending, amount)}
                  >
                    {uploading ? "Enviando..." : "Anexar comprovante"}
                  </Button>
                </DialogFooter>
              </DialogContent>
            </Dialog>
          </>
        )}
      </CardContent>
    </Card>
  );
};

const ReceiptRow: React.FC<{ order: Order; receipt: PaymentReceipt }> = ({ order, receipt }) => {
  const { readOnly } = useAuth();
  const Icon = receipt.contentType === "application/pdf" ? FileText : ImageIcon;
  const href = `/pedidos/${order.id}/comprovantes/${receipt.id}`;

  return (
    <li className="flex items-center gap-3 py-2">
      <a
        href={href}
        target="_blank"
        rel="noopener"
        className="flex min-h-11 min-w-0 flex-1 items-center gap-3 rounded-lg"
      >
        <Icon className="size-5 shrink-0 text-muted-foreground" />
        <span className="min-w-0">
          <span className="block truncate text-sm font-medium underline underline-offset-4">
            {receipt.filename}
          </span>
          <span className="block truncate text-xs text-muted-foreground">
            {receipt.amount !== null && (
              <span className="font-medium text-foreground">{money(receipt.amount)} · </span>
            )}
            {fileSize(receipt.size)} · {receipt.userName ?? "—"} ·{" "}
            {dateTimeLabel(receipt.insertedAt)}
          </span>
        </span>
      </a>

      {/* Pedido finalizado não perde o comprovante (o domínio recusa): o
          botão nem aparece. Nem para o visualizador, que só consulta. */}
      {order.finalizedAt === null && !readOnly && (
      <AlertDialog>
        <AlertDialogTrigger asChild>
          <Button
            variant="ghost"
            size="icon"
            className="size-11 shrink-0 text-muted-foreground"
            aria-label={`Remover ${receipt.filename}`}
          >
            <Trash2 className="size-4" />
          </Button>
        </AlertDialogTrigger>

        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Remover o comprovante?</AlertDialogTitle>
            <AlertDialogDescription>
              {receipt.filename} sai do pedido {order.code} e o arquivo não pode ser
              recuperado. A remoção fica no log de auditoria com o seu nome.
            </AlertDialogDescription>
          </AlertDialogHeader>

          <AlertDialogFooter>
            <AlertDialogCancel>Voltar</AlertDialogCancel>
            <AlertDialogAction
              onClick={() => router.delete(`/pedidos/${order.id}/comprovantes/${receipt.id}`, {
                preserveScroll: true,
              })}
            >
              Remover
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
      )}
    </li>
  );
};

/**
 * Controle da entrega: para onde vai, quem está levando, o que já aconteceu e
 * o botão do estágio atual.
 *
 * A tela é a mesma para o balcão e para o entregador — muda o que cada um
 * pode fazer. Quem está no balcão despacha e conserta; quem está na rua marca
 * a saída e a chegada, e por isso esses dois botões são os grandes.
 */
const Delivery: React.FC<{ order: Order; drivers: Driver[] }> = ({ order, drivers }) => {
  const { post, processing } = useForm({});
  const { isDriver, readOnly } = useAuth();
  const advance = (stage: string) => post(`/pedidos/${order.id}/entrega/${stage}`);

  const pending = order.deliveryStatus === "pending";

  return (
    <Card>
      <CardHeader className="flex-row items-center justify-between">
        <CardTitle className="text-sm">Entrega</CardTitle>
        <DeliveryBadge order={order} />
      </CardHeader>

      <CardContent className="space-y-4">
        <DeliveryAddress order={order} />

        <ol className="space-y-2 text-sm">
          <Step done label="Pedido registrado" at={order.insertedAt} />
          <Step
            done={order.driverId !== null}
            label={
              order.driverName
                ? `Enviado para ${order.driverName}`
                : "Aguardando um entregador"
            }
            at={order.assignedAt}
          />
          <Step
            done={order.deliveryStatus !== "pending"}
            label="Saiu para entrega"
            at={order.outForDeliveryAt}
          />
          <Step
            done={order.deliveryStatus === "delivered"}
            label="Entregue"
            at={order.deliveredAt}
          />
        </ol>

        {/* Despachar é do balcão, e só enquanto o pedido está na fila. */}
        {!isDriver && !readOnly && pending && (
          <DispatchDialog order={order} drivers={drivers} disabled={processing} />
        )}

        {!readOnly && pending && (
          <div className="grid gap-2">
            <Button size="lg" disabled={processing} onClick={() => advance("saiu")}>
              Saiu para entrega
            </Button>
            <Button
              variant="outline"
              size="sm"
              disabled={processing}
              onClick={() => advance("entregue")}
            >
              Já foi entregue
            </Button>
          </div>
        )}

        {!readOnly && order.deliveryStatus === "out_for_delivery" && (
          <Button
            size="lg"
            className="w-full"
            disabled={processing}
            onClick={() => advance("entregue")}
          >
            Confirmar entrega
          </Button>
        )}

        {/* Desfazer devolve o pedido à fila e tira o entregador — é conserto
            de marcação errada, e quem conserta é o balcão. */}
        {!isDriver && !readOnly && !pending && (
          <Button
            variant="ghost"
            size="sm"
            className="w-full text-muted-foreground"
            disabled={processing}
            onClick={() => advance("reabrir")}
          >
            Marquei sem querer, desfazer
          </Button>
        )}
      </CardContent>
    </Card>
  );
};

/**
 * Para onde vai o pedido. O mapa aparece quando o endereço foi localizado no
 * cadastro; o botão de rota abre o app de mapas do celular, que é onde o
 * entregador realmente navega.
 */
const DeliveryAddress: React.FC<{ order: Order }> = ({ order }) => {
  if (!order.deliveryAddress) return null;

  const located = order.deliveryLat !== null && order.deliveryLon !== null;

  return (
    <div className="space-y-2 rounded-lg border border-border bg-muted/50 p-3">
      <div className="flex items-start gap-2">
        <MapPin className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
        <p className="min-w-0 flex-1 text-sm">{order.deliveryAddress}</p>
      </div>

      {located && (
        <>
          <AddressMap
            lat={order.deliveryLat as number}
            lon={order.deliveryLon as number}
            label={order.deliveryAddress}
            className="h-44"
          />

          <Button asChild variant="outline" size="sm" className="w-full">
            <a
              href={`https://www.google.com/maps/dir/?api=1&destination=${order.deliveryLat},${order.deliveryLon}`}
              target="_blank"
              rel="noreferrer"
            >
              <Navigation className="size-4" />
              Traçar rota
            </a>
          </Button>
        </>
      )}
    </div>
  );
};

/**
 * Escolher para quem mandar o pedido pronto. É uma folha, e não um botão
 * direto, porque a escolha do entregador é uma decisão — e trocar depois
 * exige reabrir a entrega.
 */
const DispatchDialog: React.FC<{
  order: Order;
  drivers: Driver[];
  disabled: boolean;
}> = ({ order, drivers, disabled }) => {
  const [open, setOpen] = React.useState(false);
  const { data, setData, post, processing } = useForm({ driver_id: order.driverId ?? "" });

  if (drivers.length === 0) {
    return (
      <p className="rounded-lg border border-border p-3 text-xs text-muted-foreground">
        Nenhum entregador cadastrado. O admin cria o acesso em Equipe, com o
        perfil <strong className="text-foreground">Entregador</strong>.
      </p>
    );
  }

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button variant={order.driverId ? "outline" : "default"} size="sm" className="w-full" disabled={disabled}>
          <Bike className="size-4" />
          {order.driverId ? "Trocar o entregador" : "Enviar para um entregador"}
        </Button>
      </DialogTrigger>

      <DialogContent>
        <DialogHeader>
          <DialogTitle>Quem leva o pedido {order.code}?</DialogTitle>
          <DialogDescription>
            O pedido aparece na hora na tela de entregas dessa pessoa, com o
            endereço e o mapa.
          </DialogDescription>
        </DialogHeader>

        <form
          className="space-y-4"
          onSubmit={(event) => {
            event.preventDefault();
            post(`/pedidos/${order.id}/entregador`, { onSuccess: () => setOpen(false) });
          }}
        >
          <Field label="Entregador" htmlFor="driver_id">
            <Select value={data.driver_id} onValueChange={(value) => setData("driver_id", value)}>
              <SelectTrigger id="driver_id" aria-label="Entregador">
                <SelectValue placeholder="Escolher quem leva" />
              </SelectTrigger>
              <SelectContent>
                {drivers.map((driver) => (
                  <SelectItem key={driver.id} value={driver.id}>
                    {driver.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </Field>

          <DialogFooter>
            <DialogClose asChild>
              <Button variant="outline" size="sm">
                Voltar
              </Button>
            </DialogClose>
            <Button type="submit" size="sm" disabled={processing || data.driver_id === ""}>
              {processing ? "Enviando..." : "Enviar"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
};

const Step: React.FC<{ label: string; at?: string | null; done: boolean }> = ({
  label,
  at,
  done,
}) => (
  <li className="flex items-center gap-3">
    <span
      className={
        done
          ? "size-2.5 shrink-0 rounded-full bg-primary"
          : "size-2.5 shrink-0 rounded-full border border-border"
      }
    />
    <span className={done ? "font-medium" : "text-muted-foreground"}>{label}</span>
    {at && (
      <span className="ml-auto text-xs tabular-nums text-muted-foreground">
        {dateTimeLabel(at)}
      </span>
    )}
  </li>
);

const Row: React.FC<{ label: string; value: React.ReactNode }> = ({ label, value }) => (
  <div className="flex items-center justify-between gap-3">
    <span className="text-muted-foreground">{label}</span>
    <span className="text-right font-medium">{value}</span>
  </div>
);

/**
 * Cancelamento pede um motivo, então é um Dialog com formulário — não um
 * AlertDialog de sim/não.
 */
const CancelDialog: React.FC<{ order: Order }> = ({ order }) => {
  const [open, setOpen] = React.useState(false);
  const { data, setData, post, processing } = useForm({ reason: "" });

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button variant="outline" className="w-full text-destructive">
          Cancelar pedido
        </Button>
      </DialogTrigger>

      <DialogContent>
        <DialogHeader>
          <DialogTitle>Cancelar o pedido {order.code}?</DialogTitle>
          <DialogDescription>
            Os {order.items?.length ?? 0} itens voltam para o estoque. Isso não pode ser
            desfeito.
          </DialogDescription>
        </DialogHeader>

        <form
          className="space-y-4"
          onSubmit={(event) => {
            event.preventDefault();
            post(`/pedidos/${order.id}/cancelar`, {
              onSuccess: () => setOpen(false),
            });
          }}
        >
          <Field label="Motivo" htmlFor="reason" hint="Fica registrado no histórico do estoque.">
            <Textarea
              id="reason"
              rows={2}
              placeholder="Cliente desistiu, peso errado..."
              value={data.reason}
              onChange={(e) => setData("reason", e.target.value)}
            />
          </Field>

          <DialogFooter>
            <DialogClose asChild>
              <Button variant="outline">Voltar</Button>
            </DialogClose>
            <Button type="submit" variant="destructive" disabled={processing}>
              {processing ? "Cancelando..." : "Cancelar pedido"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
};
