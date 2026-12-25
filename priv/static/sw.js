// Service worker só das notificações (Web Push). Não guarda nada em cache:
// o sistema é sempre online, e uma tela velha servida do cache mentiria sobre
// estoque e pedidos.
//
// A mensagem chega cifrada do servidor (`Core.Notifications.WebPush`) e o
// navegador a entrega aqui já decifrada, em JSON: { title, body, url, tag }.

self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", (event) => event.waitUntil(self.clients.claim()));

self.addEventListener("push", (event) => {
  let data = {};
  try {
    data = event.data ? event.data.json() : {};
  } catch (_error) {
    data = { body: event.data ? event.data.text() : "" };
  }

  event.waitUntil(
    self.registration.showNotification(data.title || "Nova notificação", {
      body: data.body || "",
      // Mesma `tag` substitui a notificação anterior em vez de empilhar.
      tag: data.tag,
      renotify: Boolean(data.tag),
      icon: "/images/icon-192.png",
      badge: "/images/badge-96.png",
      lang: "pt-BR",
      data: { url: data.url || "/" },
    }),
  );
});

// Tocar na notificação: aproveita uma aba do sistema já aberta (levando-a ao
// endereço do aviso); sem nenhuma, abre uma.
self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  const url = new URL(event.notification.data?.url || "/", self.location.origin).href;

  event.waitUntil(
    (async () => {
      const windows = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
      const open = windows.find((client) => new URL(client.url).origin === self.location.origin);

      if (open) {
        await open.focus();
        if (open.url !== url && "navigate" in open) {
          try {
            await open.navigate(url);
          } catch (_error) {
            // Aba não controlada por este worker: `navigate` recusa. Abrir
            // outra é melhor do que o toque não levar a lugar nenhum.
            await self.clients.openWindow(url);
          }
        }
        return;
      }

      await self.clients.openWindow(url);
    })(),
  );
});
