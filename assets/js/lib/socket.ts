import { Socket } from "phoenix";

/**
 * O WebSocket do app (`Web.UserSocket`), um por aba.
 *
 * O token muda a cada navegação (vem nos props compartilhados) e vale por
 * horas; `params` é uma função para a reconexão usar sempre o mais novo. Sem
 * token, o socket é anônimo — é o caso da página de acompanhamento do
 * cliente, que só entra no canal do próprio pedido.
 */
let socket: Socket | null = null;
let token: string | null = null;

export function appSocket(currentToken: string | null = null): Socket {
  token = currentToken;

  if (!socket) {
    socket = new Socket("/socket", { params: () => (token ? { token } : {}) });
    socket.connect();
  }

  return socket;
}
