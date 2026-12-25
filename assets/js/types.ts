/** Unidade em que peso é digitado/exibido. Internamente tudo é grama. */
export type Unit = "g" | "kg";

/**
 * `driver` é o entregador: recebe pedidos prontos e marca a entrega. Não
 * vende, não vê estoque e não abre as telas de balcão.
 * `viewer` é o visualizador: vê tudo o que o admin vê, mas não altera nada.
 */
export type Role = "admin" | "employee" | "driver" | "viewer";

/**
 * Uma seção de dados do painel. Cada uma é uma permissão à parte
 * (`Core.Accounts.Permissions`) e o nome é o mesmo do prop que a carrega — o
 * bloco pede `sales` ao servidor e recebe `sales`.
 */
export type DashboardSection =
  | "map"
  | "sales"
  | "receivables"
  | "hours"
  | "products"
  | "team"
  | "delivery"
  | "stock"
  | "recent";

/** Usuário autenticado, como serializado por `Web.Serializers.user/1`. */
export type User = {
  id: string;
  name: string;
  /** Login da pessoa. Não há e-mail no sistema. */
  nickname: string;
  role: Role;
  canManageStock: boolean;
  /** admin OU funcionário com permissão — é o que a UI deve checar. */
  managesStock: boolean;
  /** Alcança os pedidos da equipe inteira, não só os que registrou. */
  canManageOrders: boolean;
  managesOrders: boolean;
  /** Visualizador: vê tudo, não age. Toda ação some da tela quando `true`. */
  readOnly: boolean;
  /** Flag crua do visualizador que vende — é dela que o formulário parte. */
  canRegisterOrders: boolean;
  /** Quem registra venda: admin, funcionário e o visualizador liberado. */
  registersOrders: boolean;
  /** admin, visualizador ou quem mexe no estoque — pode VER custo e histórico. */
  seesStock: boolean;
  /** admin, visualizador ou quem cuida dos pedidos — vê os pedidos da equipe toda. */
  seesOrders: boolean;
  /** Chave do painel, como está guardada — é dela que o formulário parte. */
  canViewDashboard: boolean;
  /** admin OU quem foi liberado — é o que a navegação deve checar. */
  viewsDashboard: boolean;
  /**
   * Seções liberadas, como estão guardadas. Para o admin a lista pode estar
   * vazia e ele ainda vê tudo; quem manda no painel é o prop `sections` da
   * própria página.
   */
  dashboardSections: DashboardSection[];
  active: boolean;
  /** Verificação em duas etapas ligada nesta conta. */
  twoFactor: boolean;
  insertedAt?: string;
};

export type Product = {
  id: string;
  name: string;
  unit: Unit;
  pricePerGram: number;
  pricePerKg: number;
  /**
   * Valor de custo: o mínimo de venda (o `pricePerGram` é o máximo). Só chega
   * para quem gerencia o estoque; `null` em produto cadastrado antes da faixa.
   */
  minPricePerGram?: number | null;
  stockGrams: number;
  minStockGrams: number;
  lowStock: boolean;
  active: boolean;
  /** Dinheiro parado no estoque. Só vem para quem gerencia estoque. */
  stockCostValue?: number;
  /** Quanto custou tudo o que entrou (a compra de cada lote). Só a listagem, só o admin. */
  purchasedCost?: number;
  /** Soma dos pagamentos lançados para o produto. Chega junto do `purchasedCost`. */
  paidTotal?: number;
  /** Lotes com saldo. Só a tela de novo pedido recebe. */
  batches?: Batch[];
};

/**
 * Lote de mercadoria: uma compra, com o custo dela. Lotes não se misturam —
 * toda saída diz de qual lote está saindo.
 *
 * Os campos de custo só chegam para quem gerencia estoque; para o resto da
 * casa o lote é só um nome e um saldo.
 */
export type Batch = {
  id: string;
  label: string;
  remainingGrams: number;
  initialGrams: number;
  depleted: boolean;
  insertedAt: string;
  userName: string | null;
  costPerGram?: number;
  costPerKg?: number;
  /** Custo do que ainda há no lote. */
  remainingCost?: number;
  /** Custo da compra inteira. */
  totalCost?: number;
};

