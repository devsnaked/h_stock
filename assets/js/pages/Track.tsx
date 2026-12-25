import * as React from "react";
import { Head } from "@inertiajs/react";
import L from "leaflet";
import { Bike, CircleCheck, CircleX, MapPin, Package } from "lucide-react";
import { Card, CardContent } from "@/components/ui/card";
import { appSocket } from "@/lib/socket";
import { cn } from "@/lib/utils";
import { dateTimeLabel } from "@/lib/format";
import type { Tracking, TrackingPosition } from "@/types";

type Props = { token: string; tracking: Tracking | null };

// Sem posição nova por mais que isso, o ponto no mapa é passado, não presente:
// a página diz há quanto tempo foi, em vez de fingir que ele está parado ali.
const STALE_AFTER_SECONDS = 90;

/**
 * O acompanhamento que o cliente abre pelo link (sem login).
 *
 * Entra no canal do pedido (`Web.TrackingChannel`) com o socket anônimo: o
 * estágio e a posição chegam por ali, ao vivo. Fica fora do `AppLayout` — é
 * do cliente, não da equipe: nada de menu, conta ou navegação do app.
 */
export default function Track({ token, tracking: initial }: Props) {
  const [tracking, setTracking] = React.useState(initial);
  const [position, setPosition] = React.useState<TrackingPosition | null>(
    initial?.position ?? null,
  );
  const now = useNow();

  React.useEffect(() => {
    if (!initial) return;

    const channel = appSocket().channel(`tracking:${token}`);

    channel.on("position", (next: TrackingPosition) => setPosition(next));
    channel.on("status", (next: Tracking) => {
      setTracking(next);
      setPosition(next.position);
    });

    // Reconexão (celular que perdeu o sinal) reentra e recebe o retrato atual.
    channel.join().receive("ok", (view: Tracking) => {
      setTracking(view);
      setPosition(view.position);
    });

    return () => {
      channel.leave();
    };
  }, [token, initial]);

  if (!tracking) {
    return (
      <Shell title="Acompanhamento">
        <Card>
          <CardContent className="space-y-2 p-6 text-center">
            <CircleX className="mx-auto size-8 text-muted-foreground" />
            <p className="font-medium">Link de acompanhamento inválido</p>
            <p className="text-sm text-muted-foreground">
              Confira se o endereço chegou inteiro ou peça um novo link à loja.
            </p>
          </CardContent>
        </Card>
      </Shell>
    );
  }

  const age = position ? Math.max(0, Math.round((now - Date.parse(position.at)) / 1000)) : null;

  return (
    <Shell title={`Pedido ${tracking.code}`}>
      <StageCard tracking={tracking} />

      {tracking.stage === "on_the_way" && (
        <>
          <TrackingMap destination={tracking.destination} position={position} />
          <p
            className={cn(
              "text-center text-xs",
              age !== null && age > STALE_AFTER_SECONDS
                ? "text-warning-foreground"
                : "text-muted-foreground",
            )}
            role="status"
          >
            {age === null
              ? "Aguardando a localização do entregador…"
              : age > STALE_AFTER_SECONDS
                ? `Sem sinal do entregador há ${ago(age)}. O ponto é a última posição recebida.`
                : `Localização atualizada ${age < 5 ? "agora" : `há ${ago(age)}`}.`}
          </p>
        </>
      )}
    </Shell>
  );
}

const Shell: React.FC<{ title: string; children: React.ReactNode }> = ({ title, children }) => (
  <div className="min-h-dvh bg-background text-foreground">
    <Head title={title} />
    <header className="border-b border-border bg-card">
      <div className="mx-auto flex min-h-14 max-w-2xl items-center px-4">
        <h1 className="text-base font-semibold">{title}</h1>
      </div>
    </header>
    <main className="mx-auto max-w-2xl space-y-4 px-4 py-4">{children}</main>
  </div>
);

const STAGE = {
  preparing: { icon: Package, title: "Seu pedido está sendo preparado", tone: "text-muted-foreground" },
  on_the_way: { icon: Bike, title: "Seu pedido está a caminho", tone: "text-foreground" },
  delivered: { icon: CircleCheck, title: "Pedido entregue", tone: "text-success" },
  cancelled: { icon: CircleX, title: "Este pedido foi cancelado", tone: "text-destructive" },
} as const;

