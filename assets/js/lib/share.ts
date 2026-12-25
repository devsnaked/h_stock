import { toast } from "sonner";

/**
 * Manda ao cliente o link de acompanhamento.
 *
 * Abre o compartilhar do celular (WhatsApp, SMS…) com a mensagem pronta; quem
 * escolhe a conversa é o vendedor — o pedido não guarda telefone. Navegador
 * sem compartilhar (desktop, por exemplo) copia a mensagem com o link.
 * Precisa partir de um toque: o navegador recusa compartilhar sozinho.
 */
export async function shareTrackingLink(order: {
  code: string;
  customerName?: string | null;
  trackingPath: string;
}) {
  const url = new URL(order.trackingPath, window.location.origin).toString();
  const name = order.customerName?.trim().split(/\s+/)[0];
  const text = `Olá${name ? `, ${name}` : ""}! Seu pedido ${order.code} saiu para entrega. Acompanhe aqui:`;

  if (navigator.share) {
    try {
      await navigator.share({ title: `Pedido ${order.code}`, text, url });
      return;
    } catch (error) {
      // Fechou a folha de compartilhar: não é erro, e copiar por cima seria
      // fazer o que a pessoa acabou de desistir de fazer.
      if (error instanceof DOMException && error.name === "AbortError") return;
    }
  }

  try {
    await navigator.clipboard.writeText(`${text} ${url}`);
    toast.success("Link copiado. Cole na conversa com o cliente.");
  } catch {
    toast.error("Não deu para copiar. Abra o acompanhamento e copie o endereço.");
  }
}
