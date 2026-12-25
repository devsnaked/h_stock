// Web Push no navegador: o que este aparelho consegue, e a inscrição dele.
// O servidor (`Core.Notifications`) cifra e envia; o `/sw.js` mostra.

const SW_URL = "/sw.js";

/** O navegador tem tudo o que o push precisa (service worker + Push API + Notification)? */
export function pushSupported(): boolean {
  return (
    typeof window !== "undefined" &&
    "serviceWorker" in navigator &&
    "PushManager" in window &&
    "Notification" in window
  );
}

/**
 * iPhone/iPad fora da Tela de Início. No iOS o push só existe para o site
 * instalado (PWA); no Safari aberto direto a API nem aparece.
 */
export function iosNeedsInstall(): boolean {
  const ios =
    /iPad|iPhone|iPod/.test(navigator.userAgent) ||
    // iPad com iPadOS se apresenta como Mac.
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
  const standalone =
    window.matchMedia("(display-mode: standalone)").matches ||
    (navigator as Navigator & { standalone?: boolean }).standalone === true;
  return ios && !standalone;
}

/**
 * Registra o service worker das notificações. Chamado na abertura do app:
 * quem já ligou as notificações continua recebendo mesmo sem voltar à tela
 * de Segurança. Sem suporte a push, não registra nada.
 */
export function registerServiceWorker(): void {
  if (!pushSupported()) return;
  navigator.serviceWorker.register(SW_URL).catch((error) => {
    console.warn("Service worker não registrado", error);
  });
}

/** A inscrição deste aparelho, se houver. */
export async function currentSubscription(): Promise<PushSubscription | null> {
  if (!pushSupported()) return null;
  const registration = await navigator.serviceWorker.getRegistration(SW_URL);
  return (await registration?.pushManager.getSubscription()) ?? null;
}

/**
 * Inscreve este aparelho com a chave VAPID do servidor. Uma inscrição antiga
 * feita com outra chave (o servidor trocou as chaves) não serve mais e é
 * refeita.
 */
export async function subscribe(vapidPublicKey: string): Promise<PushSubscription> {
  await navigator.serviceWorker.register(SW_URL);
  const registration = await navigator.serviceWorker.ready;
  const key = base64UrlToBytes(vapidPublicKey);

  const existing = await registration.pushManager.getSubscription();
  if (existing) {
    if (sameKey(existing.options.applicationServerKey, key)) return existing;
    await existing.unsubscribe();
  }

  return registration.pushManager.subscribe({
    userVisibleOnly: true,
    applicationServerKey: key,
  });
}

/** O que o servidor guarda de uma inscrição (`POST /seguranca/notificacoes`). */
export function subscriptionParams(subscription: PushSubscription) {
  const { endpoint, keys } = subscription.toJSON();
  return {
    endpoint: endpoint ?? subscription.endpoint,
    p256dh: keys?.p256dh ?? "",
    auth: keys?.auth ?? "",
    user_agent: navigator.userAgent.slice(0, 500),
  };
}

function base64UrlToBytes(value: string): Uint8Array<ArrayBuffer> {
  const base64 = (value + "=".repeat((4 - (value.length % 4)) % 4))
    .replace(/-/g, "+")
    .replace(/_/g, "/");
  const raw = atob(base64);
  const bytes = new Uint8Array(new ArrayBuffer(raw.length));
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
  return bytes;
}

function sameKey(current: ArrayBuffer | null, key: Uint8Array): boolean {
  if (!current) return false;
  const bytes = new Uint8Array(current);
  return bytes.length === key.length && bytes.every((byte, i) => byte === key[i]);
}
