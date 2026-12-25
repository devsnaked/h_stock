import * as React from "react";
import { Link } from "@inertiajs/react";
import { MessageCircle, Pencil, Phone } from "lucide-react";
import { AppLayout } from "@/layouts/AppLayout";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { PaymentBadge } from "@/components/PaymentBadge";
import { CustomerFormDialog } from "@/components/CustomerFormDialog";
import { cn } from "@/lib/utils";
import { dateLabel, dateTimeLabel, money } from "@/lib/format";
import type { CustomerOption, Order } from "@/types";

type Props = {
  customer: CustomerOption;
  stats: { orders: number; bought: number; lastOrderAt: string | null };
  /** A prazo em aberto, pelo vencimento. */
  openOrders: Order[];
  /** Os 10 mais recentes, qualquer situação. */
  recentOrders: Order[];
  totalOrders: number;
  canManage: boolean;
  today: string;
};

/**
 * Link do WhatsApp: precisa do DDI. Número brasileiro (DDD + 8 ou 9 dígitos)
 * ganha o 55; quem já veio com 55 passa como está. O resto não vira link —
 * um wa.me errado abre conversa com outra pessoa.
 */
function whatsappUrl(phone: string | null): string | null {
  const digits = (phone ?? "").replace(/\D/g, "");
  if (digits.length === 10 || digits.length === 11) return `https://wa.me/55${digits}`;
  if (digits.startsWith("55") && (digits.length === 12 || digits.length === 13))
    return `https://wa.me/${digits}`;
  return null;
}

export default function CustomerShow({
  customer,
  stats,
  openOrders,
  recentOrders,
  totalOrders,
  canManage,
}: Props) {
  const whatsapp = whatsappUrl(customer.phone);

  return (
    <AppLayout
      title={customer.name}
      back="/clientes"
      action={
        canManage ? (
          <CustomerFormDialog
            customer={customer}
            trigger={
              <Button size="sm" variant="outline">
                <Pencil className="size-4" />
                Editar
              </Button>
            }
          />
        ) : undefined
      }
    >
      <div className="space-y-4">
        <Card>
          <CardContent className="space-y-3 p-4">
            <div className="space-y-1">
              <p className="text-lg font-semibold">{customer.name}</p>
              {customer.phone && (
                <p className="text-sm text-muted-foreground">{customer.phone}</p>
              )}
              {customer.note && <p className="whitespace-pre-line text-sm">{customer.note}</p>}
            </div>

            {customer.phone && (
              <div className="grid grid-cols-2 gap-2">
                <Button asChild variant="outline" className="h-11">
                  <a href={`tel:${customer.phone.replace(/[^\d+]/g, "")}`}>
                    <Phone className="size-4" />
                    Ligar
                  </a>
                </Button>
                {whatsapp && (
                  <Button asChild variant="outline" className="h-11">
                    <a href={whatsapp} target="_blank" rel="noopener">
                      <MessageCircle className="size-4" />
                      WhatsApp
                    </a>
                  </Button>
                )}
              </div>
            )}

            <p className="text-xs text-muted-foreground">
              {stats.orders === 1 ? "1 pedido" : `${stats.orders} pedidos`} ·{" "}
              {money(stats.bought)} comprado no total
              {stats.lastOrderAt ? ` · última compra ${dateTimeLabel(stats.lastOrderAt)}` : ""}
            </p>
          </CardContent>
        </Card>

        <Card>
          <CardContent className="p-4">
            {customer.openOrders === 0 ? (
              <p className="text-sm text-muted-foreground">Nada em aberto.</p>
            ) : (
              <dl className="grid grid-cols-2 gap-3">
                <div>
                  <dt className="text-sm text-muted-foreground">Falta receber</dt>
                  <dd className="text-lg font-semibold tabular-nums">{money(customer.owed)}</dd>
                  <dd className="text-xs text-muted-foreground">
                    {customer.openOrders === 1 ? "1 pedido" : `${customer.openOrders} pedidos`}
                  </dd>
                </div>
                <div>
                  <dt className="text-sm text-muted-foreground">Vencido</dt>
                  <dd
                    className={cn(
                      "text-lg font-semibold tabular-nums",
                      customer.overdue > 0 && "text-warning-foreground",
                    )}
                  >
                    {money(customer.overdue)}
                  </dd>
                  {customer.nextDueOn && (
                    <dd className="text-xs text-muted-foreground">
                      próximo vencimento {dateLabel(customer.nextDueOn)}
                    </dd>
                  )}
                </div>
              </dl>
            )}
          </CardContent>
        </Card>

        {openOrders.length > 0 && (
          <Card>
            <CardHeader>
              <CardTitle className="text-base">Em aberto</CardTitle>
            </CardHeader>
            <CardContent className="space-y-3">
              <OrderList orders={openOrders} />
              <Link
                href={`/pedidos?cliente=${customer.id}&pagamento=pendente`}
                className="block text-sm underline underline-offset-4"
              >
                Ver na lista de pedidos
              </Link>
            </CardContent>
          </Card>
        )}

        <Card>
          <CardHeader>
            <CardTitle className="text-base">Últimos pedidos</CardTitle>
          </CardHeader>
          <CardContent className="space-y-3">
            {recentOrders.length === 0 ? (
              <p className="text-sm text-muted-foreground">Nenhum pedido ainda.</p>
            ) : (
              <OrderList orders={recentOrders} />
            )}
            {totalOrders > recentOrders.length && (
              <Link
                href={`/pedidos?cliente=${customer.id}`}
                className="block text-sm underline underline-offset-4"
              >
                Ver todos os {totalOrders} pedidos
              </Link>
            )}
          </CardContent>
        </Card>
      </div>
    </AppLayout>
  );
}

/** Mesma linha da lista de pedidos, com o saldo no lugar do cliente. */
const OrderList: React.FC<{ orders: Order[] }> = ({ orders }) => (
  <ul className="divide-y divide-border">
    {orders.map((order) => {
      const open =
        order.status === "completed" && order.paymentDueOn !== null && order.paidAt === null;
      const balance = order.total - order.downPayment - order.amountReceived;

      return (
        <li key={order.id}>
          <Link
            href={`/pedidos/${order.id}`}
            className="flex min-h-11 items-center justify-between gap-3 py-2.5"
          >
            <div className="min-w-0 space-y-0.5">
              <p className="text-sm font-medium">Pedido {order.code}</p>
              <p className="text-xs text-muted-foreground">{dateTimeLabel(order.insertedAt)}</p>
              {open && order.paymentDueOn && (
                <p
                  className={cn(
                    "text-xs",
                    order.paymentOverdue
                      ? "font-medium text-warning-foreground"
                      : "text-muted-foreground",
                  )}
                >
                  vence {dateLabel(order.paymentDueOn)}
                  {balance < order.total ? ` · falta ${money(balance)}` : ""}
                </p>
              )}
            </div>

            <div className="flex shrink-0 flex-col items-end gap-1">
              <span
                className={cn(
                  "text-sm font-semibold tabular-nums",
                  order.status === "cancelled" && "text-muted-foreground line-through",
                )}
              >
                {money(order.total)}
              </span>
              {order.status === "cancelled" ? (
                <Badge variant="destructive">cancelado</Badge>
              ) : (
                <PaymentBadge order={order} />
              )}
            </div>
          </Link>
        </li>
      );
    })}
  </ul>
);