export type MovementKind = "in" | "out" | "adjustment";

export type StockMovement = {
  id: string;
  kind: MovementKind;
  /** Assinado: positivo entrou, negativo saiu. */
  grams: number;
  balanceAfter: number;
  batchBalanceAfter: number | null;
  costPerGram: number | null;
  /** Assinado como `grams`: o dinheiro que entrou ou saiu do estoque. */
  totalCost: number | null;
  batchId: string | null;
  batchLabel: string | null;
  reason: string | null;
  insertedAt: string;
  userName: string | null;
  /** Pedido que gerou a movimentação — venda e devolução de cancelamento. */
  orderId: string | null;
  /** Código curto do pedido, derivado do id (`Core.Orders.code/1`). */
  orderCode: string | null;
};

/**
 * Pagamento feito por um produto (ao fornecedor). Só chega para o admin, e é
 * abatido do faturamento do painel pelo dia em que foi pago.
 */
export type ProductPayment = {
  id: string;
  amount: number;
  /** Dia do pagamento (ISO, dia da loja). */
  paidOn: string;
  note: string | null;
  insertedAt: string;
  userName: string | null;
};

/**
 * O que aconteceu, no log de auditoria. A lista é fechada e espelha as
 * constraints de `Core.Audit.Entry` — ação nova entra nos dois lugares.
 */
export type AuditAction =
  | "product_created"
  | "product_updated"
  | "stock_in"
  | "stock_out"
  | "stock_return"
  | "stock_adjusted"
  | "stock_cost_corrected"
  | "product_payment_registered"
  | "order_registered"
  | "order_cancelled"
  | "order_driver_assigned"
  | "order_out_for_delivery"
  | "order_delivered"
  | "order_reopened"
  | "order_paid"
  | "order_updated"
  | "order_receipt_attached"
  | "order_receipt_removed"
  | "order_finalized";

export type AuditEntry = {
  id: string;
  action: AuditAction;
  subjectType: "product" | "order";
  subjectId: string;
  /** Nome do produto ou código do pedido, congelados na hora do fato. */
  subjectLabel: string;
  /** A frase pronta, escrita pelo domínio quando a ação aconteceu. */
  summary: string;
  /** Números crus do fato, para conferir a conta. Chaves variam por ação. */
  details: Record<string, unknown>;
  userId: string | null;
  /** Congelado: continua certo depois de a pessoa mudar de nome ou sair. */
  userName: string | null;
  insertedAt: string;
};

export type DiscountType = "none" | "percent" | "amount";

/**
 * Estágio da entrega, independente de `status` (que diz se a venda vale).
 * `not_required` é retirada no balcão — não entra na fila de entrega.
 */
export type DeliveryStatus =
  | "not_required"
  | "pending"
  | "out_for_delivery"
  | "delivered";

export type OrderItem = {
  id: string;
  productId: string;
  productName: string;
  grams: number;
  pricePerGram: number;
  total: number;
  /** Cobrada pelo custo do lote: o preço da linha é o custo, sem lucro. */
  atCost: boolean;
  batchId: string | null;
  /** Nome do lote no dia da venda. */
  batchLabel: string | null;
  costPerGram?: number;
  totalCost?: number;
  profit?: number;
};

/**
 * Cliente do cadastro, como aparece em toda escolha (venda, filtro, lista).
 * `owed`/`overdue` são o que falta receber das vendas a prazo em aberto que
 * quem olha pode ver.
 */
export type CustomerOption = {
  id: string;
  name: string;
  phone: string | null;
  note: string | null;
  openOrders: number;
  owed: number;
  overdueOrders: number;
  overdue: number;
  nextDueOn: string | null;
};

export type Customer = CustomerOption;