const StageCard: React.FC<{ tracking: Tracking }> = ({ tracking }) => {
  const stage = STAGE[tracking.stage];
  const Icon = stage.icon;

  const detail =
    tracking.stage === "on_the_way"
      ? `${tracking.driverName ?? "O entregador"} saiu${
          tracking.outForDeliveryAt ? ` às ${timeLabel(tracking.outForDeliveryAt)}` : ""
        }.`
      : tracking.stage === "delivered" && tracking.deliveredAt
        ? `Entregue em ${dateTimeLabel(tracking.deliveredAt)}.`
        : tracking.stage === "preparing"
          ? "Assim que sair para entrega, o mapa aparece aqui."
          : null;

  return (
    <Card>
      <CardContent className="flex items-start gap-3 p-4">
        <Icon className={cn("mt-0.5 size-6 shrink-0", stage.tone)} />
        <div>
          <p className="font-semibold">{stage.title}</p>
          {detail && <p className="text-sm text-muted-foreground">{detail}</p>}
        </div>
      </CardContent>
    </Card>
  );
};

/**
 * Mapa com o entregador e o ponto de entrega. Enquadra os dois na primeira
 * posição; depois só move o entregador — se a pessoa arrastou ou deu zoom, o
 * mapa não volta sozinho e briga com o dedo dela.
 */
const TrackingMap: React.FC<{
  destination: Tracking["destination"];
  position: TrackingPosition | null;
}> = ({ destination, position }) => {
  const container = React.useRef<HTMLDivElement | null>(null);
  const map = React.useRef<L.Map | null>(null);
  const driver = React.useRef<L.Marker | null>(null);
  const touched = React.useRef(false);

  React.useEffect(() => {
    if (!container.current || map.current) return;

    const start = position ?? destination ?? { lat: -23.55, lon: -46.63 };
    const instance = L.map(container.current, {
      center: [start.lat, start.lon],
      zoom: 15,
      scrollWheelZoom: false,
    });

    L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", {
      maxZoom: 19,
      attribution: "© OpenStreetMap",
    }).addTo(instance);

    if (destination) {
      L.circleMarker([destination.lat, destination.lon], {
        radius: 9,
        weight: 3,
        color: "#ef4444",
        fillColor: "#ef4444",
        fillOpacity: 0.35,
      })
        .bindTooltip("Entrega", { direction: "top" })
        .addTo(instance);
    }

    instance.on("dragstart zoomstart", (event) => {
      // `zoomstart` também dispara no enquadramento automático; só conta o
      // gesto da pessoa (que vem com evento original).
      if ("originalEvent" in event || event.type === "dragstart") touched.current = true;
    });

    map.current = instance;

    return () => {
      instance.remove();
      map.current = null;
      driver.current = null;
    };
    // Só na montagem: a posição anda pelo efeito abaixo.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  React.useEffect(() => {
    const instance = map.current;
    if (!instance || !position) return;

    const latLng = L.latLng(position.lat, position.lon);

    if (!driver.current) {
      driver.current = L.marker(latLng, {
        icon: L.divIcon({
          className: "",
          html: '<div class="size-5 rounded-full border-2 border-background bg-primary shadow-md ring-4 ring-primary/25"></div>',
          iconSize: [20, 20],
          iconAnchor: [10, 10],
        }),
        keyboard: false,
      })
        .bindTooltip("Entregador", { direction: "top" })
        .addTo(instance);
    } else {
      driver.current.setLatLng(latLng);
    }

    if (touched.current) return;

    if (destination) {
      instance.fitBounds(L.latLngBounds([latLng, [destination.lat, destination.lon]]), {
        padding: [40, 40],
        maxZoom: 17,
      });
    } else {
      instance.panTo(latLng);
    }
  }, [position, destination]);

  return (
    <div className="relative">
      <div
        ref={container}
        role="img"
        aria-label="Mapa com o entregador e o ponto de entrega"
        className="h-[60dvh] min-h-72 w-full overflow-hidden rounded-xl border border-border"
      />
      {!destination && (
        <p className="mt-2 flex items-center gap-1 text-xs text-muted-foreground">
          <MapPin className="size-3.5" />O endereço do pedido não tem ponto no mapa.
        </p>
      )}
    </div>
  );
};

/** Relógio da página: o "há X s" anda sozinho entre uma posição e outra. */
function useNow() {
  const [now, setNow] = React.useState(() => Date.now());

  React.useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 1_000);
    return () => window.clearInterval(timer);
  }, []);

  return now;
}

function ago(seconds: number) {
  if (seconds < 60) return `${seconds} s`;
  const minutes = Math.round(seconds / 60);
  return minutes < 60 ? `${minutes} min` : `${Math.round(minutes / 60)} h`;
}

const timeLabel = (iso: string) =>
  new Date(iso).toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
