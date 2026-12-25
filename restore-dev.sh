#!/usr/bin/env bash
#
# Põe o banco de produção no lugar do banco de desenvolvimento.
#
#   ./restore-dev.sh                          # baixa um backup novo e restaura
#   ./restore-dev.sh backups/h_stock-….db     # restaura um backup que já está aqui
#   ./restore-dev.sh --ultimo                 # o mais recente de ./backups
#   ./restore-dev.sh --loja norte             # o banco da loja norte
#
# O download é o do `./backup.sh` (mesmo `deploy.env`). O banco de dev atual
# não some: vai para `backups/dev-<data>.db` antes da troca. Depois da cópia,
# `mix ash.migrate` aplica o que o código daqui tiver de mais novo que o de
# produção, `mix dev.anonymize_products` troca o nome dos produtos por
# `Produto 01`, `02`… (com as cópias do nome no pedido e no log) e
# `mix dev.reset_passwords` põe a senha de todos em `Pass@123!` e mostra a
# tabela de usuários.
#
# Com o servidor de pé o script se recusa: um processo que já abriu o banco
# continua no arquivo antigo, o `-wal` novo nasce órfão e tudo o que for
# gravado some na abertura seguinte.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

DEV_DB="h_stock_dev.db"
ORIGEM=""
ULTIMO=false
LOJA_PROD=principal

usage() {
  cat <<EOF
uso: ./restore-dev.sh [opções] [arquivo.db]

  (sem argumento)     baixa um backup novo com ./backup.sh e restaura
  arquivo.db          restaura esse arquivo
  --ultimo            restaura o backup mais recente dessa loja em backups/
  --loja <nome>       de qual loja de produção (padrão: principal)
  -h                  esta ajuda

Pare o servidor (mix phx.server / iex -S mix) antes.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --ultimo) ULTIMO=true ;;
    --loja)
      LOJA_PROD="${2:?--loja precisa de um nome}"
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      echo "opção desconhecida: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if [ -n "$ORIGEM" ]; then
        echo "erro: um arquivo só." >&2
        exit 2
      fi
      ORIGEM="$1"
      ;;
  esac
  shift
done

if [ "$ULTIMO" = true ] && [ -n "$ORIGEM" ]; then
  echo "erro: --ultimo ou um arquivo, não os dois." >&2
  exit 2
fi

# PIDs de quem está com o banco de dev aberto; retorna 1 se ninguém.
banco_aberto() {
  local arquivo
  for arquivo in "$DEV_DB" "$DEV_DB-wal" "$DEV_DB-shm"; do
    [ -e "$arquivo" ] || continue
    if command -v lsof >/dev/null; then
      lsof -t -- "$arquivo" 2>/dev/null && return 0
    elif command -v fuser >/dev/null; then
      fuser "$arquivo" 2>/dev/null && return 0
    else
      echo "erro: sem lsof nem fuser não dá para saber se o servidor está de pé." >&2
      exit 1
    fi
  done
  return 1
}

# Antes do download: não adianta baixar para depois recusar.
if pids="$(banco_aberto)"; then
  echo "erro: o $DEV_DB está aberto (PID ${pids//$'\n'/ }). Pare o servidor e rode de novo." >&2
  exit 1
fi

if [ "$ULTIMO" = true ]; then
  # A principal é `h_stock-<data>.db` e as outras `h_stock-<loja>-<data>.db`
  # (loja começa por letra, data por dígito: um glob não pega o outro).
  if [ "$LOJA_PROD" = principal ]; then
    padrao="backups/h_stock-[0-9]*.db"
  else
    padrao="backups/h_stock-$LOJA_PROD-[0-9]*.db"
  fi
  # shellcheck disable=SC2012,SC2086 # nomes gerados por nós, sem espaço
  ORIGEM="$(ls -t $padrao 2>/dev/null | head -n 1 || true)"
  if [ -z "$ORIGEM" ]; then
    echo "erro: nenhum $padrao; rode sem --ultimo para baixar um." >&2
    exit 1
  fi
elif [ -z "$ORIGEM" ]; then
  if [ "$LOJA_PROD" = principal ]; then
    ORIGEM="backups/h_stock-$(date +%Y%m%d-%H%M%S).db"
  else
    ORIGEM="backups/h_stock-$LOJA_PROD-$(date +%Y%m%d-%H%M%S).db"
  fi
  ./backup.sh --loja "$LOJA_PROD" --saida "$ORIGEM"
fi

if [ ! -f "$ORIGEM" ]; then
  echo "erro: '$ORIGEM' não existe." >&2
  exit 1
fi

# A mesma conferência do download: arquivo vazio ou texto de erro não é banco.
tamanho=$(wc -c <"$ORIGEM" | tr -d ' ')
assinatura=$(head -c 15 "$ORIGEM" || true)
if [ "$tamanho" -lt 4096 ] || [ "$assinatura" != "SQLite format 3" ]; then
  echo "erro: '$ORIGEM' não parece um banco SQLite ($tamanho bytes)." >&2
  exit 1
fi

# O banco atual sai com o `-wal`/`-shm` junto: é pelo nome que o SQLite os
# reencontra, e um `-wal` deixado para trás seria aplicado sobre o banco novo.
if [ -e "$DEV_DB" ]; then
  mkdir -p backups
  guarda="backups/dev-$(date +%Y%m%d-%H%M%S).db"
  mv "$DEV_DB" "$guarda"
  for sufixo in -wal -shm; do
    if [ -e "$DEV_DB$sufixo" ]; then
      mv "$DEV_DB$sufixo" "$guarda$sufixo"
    fi
  done
  echo "==> banco de dev anterior em $guarda"
else
  rm -f "$DEV_DB-wal" "$DEV_DB-shm"
fi

cp "$ORIGEM" "$DEV_DB"
echo "==> $ORIGEM -> $DEV_DB"

echo "==> mix ash.migrate"
if ! mix ash.migrate; then
  echo "erro: a migration falhou; o $DEV_DB já é a cópia de produção, sem migrar." >&2
  [ -n "${guarda:-}" ] && echo "      o anterior está em $guarda." >&2
  exit 1
fi

echo "==> mix dev.anonymize_products"
if ! mix dev.anonymize_products; then
  echo "erro: não consegui trocar os nomes dos produtos; o $DEV_DB está migrado, com os nomes reais." >&2
  exit 1
fi

echo "==> mix dev.reset_passwords"
if ! mix dev.reset_passwords; then
  echo "erro: não consegui trocar as senhas; o $DEV_DB já é a cópia de produção, migrada." >&2
  exit 1
fi

echo
echo "pronto. O 2FA é o de produção (coluna 2FA); para entrar sem o código:"
echo "  TOTP_REQUIRED=false mix phx.server"
