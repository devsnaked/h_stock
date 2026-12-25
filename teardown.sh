#!/usr/bin/env bash
#
# Desmonta o h_stock do servidor — uma loja ou tudo — depois de trazer o
# banco para cá.
#
#   ./teardown.sh --loja norte       # só a loja norte: backup, pergunta, apaga
#   ./teardown.sh                    # tudo: o backup de cada loja, pergunta, apaga
#   ./teardown.sh --saida ~/bkp.db   # escolhe onde salvar (com --loja, ou loja única)
#   ./teardown.sh -y                 # sem perguntar (para automação)
#   ./teardown.sh --sem-backup       # quando não há o que salvar
#
# A ordem importa e é o ponto do script: o banco vem primeiro, é conferido
# aqui (tamanho e assinatura de arquivo SQLite), e só então o servidor é
# desmontado. O que se apaga lá não tem desfazer — o volume de cada loja é o
# sistema inteiro dela: pedidos, produtos, usuários e as ativações de 2FA.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

COMPOSE_FILE="docker-compose.prod.yml"
IMAGE="h_stock"
CADDY="h_stock_caddy"
REDE="h_stock_prod"

# shellcheck source=deploy.lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/deploy.lib.sh"

# --- argumentos ------------------------------------------------------------

DESTINO=""
CONFIRMADO=false
BACKUP=true
SO_LOJA=""

usage() {
  cat <<EOF
uso: ./teardown.sh [opções]

  --loja <nome>       desmonta só esta loja (não a principal: é ela que tem o Caddy)
  --saida <arquivo>   onde salvar o banco (padrão: ./backups/h_stock[-<loja>]-<data>.db)
  --sem-backup        pula o download; só desmonta
  -y                  não pergunta antes de apagar
  -h                  esta ajuda

Configuração em '$CONFIG' (ver deploy.env.example).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --loja)
      SO_LOJA="${2:?--loja precisa de um nome}"
      shift
      ;;
    --saida)
      DESTINO="${2:?--saida precisa de um caminho}"
      shift
      ;;
    --sem-backup) BACKUP=false ;;
    -y | --sim) CONFIRMADO=true ;;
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

if [ -n "$SO_LOJA" ]; then
  if [ "$SO_LOJA" = principal ]; then
    echo "erro: a principal carrega o Caddy das outras. Para tirar tudo, rode sem --loja." >&2
    exit 2
  fi
  usar_loja "$SO_LOJA"
fi

carregar_config
preparar_acesso

echo "==> $TARGET:$REMOTE_DIR"

# As lojas são as que estão **no servidor** (um .env.prod* lá cada), não as
# daqui: desmontar tudo de outra máquina não pode esquecer banco nenhum.
if [ -n "$SO_LOJA" ]; then
  LOJAS=("$SO_LOJA")
  ssh_run "test -f $REMOTE_DIR/.env.prod.$SO_LOJA" || {
    echo "erro: o servidor não tem a loja '$SO_LOJA' ($REMOTE_DIR/.env.prod.$SO_LOJA)." >&2
    exit 1
  }
else
  LOJAS=(principal)
  while IFS= read -r nome; do
    [ -n "$nome" ] && LOJAS+=("$nome")
  done < <(ssh_run "cd $REMOTE_DIR 2>/dev/null && ls -1a | sed -n 's/^\.env\.prod\.//p'" || true)
  # Antes das outras cair: elas saem primeiro, a principal (com o Caddy) por último.
  LOJAS=("${LOJAS[@]:1}" principal)
fi