export type Order = {
  id: string;
  code: string;
  /** Nulo em pedido antigo, de antes do cadastro. */
  customerId: string | null;
  /** O nome como estava no dia da venda. */
  customerName: string | null;
  status: "completed" | "cancelled";
  subtotal: number;
  discountType: DiscountType;
  discountValue: number;
  discountTotal: number;
  total: number;
  insertedAt: string;
  cancelledAt: string | null;
  deliveryStatus: DeliveryStatus;
  /** Endereço escrito no balcão. Só existe em pedido com entrega. */
  deliveryAddress: string | null;
  /** Coordenadas do endereço, quando a busca no mapa achou. */
  deliveryLat: number | null;
  deliveryLon: number | null;
  driverId: string | null;
  driverName: string | null;
  /** Quando o pedido foi mandado para o entregador. */
  assignedAt: string | null;
  outForDeliveryAt: string | null;
  deliveredAt: string | null;
  userName: string | null;
  /**
   * Vencimento da venda a prazo (data ISO, dia da loja). `null` é venda à
   * vista — paga no balcão, nada a receber.
   */
  paymentDueOn: string | null;
  /**
   * Quando a venda a prazo ficou quitada — o servidor marca sozinho quando os
   * comprovantes cobrem o restante. `null` com vencimento: em aberto.
   */
  paidAt: string | null;
  /** A prazo, em aberto e com o dia combinado já passado (calculado no servidor). */
  paymentOverdue: boolean;
  /** Entrada da venda a prazo, paga no balcão na hora. Zero sem entrada (e à vista). */
  downPayment: number;
  /** A prazo: soma dos valores dos comprovantes anexados. Zero à vista. */
  amountReceived: number;
  /** O que ainda falta receber: total − entrada − recebido (calculado no servidor). */
  balanceDue: number;
  /**
   * Última edição e quem fez. Só chegam para o admin — para os outros o
   * servidor nem manda os campos.
   */
  editedAt?: string | null;
  editedByName?: string | null;
  itemsCount?: number;
  note?: string | null;
  items?: OrderItem[];
  /** Comprovantes de pagamento. Só chegam para quem gerencia pedidos. */
  receipts?: PaymentReceipt[];
  /**
   * Link de acompanhamento do cliente, criado quando o pedido sai. Só chega
   * para o balcão — o entregador não manda link a ninguém.
   */
  trackingPath?: string | null;
  /** Como o cliente paga. Vazio só em pedido de antes do campo existir. */
  paymentMethod: PaymentMethod | null;
  /** Fechado pelo gestor (sempre com comprovante). Vazio: a finalizar. */
  finalizedAt: string | null;
  finalizedByName: string | null;
  /** Custo e lucro só chegam para quem gerencia estoque. */
  costTotal?: number;
  profit?: number;
};

/** Foto ou PDF do pagamento, anexado ao pedido. O tipo é o que o servidor detectou. */
export type PaymentReceipt = {
  id: string;
  filename: string;
  contentType: "image/jpeg" | "image/png" | "image/webp" | "application/pdf";
  size: number;
  /**
   * Quanto este comprovante abateu do restante (a prazo). `null` à vista e
   * nos anexados depois de o pedido já estar quitado.
   */
  amount: number | null;
  /** Quem anexou. */
  userName: string | null;
  insertedAt: string;
};

/** Entregador na lista de para quem mandar o pedido. */
export type Driver = {
  id: string;
  name: string;
  nickname: string;
};

/** Um ponto no mapa devolvido pela busca de endereço (Nominatim). */
export type Place = {
  label: string;
  lat: number;
  lon: number;
};

/**
 * Os números do painel, uma categoria por vez (`Core.Analytics`).
 *
 * Cada uma chega numa requisição própria, quando o bloco correspondente entra
 * na tela — por isso são tipos separados, e não um objetão só. Lucro e custo
 * só existem para quem gerencia estoque, daí os campos opcionais.
 */
