import * as React from "react";
import { Head, Link, usePage } from "@inertiajs/react";
import {
  Bike,
  Boxes,
  ClipboardList,
  Contact,
  Home,
  LogOut,
  ScrollText,
  ShieldCheck,
  Users,
} from "lucide-react";
import { cn } from "@/lib/utils";
import type { Role, SharedProps } from "@/types";
import {
  startDriverTracking,
  startSellerAlerts,
  stopDriverTracking,
  subscribeTracking,
  type TrackingState,
} from "@/lib/realtime";
import { appSocket } from "@/lib/socket";
import { useAuth } from "@/hooks/useAuth";
import { useFlashToasts } from "@/hooks/useFlashToasts";
import { Toaster } from "@/components/ui/sonner";
import { ThemeToggle } from "@/components/ThemeToggle";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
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

type NavItem = {
  href: string;
  label: string;
  icon: React.ComponentType<{ className?: string }>;
  /** Admin ou visualizador: telas da administração (o visualizador só lê). */
  adminOnly?: boolean;
  /** Depende da permissão do painel (`can_view_dashboard`). */
  dashboardOnly?: boolean;
};

const NAV: NavItem[] = [
  { href: "/", label: "Início", icon: Home, dashboardOnly: true },
  { href: "/pedidos", label: "Pedidos", icon: ClipboardList },
  { href: "/clientes", label: "Clientes", icon: Contact },
  { href: "/produtos", label: "Estoque", icon: Boxes },
  { href: "/usuarios", label: "Equipe", icon: Users, adminOnly: true },
  { href: "/auditoria", label: "Auditoria", icon: ScrollText, adminOnly: true },
];

// O entregador tem uma tela só — as outras rotas nem abrem para ele
// (`Web.Plugs.RequireCounter`). O item único continua valendo: é o caminho de
// volta depois de abrir um pedido.
const DRIVER_NAV: NavItem[] = [{ href: "/entregas", label: "Entregas", icon: Bike }];

const ROLE_LABEL: Record<Role, string> = {
  admin: "administrador",
  employee: "funcionário",
  driver: "entregador",
  viewer: "visualizador",
};

/**
 * Casca das telas internas, desenhada para o celular: cabeçalho fino e
 * navegação numa barra inferior, ao alcance do polegar. A partir de `sm:` a
 * mesma barra ganha respiro, mas continua embaixo — é o mesmo app.
 */
export const AppLayout: React.FC<{
  title: string;
  subtitle?: string;
  /** Ação principal da tela, ancorada no topo à direita. */
  action?: React.ReactNode;
  /** Botão de voltar em vez do nome do app. */
  back?: string;
  children: React.ReactNode;
}> = ({ title, subtitle, action, back, children }) => {
  const { url, props } = usePage<SharedProps>();
  const { user, isAdmin, isViewer, isDriver, viewsDashboard, registersOrders } = useAuth();
  const { socketToken, delivering } = props;
  useFlashToasts();

  // Tempo real: o vendedor ouve os avisos dos pedidos dele; o entregador manda
  // o GPS enquanto tem pedido a caminho. Os serviços vivem fora do componente
  // (`lib/realtime.ts`): trocar de página não os religa.
  React.useEffect(() => {
    if (!user || !socketToken) return;

    // O token renovado nesta resposta vale para a próxima reconexão.
    appSocket(socketToken);

    if (!isDriver) startSellerAlerts(user.id, socketToken);
    else if (delivering) startDriverTracking(user.id, socketToken);
    else stopDriverTracking();
  }, [user, socketToken, isDriver, delivering]);

  // Item que a pessoa não pode abrir não fica na barra: o plug do lado do
  // servidor devolveria ela para os pedidos, e um toque que sempre erra é pior
  // que um item de menos.
  const items = isDriver
    ? DRIVER_NAV
    : NAV.filter(
        (item) =>
          (!item.adminOnly || isAdmin || isViewer) &&
          (!item.dashboardOnly || viewsDashboard),
      );

  return (
    <div className="min-h-dvh bg-background text-foreground">
      <Head title={title} />
      <Toaster />

      <header className="sticky top-0 z-30 border-b border-border bg-card/95 backdrop-blur">
        <div className="mx-auto flex min-h-14 max-w-2xl items-center gap-3 px-4 py-2">
          {back && (
            <Link
              href={back}
              className="-ml-2 rounded-lg p-2 text-muted-foreground hover:text-foreground"
              aria-label="Voltar"
            >
              <svg
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                strokeWidth="2"
                strokeLinecap="round"
                strokeLinejoin="round"
                className="size-5"
              >
                <path d="m15 18-6-6 6-6" />
              </svg>
            </Link>
          )}

          <div className="min-w-0 flex-1">
            <h1 className="truncate text-base font-semibold leading-tight">{title}</h1>
            {subtitle && (
              <p className="truncate text-xs text-muted-foreground">{subtitle}</p>
            )}
          </div>

          {action}

          {!back && <AccountMenu />}
        </div>
      </header>

      {/* pb-24: espaço para a barra inferior não cobrir o fim do conteúdo. */}
      <main className="mx-auto max-w-2xl px-4 pb-24 pt-4">
        {isDriver && delivering && <GpsStatus />}
        {isViewer && (
          <p className="mb-4 text-xs text-muted-foreground">
            {registersOrders
              ? "Perfil de visualização: você consulta tudo e registra pedidos, mas não altera nada."
              : "Perfil de visualização: você consulta tudo, mas não altera nada."}
          </p>
        )}
        {children}
      </main>

      <nav className="fixed inset-x-0 bottom-0 z-30 border-t border-border bg-card/95 backdrop-blur safe-bottom">
        <div className="mx-auto flex max-w-2xl">
          {items.map((item) => {
            const active =
              item.href === "/" ? url === "/" : url.startsWith(item.href);
            const Icon = item.icon;

            return (
              <Link
                key={item.href}
                href={item.href}
                className={cn(
                  // Seis itens no admin: a 390px sobram ~65px por item, o
                  // bastante para "Auditoria" em 11px. `min-w-0` impede que um
                  // rótulo longo empurre os vizinhos para fora.
                  "flex min-w-0 flex-1 flex-col items-center gap-1 py-2.5 text-[11px] font-medium transition-colors",
                  active ? "text-primary" : "text-muted-foreground",
                )}
                aria-current={active ? "page" : undefined}
              >
                <Icon className="size-5" />
                {item.label}
              </Link>
            );
          })}
        </div>
      </nav>
    </div>
  );
};