if [ -n "$DESTINO" ] && [ ${#LOJAS[@]} -gt 1 ]; then
  echo "erro: --saida é para uma loja só; aqui são ${#LOJAS[@]} (${LOJAS[*]})." >&2
  exit 2
fi

# --- o banco vem primeiro --------------------------------------------------

SALVOS=()
if [ "$BACKUP" = true ]; then
  for loja in "${LOJAS[@]}"; do
    usar_loja "$loja"
    echo "==> loja $loja"
    destino="${DESTINO:-$(backup_padrao)}"
    # Conferir antes de destruir: sem o banco aqui, nada lá é apagado.
    baixar_backup "$destino" || {
      echo "      nada foi apagado. Se a aplicação já morreu e o banco não importa" >&2
      echo "      mais, use --sem-backup." >&2
      exit 1
    }
    SALVOS+=("$destino")
  done
fi

# --- confirmação -----------------------------------------------------------

if [ "$CONFIRMADO" != true ]; then
  echo
  if [ -n "$SO_LOJA" ]; then
    echo "Isto apaga do servidor o container e o volume do banco da loja '$SO_LOJA',"
    echo "o .env.prod.$SO_LOJA e o site dela no Caddy. As outras lojas ficam."
  else
    echo "Isto apaga do servidor os containers, as imagens, o diretório"
    echo "$REMOTE_DIR (com os .env.prod*) e o volume do banco de cada loja"
    echo "(${LOJAS[*]}). Não tem desfazer."
  fi
  [ ${#SALVOS[@]} -gt 0 ] && echo "Os backups já estão aqui: ${SALVOS[*]}"
  echo
  read -r -p "Digite o endereço do servidor para confirmar ($SERVER_HOST): " resposta
  if [ "$resposta" != "$SERVER_HOST" ]; then
    echo "não confere; nada foi apagado." >&2
    exit 1
  fi
fi

# --- desmontar -------------------------------------------------------------

if [ -n "$SO_LOJA" ]; then
  usar_loja "$SO_LOJA"
  echo "==> derrubando $PROJETO e o volume dele"
  # Sem `--rmi`: a imagem é a mesma das outras lojas.
  compose_remoto "down -v --remove-orphans"
  ssh_run "rm -f $REMOTE_DIR/.env.prod.$SO_LOJA $REMOTE_DIR/lojas/$SO_LOJA.caddy"
  if ssh_run "$DOCKER inspect -f '{{.State.Running}}' $CADDY 2>/dev/null" | grep -q true; then
    echo "==> recarregando o Caddy sem o site da loja"
    ssh_run "$DOCKER exec $CADDY caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile"
  fi
  echo
  echo "pronto: a loja '$SO_LOJA' saiu de $TARGET."
  [ ${#SALVOS[@]} -gt 0 ] && echo "o banco está em ${SALVOS[*]}"
  exit 0
fi

for loja in "${LOJAS[@]}"; do
  usar_loja "$loja"
  echo "==> derrubando $PROJETO, com o volume"
  rmi=""
  # As imagens dos serviços só saem com a última loja.
  [ "$loja" = principal ] && rmi="--rmi all"
  compose_remoto "down -v $rmi --remove-orphans" || {
    echo "aviso: o compose reclamou em $PROJETO — seguindo para a limpeza do que sobrou." >&2
  }
done

ssh_run "$DOCKER network rm $REDE >/dev/null 2>&1 || true"

echo "==> apagando as imagens do h_stock que sobraram"
ssh_run "$DOCKER images '$IMAGE' --format '{{.Repository}}:{{.Tag}}' | xargs -r $DOCKER rmi -f >/dev/null 2>&1 || true"

echo "==> apagando $REMOTE_DIR"
# Guarda contra um REMOTE_DIR vazio ou `/` num deploy.env mal preenchido.
case "$REMOTE_DIR" in
  "" | "/" | "/*" ) echo "erro: REMOTE_DIR inseguro ('$REMOTE_DIR'); não apaguei." >&2; exit 1 ;;
esac
ssh_run "rm -rf '$REMOTE_DIR'"

echo
echo "pronto: o h_stock saiu de $TARGET."
[ ${#SALVOS[@]} -gt 0 ] && echo "os bancos estão em ${SALVOS[*]}"
echo "para subir de novo: ./deploy.sh --seed"