export type SalesAnalytics = {
  daily: {
    date: string;
    orders: number;
    revenue: number;
    discount: number;
    cost?: number;
    profit?: number;
  }[];
  totals: {
    orders: number;
    revenue: number;
    discount: number;
    /** Faturamento dividido pelos pedidos do período. */
    ticket: number;
    /**
     * Faturamento à vista e a prazo (o a prazo ainda não é dinheiro no
     * caixa). A entrada de uma venda a prazo conta como à vista.
     */
    cash: number;
    credit: number;
    /**
     * Pago pelos produtos no período e o faturamento com isso abatido. Só
     * para o admin — o servidor nem manda para os outros.
     */
    payments?: number;
    netRevenue?: number;
    cost?: number;
    profit?: number;
    /** O que a faixa de preço custou. Só para quem vê o custo. */
    pricing?: {
      /** Diferença para o preço de venda do dia, nas linhas vendidas abaixo dele. */
      belowList: { items: number; amount: number };
      atCost: { items: number; total: number };
    };
  };
  cancellations: { count: number; total: number };
};

/** Contagem e soma de um grupo de pedidos. */
export type Tally = { orders: number; total: number };

/**
 * Vendas a prazo. `open`, `overdue`, `dueSoon`, `schedule` e `overdueOrders`
 * são de agora; só `period` segue o recorte de datas.
 */
export type ReceivablesAnalytics = {
  open: Tally;
  overdue: Tally;
  /** Vence nos próximos sete dias, hoje incluído. */
  dueSoon: Tally;
  period: Tally & {
    /** Fração (0–1) do faturamento do período vendida a prazo. */
    share: number;
    /**
     * Pedidos que receberam pagamento no período e a soma do que entrou,
     * pela data de cada comprovante.
     */
    received: Tally;
    /** Quantos pagamentos (comprovantes) entraram depois do dia combinado. */
    receivedLate: number;
  };
  /** Em aberto, pelo mês do vencimento (`2026-10`). */
  schedule: (Tally & { month: string })[];
  overdueOrders: {
    id: string;
    code: string;
    customerName: string | null;
    total: number;
    paymentDueOn: string;
    daysLate: number;
  }[];
};

export type HourAnalytics = { hour: number; orders: number; revenue: number };

export type ProductAnalytics = {
  name: string;
  grams: number;
  revenue: number;
  orders: number;
  profit?: number;
};

export type TeamAnalytics = { name: string; orders: number; revenue: number };

export type DeliveryAnalytics = {
  /** A rua agora — independe do período escolhido. */
  now: { pending: number; outForDelivery: number; deliveredToday: number };
  summary: {
    pending: number;
    outForDelivery: number;
    delivered: number;
    pickup: number;
    /** Pedidos prontos sem entregador definido. */
    unassigned: number;
    /** Média do registro à entrega, em minutos. `null` sem entrega no período. */
    averageMinutes: number | null;
  };
  drivers: {
    name: string;
    assigned: number;
    delivered: number;
    onTheWay: number;
    averageMinutes: number | null;
  }[];
};

export type StockAnalytics = {
  active: number;
  low: number;
  lowProducts: { id: string; name: string; stockGrams: number }[];
  value?: number;
  topValue?: { name: string; value: number }[];
};

/** Props que o backend publica em TODA página (ver `SetCurrentUser`). */
export type SharedProps = {
  user: User | null;
  csrfToken: string;
  flash?: Record<string, string>;
  errors?: Record<string, string>;
  /** Abre o socket como a pessoa logada (`Web.UserSocket`). Só com login. */
  socketToken?: string;
  /** Entregador com pedido a caminho: liga o GPS do celular. */
  delivering?: boolean;
};

/** O acompanhamento público de uma entrega (`Web.Serializers.tracking/1`). */
export type Tracking = {
  code: string;
  stage: "preparing" | "on_the_way" | "delivered" | "cancelled";
  /** Primeiro nome do entregador. */
  driverName: string | null;
  /** O ponto de entrega escolhido no pedido, se houver. */
  destination: { lat: number; lon: number } | null;
  outForDeliveryAt: string | null;
  deliveredAt: string | null;
  /** Última posição do entregador — só enquanto o pedido está a caminho. */
  position: TrackingPosition | null;
};

export type PaymentMethod = "cash" | "pix" | "card" | "transfer";

export type TrackingPosition = {
  lat: number;
  lon: number;
  accuracy: number | null;
  heading: number | null;
  at: string;
};
