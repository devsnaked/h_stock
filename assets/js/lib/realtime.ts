import { router } from "@inertiajs/react";
import type { Channel } from "phoenix";
import { toast } from "sonner";
import { appSocket } from "@/lib/socket";
import { shareTrackingLink } from "@/lib/share";

/**
 * Os dois serviços em tempo real da equipe. Vivem no módulo, não no
 * componente: o `AppLayout` remonta a cada troca de página do Inertia, e
 * religar GPS e canal a cada toque faria o entregador "piscar" no mapa do
 * cliente.
 */

// ---------------------------------------------------------------------------
// Aviso ao vendedor: o pedido que ele registrou saiu para entrega.

type OrderOut = {
  orderId: string;
  code: string;
  customerName: string | null;
  driverName: string | null;
  trackingPath: string | null;
};

let alerts: { userId: string; channel: Channel } | null = null;

export function startSellerAlerts(userId: string, token: string) {
  if (alerts?.userId === userId) return;
  alerts?.channel.leave();

  const channel = appSocket(token).channel(`user:${userId}`);

  channel.on("order_out_for_delivery", (order: OrderOut) => {
    const who = order.driverName ? ` com ${order.driverName}` : "";
    const trackingPath = order.trackingPath;

    toast(`Pedido ${order.code} saiu para entrega${who}`, {
      description: order.customerName
        ? `Mande o link de acompanhamento para ${order.customerName}.`
        : "Mande o link de acompanhamento para o cliente.",
      duration: 60_000,
      action: trackingPath
        ? {
            label: "Enviar link",
            onClick: () => void shareTrackingLink({ ...order, trackingPath }),
          }
        : { label: "Abrir", onClick: () => router.visit(`/pedidos/${order.orderId}`) },
    });
  });

  channel.join();
  alerts = { userId, channel };
}

// ---------------------------------------------------------------------------
// GPS do entregador, enquanto há pedido com ele a caminho.

export type TrackingState =
  | "off"
  | "starting"
  | "sharing"
  | "denied"
  | "unavailable"
  | "unsupported";

// Uma posição a cada 5s basta para o mapa do cliente andar sem gastar a
// bateria nem o plano de dados do entregador.
const SEND_EVERY_MS = 5_000;

type WakeLockLike = { release: () => Promise<void> };

let tracker: {
  userId: string;
  channel: Channel;
  watch: number;
  lock: WakeLockLike | null;
  onVisible: () => void;
} | null = null;

let trackingState: TrackingState = "off";
const listeners = new Set<(state: TrackingState) => void>();

function setTrackingState(state: TrackingState) {
  trackingState = state;
  listeners.forEach((listener) => listener(state));
}

export function subscribeTracking(listener: (state: TrackingState) => void) {
  listeners.add(listener);
  listener(trackingState);
  return () => listeners.delete(listener);
}

/** Mantém a tela acesa: com a tela apagada o navegador para de mandar o GPS. */
async function keepAwake() {
  if (!tracker) return;

  const wakeLock = (navigator as Navigator & {
    wakeLock?: { request: (type: "screen") => Promise<WakeLockLike> };
  }).wakeLock;

  try {
    tracker.lock = (await wakeLock?.request("screen")) ?? null;
  } catch {
    // Bateria fraca ou aba em segundo plano: o navegador nega; tentamos de
    // novo quando a tela voltar.
  }
}

export function startDriverTracking(userId: string, token: string) {
  if (tracker?.userId === userId) return;
  stopDriverTracking();

  if (!("geolocation" in navigator)) {
    setTrackingState("unsupported");
    return;
  }

  setTrackingState("starting");

  const channel = appSocket(token).channel(`driver:${userId}`);
  channel.join();

  let lastSent = 0;

  const watch = navigator.geolocation.watchPosition(
    (position) => {
      setTrackingState("sharing");

      const now = Date.now();
      if (now - lastSent < SEND_EVERY_MS) return;
      lastSent = now;

      const { latitude, longitude, accuracy, heading, speed } = position.coords;

      channel.push("position", {
        lat: latitude,
        lon: longitude,
        accuracy,
        heading: heading !== null && Number.isFinite(heading) ? heading : null,
        speed: speed !== null && Number.isFinite(speed) ? speed : null,
      });
    },
    (error) => setTrackingState(error.code === error.PERMISSION_DENIED ? "denied" : "unavailable"),
    { enableHighAccuracy: true, maximumAge: 5_000, timeout: 30_000 },
  );

  const onVisible = () => {
    if (document.visibilityState === "visible") void keepAwake();
  };

  document.addEventListener("visibilitychange", onVisible);
  tracker = { userId, channel, watch, lock: null, onVisible };
  void keepAwake();
}

export function stopDriverTracking() {
  if (!tracker) return;

  navigator.geolocation.clearWatch(tracker.watch);
  document.removeEventListener("visibilitychange", tracker.onVisible);
  void tracker.lock?.release();
  tracker.channel.leave();
  tracker = null;
  setTrackingState("off");
}