const GPS_MESSAGE: Record<TrackingState, { text: string; tone: string } | null> = {
  off: null,
  starting: { text: "Ligando a localização…", tone: "border-border bg-muted/50" },
  sharing: {
    text: "O cliente está vendo onde você está. Deixe o app aberto e a tela acesa até entregar.",
    tone: "border-success/30 bg-success/10",
  },
  denied: {
    text: "Localização bloqueada: o cliente não vê você. Libere a localização deste site nas configurações do navegador.",
    tone: "border-destructive/30 bg-destructive/10 text-destructive",
  },
  unavailable: {
    text: "Sem sinal de GPS agora. O cliente vê a última posição; tentando de novo…",
    tone: "border-warning/30 bg-warning/10",
  },
  unsupported: {
    text: "Este navegador não envia localização: o cliente não vai ver você no mapa.",
    tone: "border-warning/30 bg-warning/10",
  },
};

/**
 * Faixa do entregador com pedido a caminho: diz se o GPS está chegando ao
 * cliente. O navegador para de mandar posição com a tela apagada ou o app em
 * segundo plano — por isso o pedido de deixar aberto, e o aviso quando cai.
 */
const GpsStatus: React.FC = () => {
  const [state, setState] = React.useState<TrackingState>("off");

  React.useEffect(() => {
    const unsubscribe = subscribeTracking(setState);
    return () => {
      unsubscribe();
    };
  }, []);

  const message = GPS_MESSAGE[state];
  if (!message) return null;

  return (
    <p role="status" className={cn("mb-4 rounded-lg border p-3 text-xs", message.tone)}>
      {message.text}
    </p>
  );
};

/**
 * Conta do usuário atrás das iniciais no cabeçalho. Uma folha em vez de mais
 * um item na barra de baixo: são acessos raros (segurança, sair) e a barra
 * precisa ficar para o que se usa o dia inteiro.
 */
const AccountMenu: React.FC = () => {
  const { user, signOut } = useAuth();
  const [open, setOpen] = React.useState(false);

  if (!user) return null;

  const initials = user.name
    .split(" ")
    .slice(0, 2)
    .map((part) => part[0])
    .join("")
    .toUpperCase();

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <button
          type="button"
          aria-label="Sua conta"
          className="flex size-9 shrink-0 items-center justify-center rounded-full bg-secondary text-xs font-semibold text-secondary-foreground"
        >
          {initials}
        </button>
      </DialogTrigger>

      <DialogContent>
        <DialogHeader>
          <DialogTitle>{user.name}</DialogTitle>
          <DialogDescription>
            @{user.nickname} · {ROLE_LABEL[user.role]}
          </DialogDescription>
        </DialogHeader>

        <div className="grid gap-3">
          <ThemeToggle />

          <Button variant="outline" asChild onClick={() => setOpen(false)}>
            <Link href="/seguranca">
              <ShieldCheck className="size-4" />
              Segurança
            </Link>
          </Button>

          <AlertDialog>
            <AlertDialogTrigger asChild>
              <Button variant="ghost" className="text-destructive">
                <LogOut className="size-4" />
                Sair da conta
              </Button>
            </AlertDialogTrigger>
            <AlertDialogContent>
              <AlertDialogHeader>
                <AlertDialogTitle>Sair da conta?</AlertDialogTitle>
                <AlertDialogDescription>
                  Vai precisar entrar de novo para registrar pedidos.
                </AlertDialogDescription>
              </AlertDialogHeader>
              <AlertDialogFooter>
                <AlertDialogCancel>Ficar</AlertDialogCancel>
                <AlertDialogAction onClick={signOut}>Sair</AlertDialogAction>
              </AlertDialogFooter>
            </AlertDialogContent>
          </AlertDialog>
        </div>
      </DialogContent>
    </Dialog>
  );
};
