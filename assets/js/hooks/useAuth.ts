import { usePage, router } from "@inertiajs/react";
import type { SharedProps, User } from "@/types";

/**
 * Usuário atual + logout. Lê os props compartilhados, então funciona em
 * qualquer página sem o controller precisar passar nada.
 */
export function useAuth() {
  const { user } = usePage<SharedProps>().props;

  return {
    user,
    isAdmin: user?.role === "admin",
    /** Entregador: o app dele é só a lista de entregas. */
    isDriver: user?.role === "driver",
    /** Visualizador: vê o que o admin vê, sem agir. */
    isViewer: user?.role === "viewer",
    /** Nenhuma ação na tela: botão, formulário e link de edição somem. */
    readOnly: user?.readOnly === true,
    /** Quem registra venda — a única ação que o visualizador pode ganhar. */
    registersOrders: user?.registersOrders === true,
    /** admin ou funcionário autorizado — quem pode mexer no estoque. */
    managesStock: user?.managesStock === true,
    /** Quem alcança os pedidos da equipe inteira, não só os próprios. */
    managesOrders: user?.managesOrders === true,
    /** Quem VÊ custo, histórico e lotes (admin, visualizador, quem mexe no estoque). */
    seesStock: user?.seesStock === true,
    /** Quem VÊ os pedidos da equipe inteira (admin, visualizador, quem cuida dos pedidos). */
    seesOrders: user?.seesOrders === true,
    /** Quem abre o painel da loja — dentro dele, cada seção é outra permissão. */
    viewsDashboard: user?.viewsDashboard === true,
    signOut: () => router.delete("/sign-out"),
  };
}

/** Nas páginas atrás de login o usuário existe; evita `user?.` por toda parte. */
export function useCurrentUser(): User {
  const { user } = usePage<SharedProps>().props;

  if (!user) {
    throw new Error("Página autenticada renderizada sem usuário nos props.");
  }

  return user;
}
