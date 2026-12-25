import * as React from "react";
import { router } from "@inertiajs/react";
import { toast } from "sonner";
import { Bell } from "lucide-react";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import {
  currentSubscription,
  iosNeedsInstall,
  pushSupported,
  subscribe,
  subscriptionParams,
} from "@/lib/push";

export type PushProps = {
  /** Chave VAPID do servidor; `null` quando o servidor não envia push. */
  vapidPublicKey: string | null;
  /** Os aparelhos desta pessoa no servidor. */
  endpoints: string[];
};

const PATH = "/seguranca/notificacoes";

/**
 * "Notificações neste aparelho": liga e desliga o push DESTE navegador.
 *
 * Ligado é o navegador ter uma inscrição E ela estar entre as da pessoa no
 * servidor — um celular inscrito por quem estava logado antes aparece
 * desligado, e ligar o passa para quem está agora.
 */
export const PushNotifications: React.FC<{ push: PushProps }> = ({ push }) => {
  const [endpoint, setEndpoint] = React.useState<string | null>(null);
  const [permission, setPermission] = React.useState<NotificationPermission>(() =>
    pushSupported() ? Notification.permission : "default",
  );
  const [busy, setBusy] = React.useState(false);

  React.useEffect(() => {
    currentSubscription()
      .then((subscription) => setEndpoint(subscription?.endpoint ?? null))
      .catch(() => setEndpoint(null));
  }, []);

  const on = endpoint !== null && push.endpoints.includes(endpoint);

  async function enable(key: string) {
    setBusy(true);
    try {
      const granted = await Notification.requestPermission();
      setPermission(granted);
      if (granted !== "granted") {
        if (granted === "default") toast("Sem permissão, o aparelho não pode mostrar avisos.");
        setBusy(false);
        return;
      }

      const subscription = await subscribe(key);
      router.post(PATH, subscriptionParams(subscription), {
        preserveScroll: true,
        onSuccess: () => setEndpoint(subscription.endpoint),
        // O servidor recusou: uma inscrição que ele não conhece só deixaria o
        // switch mentindo.
        onError: () => void subscription.unsubscribe(),
        onFinish: () => setBusy(false),
      });
    } catch (error) {
      console.warn("Falha ao ligar as notificações", error);
      toast.error("Não foi possível ligar as notificações neste aparelho.");
      setBusy(false);
    }
  }

  async function disable() {
    setBusy(true);
    try {
      const subscription = await currentSubscription();
      if (!subscription) {
        setEndpoint(null);
        setBusy(false);
        return;
      }

      router.delete(PATH, {
        data: { endpoint: subscription.endpoint },
        preserveScroll: true,
        onSuccess: () => {
          void subscription.unsubscribe();
          setEndpoint(null);
        },
        onFinish: () => setBusy(false),
      });
    } catch (error) {
      console.warn("Falha ao desligar as notificações", error);
      toast.error("Não foi possível desligar as notificações neste aparelho.");
      setBusy(false);
    }
  }

  const key = push.vapidPublicKey;

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center gap-2 text-sm">
          <Bell className="size-4 text-muted-foreground" />
          Notificações neste aparelho
        </CardTitle>
      </CardHeader>

      <CardContent className="space-y-3">
        {key === null ? (
          <Note>
            Este servidor não está configurado para enviar notificações; os
            avisos continuam aparecendo dentro do sistema.
          </Note>
        ) : iosNeedsInstall() ? (
          <Note>
            No iPhone, as notificações só funcionam com o site na tela inicial:
            toque em Compartilhar → “Adicionar à Tela de Início”, abra por lá e
            volte a esta tela.
          </Note>
        ) : !pushSupported() ? (
          <Note>
            Este navegador não recebe notificações. No Android, use o Chrome ou o
            Firefox; no iPhone, o site adicionado à Tela de Início.
          </Note>
        ) : permission === "denied" ? (
          <Note>
            As notificações estão bloqueadas para este site. Libere nas
            configurações do navegador (o ícone ao lado do endereço →
            Notificações → Permitir) e recarregue a página.
          </Note>
        ) : (
          <div className="flex min-h-11 items-center justify-between gap-4">
            <Label htmlFor="push-switch" className="flex-1 text-sm font-normal leading-snug">
              Avisar quando um pedido que eu registrei sair para entrega
              <span className="mt-0.5 block text-xs text-muted-foreground">
                Vale só para este aparelho; ligue em cada um que quiser.
              </span>
            </Label>
            <Switch
              id="push-switch"
              checked={on}
              disabled={busy}
              onCheckedChange={(checked) => void (checked ? enable(key) : disable())}
            />
          </div>
        )}
      </CardContent>
    </Card>
  );
};

const Note: React.FC<{ children: React.ReactNode }> = ({ children }) => (
  <p className="rounded-lg border border-border bg-muted p-3 text-sm text-muted-foreground">
    {children}
  </p>
);
