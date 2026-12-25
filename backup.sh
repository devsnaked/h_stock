#!/usr/bin/env bash
#
# Traz o banco de uma loja de produção para cá, sem mexer em mais nada no
# servidor.
#
#   ./backup.sh                    # loja principal: ./backups/h_stock-<data>.db
#   ./backup.sh --loja norte       # loja norte: ./backups/h_stock-norte-<data>.db
#   ./backup.sh --todas            # uma cópia de cada loja daqui
#   ./backup.sh --saida ~/bkp.db   # escolhe onde salvar
#
# Mesma configuração do deploy (`deploy.env`). A cópia é gerada lá pelo
# `bin/backup`, vem direto do container para o seu disco, é conferida aqui e
# só então é apagada do servidor.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

COMPOSE_FILE="docker-compose.prod.yml"

# shellcheck source=deploy.lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/deploy.lib.sh"

DESTINO=""
LOJAS=()
TODAS=false

usage() {
  cat <<EOF
uso: ./backup.sh [opções]

  --loja <nome>       de qual loja ('principal' é a do .env.prod; padrão)
  --todas             de todas as lojas que têm .env.prod* aqui
  --saida <arquivo>   onde salvar o banco (padrão: ./backups/h_stock[-<loja>]-<data>.db)
  -h                  esta ajuda

Configuração em '$CONFIG' (ver deploy.env.example).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --saida)
      DESTINO="${2:?--saida precisa de um caminho}"
      shift
      ;;
    --loja)
      LOJAS+=("${2:?--loja precisa de um nome}")
      shift
      ;;
    --todas) TODAS=true ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "opção desconhecida: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

if [ "$TODAS" = true ]; then
  [ ${#LOJAS[@]} -eq 0 ] || { echo "erro: --todas ou --loja, não os dois." >&2; exit 2; }
  mapfile -t LOJAS < <(lojas_locais)
fi
[ ${#LOJAS[@]} -gt 0 ] || LOJAS=(principal)

if [ -n "$DESTINO" ] && [ ${#LOJAS[@]} -gt 1 ]; then
  echo "erro: --saida é para uma loja só." >&2
  exit 2
fi

# Nome validado antes de bater no servidor.
for loja in "${LOJAS[@]}"; do usar_loja "$loja"; done

carregar_config
preparar_acesso

echo "==> $TARGET:$REMOTE_DIR"

for loja in "${LOJAS[@]}"; do
  usar_loja "$loja"
  echo "==> loja $loja ($APP_CONTAINER)"
  baixar_backup "${DESTINO:-$(backup_padrao)}" || exit 1
done
