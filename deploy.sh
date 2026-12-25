#!/usr/bin/env bash
#
# Deploy do h_stock: constrói a imagem aqui, empurra para o servidor e sobe
# cada loja.
#
#   cp deploy.env.example deploy.env   # host, usuário, senha
#   ./deploy.sh                        # constrói, envia, sobe todas as lojas
#   ./deploy.sh --seed                 # idem + cria o admin de quem não tem
#   ./deploy.sh --loja norte --seed    # só a loja norte (primeira subida dela)
#
# Uma loja é um arquivo de ambiente aqui: `.env.prod` é a principal (a que
# carrega o Caddy) e `.env.prod.<loja>` cada uma das outras — cada uma com o
# seu banco, os seus segredos, o seu domínio e o seu admin. A imagem é uma só.
#
# O servidor não precisa do código, nem de Elixir, nem de Node: recebe a
# imagem pronta. A transferência é um cano — `docker save | gzip | ssh |
# docker load` — de propósito: não sobra tarball nenhum nem aqui nem lá.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

COMPOSE_FILE="docker-compose.prod.yml"
IMAGE="h_stock"
CADDY="h_stock_caddy"
REDE="h_stock_prod"

# shellcheck source=deploy.lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/deploy.lib.sh"

# --- argumentos ------------------------------------------------------------

SEED=false
FORCE=false
ESCOLHIDAS=()

usage() {
  cat <<EOF
uso: ./deploy.sh [opções]

  --loja <nome>  sobe só esta loja ('principal' é a do .env.prod); repetível.
                 Sem ela, sobem todas as que têm .env.prod* aqui.
  --seed         roda os seeds depois de subir (cria o admin; é idempotente)
  --force        reconstrói e reenvia mesmo que o servidor já tenha esta versão
  -h             esta ajuda

Configuração em '$CONFIG' (ver deploy.env.example).
Para desmontar no servidor, é o ./teardown.sh.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --seed) SEED=true ;;
    --force) FORCE=true ;;
    --loja)
      ESCOLHIDAS+=("${2:?--loja precisa de um nome}")
      shift
      ;;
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

# --- lojas -----------------------------------------------------------------

if [ ! -f .env.prod ]; then
  echo "erro: .env.prod não existe aqui." >&2
  echo "      'cp .env.prod.example .env.prod' e preencha — é a loja principal, a do Caddy." >&2
  exit 1
fi

mapfile -t TODAS < <(lojas_locais)

if [ ${#ESCOLHIDAS[@]} -eq 0 ]; then
  ALVO=("${TODAS[@]}")
else
  ALVO=()
  for loja in "${ESCOLHIDAS[@]}"; do
    usar_loja "$loja"
    [ -f "$ENV_FILE" ] || {
      echo "erro: a loja '$loja' não tem $ENV_FILE aqui." >&2
      exit 1
    }
    ALVO+=("$loja")
  done
fi

carregar_config
preparar_acesso

# --- versão ----------------------------------------------------------------

# A tag é o commit. Árvore suja vira `-dirty` e nunca é considerada "já
# enviada": duas árvores sujas diferentes têm o mesmo commit.
if git rev-parse --git-dir >/dev/null 2>&1; then
  TAG="$(git rev-parse --short HEAD)"
  git diff --quiet && git diff --cached --quiet || TAG="${TAG}-dirty"
else
  TAG="$(date +%Y%m%d-%H%M%S)"
fi

[[ "$TAG" == *-dirty ]] && FORCE=true

echo "==> h_stock:$TAG  ->  $TARGET:$REMOTE_DIR  (lojas: ${ALVO[*]})"

# --- pré-requisitos --------------------------------------------------------

command -v docker >/dev/null || { echo "erro: docker não encontrado aqui." >&2; exit 1; }

ssh_run "command -v docker >/dev/null" || {
  echo "erro: o servidor não tem docker instalado." >&2
  exit 1
}

env_de() { grep -E "^$2=" "$1" | head -1 | cut -d= -f2- | tr -d "\"'"; }

# Sem domínio próprio, o endereço sai do próprio IP: o sslip.io resolve
# `203-0-113-10.sslip.io` (e `norte.203-0-113-10.sslip.io`) para `203.0.113.10`.
# Não é firula — é o que dá ao Caddy um *nome* para pedir certificado; para um
# IP pelado o Let's Encrypt não emite, e sem certificado a senha e o código do
# 2FA iriam em texto claro.
sslip_de() { echo "${1//./-}.sslip.io"; }

# Confere todas as lojas daqui, não só as que vão subir: o Caddy recebe o
# domínio de todas, e um arquivo com valor de exemplo quebraria a config dele.
declare -A HOST_DE=()
declare -A DONO_DO_HOST=()
declare -A DONO_DO_SEGREDO=()

for loja in "${TODAS[@]}"; do
  usar_loja "$loja"

  for var in SECRET_KEY_BASE TOKEN_SIGNING_SECRET; do
    valor="$(env_de "$ENV_FILE" "$var")"
    case "$valor" in
      "" | troque-me*)
        echo "erro: $var em $ENV_FILE ainda está com o valor de exemplo." >&2
        echo "      gere um com 'mix phx.gen.secret'." >&2
        exit 1
        ;;
    esac
    # Segredo repetido entre lojas é .env copiado e esquecido: cada loja
    # assina as próprias sessões.
    if [ -n "${DONO_DO_SEGREDO[$valor]:-}" ]; then
      echo "erro: $ENV_FILE repete um segredo de ${DONO_DO_SEGREDO[$valor]}; gere outro com 'mix phx.gen.secret'." >&2
      exit 1
    fi
    DONO_DO_SEGREDO[$valor]="$ENV_FILE"
  done

  phx_host="$(env_de "$ENV_FILE" PHX_HOST)"
  case "$phx_host" in
    "" | *exemplo.com.br* | 203-0-113-10.sslip.io)
      echo "erro: PHX_HOST em $ENV_FILE ainda está com o valor de exemplo." >&2
      if [[ "$SERVER_HOST" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        if [ "$loja" = principal ]; then
          echo "      para este servidor: PHX_HOST=$(sslip_de "$SERVER_HOST")" >&2
        else
          echo "      para este servidor: PHX_HOST=$loja.$(sslip_de "$SERVER_HOST")" >&2
        fi
      fi
      exit 1
      ;;
    *.sslip.io | *.nip.io)
      # Nome derivado de outro IP é o erro clássico de reaproveitar o .env de
      # outra instalação: o Caddy pediria certificado para uma máquina que
      # não é esta, e a tela não abriria. O IP é o último rótulo antes do
      # serviço (`norte.1-2-3-4.sslip.io`).
      ip_no_nome="${phx_host%.sslip.io}"
      ip_no_nome="${ip_no_nome%.nip.io}"
      ip_no_nome="${ip_no_nome##*.}"
      ip_no_nome="${ip_no_nome//-/.}"
      if [ "$ip_no_nome" != "$SERVER_HOST" ]; then
        echo "aviso: PHX_HOST de $ENV_FILE aponta para $ip_no_nome, e você está entregando em $SERVER_HOST." >&2
      fi
      ;;
  esac

  if [ -n "${DONO_DO_HOST[$phx_host]:-}" ]; then
    echo "erro: $ENV_FILE e ${DONO_DO_HOST[$phx_host]} têm o mesmo PHX_HOST ($phx_host)." >&2
    exit 1
  fi
  DONO_DO_HOST[$phx_host]="$ENV_FILE"
  HOST_DE[$loja]="$phx_host"
done

# --- já está lá? -----------------------------------------------------------

if [ "$FORCE" = false ] && ssh_run "$DOCKER image inspect $IMAGE:$TAG >/dev/null 2>&1"; then
  echo "==> servidor já tem h_stock:$TAG; pulando build e envio (--force refaz)"
else
  echo "==> construindo a imagem"
  docker build -t "$IMAGE:$TAG" .

  echo "==> enviando (imagem comprimida, direto para o docker do servidor)"
  # A versão anterior fica marcada como `previous` antes da troca: se esta
  # subir quebrada, o caminho de volta é um `docker tag` no servidor.
  ssh_run "$DOCKER image inspect $IMAGE:latest >/dev/null 2>&1 && $DOCKER tag $IMAGE:latest $IMAGE:previous || true"

  docker save "$IMAGE:$TAG" | gzip -1 | ssh_run "gunzip | $DOCKER load"
  ssh_run "$DOCKER tag $IMAGE:$TAG $IMAGE:latest"
fi

# --- arquivos de configuração ----------------------------------------------

echo "==> enviando compose, Caddyfile e os .env.prod*"
ssh_run "mkdir -p $REMOTE_DIR/lojas"
ENVS=()
for loja in "${TODAS[@]}"; do
  usar_loja "$loja"
  ENVS+=("$ENV_FILE")
done
"${SCP[@]}" "$COMPOSE_FILE" Caddyfile "${ENVS[@]}" "$TARGET:$REMOTE_DIR/"
# Os .env carregam os segredos: no servidor eles são só do dono.
ssh_run "cd $REMOTE_DIR && chmod 600 ${ENVS[*]}"

# Um site do Caddy por loja além da principal, sempre pelo nome do container.
# Só se escreve: loja que não tem .env aqui (deploy feito de outra máquina)
# continua com o arquivo que já estava lá. Quem tira é o `teardown.sh --loja`.
for loja in "${TODAS[@]}"; do
  [ "$loja" = principal ] && continue
  usar_loja "$loja"
  printf '%s {\n\tencode zstd gzip\n\treverse_proxy %s:4000\n}\n' "${HOST_DE[$loja]}" "$APP_CONTAINER" |
    ssh_run "cat > $REMOTE_DIR/lojas/$loja.caddy"
done

ssh_run "$DOCKER network inspect $REDE >/dev/null 2>&1 || $DOCKER network create $REDE >/dev/null"

# O Caddy que já está de pé passa à config nova **antes** de qualquer loja
# nova entrar na rede. A config antiga repassava para `app`, e `app` é o
# serviço de todas as lojas: com uma segunda loja na rede, metade dos acessos
# da principal iria parar no banco da outra. O reload também valida a config;
# se falhar, nada subiu.
caddy_de_pe() { ssh_run "$DOCKER inspect -f '{{.State.Running}}' $CADDY 2>/dev/null" | grep -q true; }

recarregar_caddy() {
  echo "==> recarregando o Caddy"
  ssh_run "$DOCKER exec $CADDY caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile"
}

if caddy_de_pe; then
  recarregar_caddy
  # Caddy de antes das lojas não monta `lojas/`: só a subida da principal o
  # recria com a montagem. Sem ela, a loja subiria e ninguém a acharia.
  if [[ " ${ALVO[*]} " != *" principal "* ]] &&
    ! ssh_run "$DOCKER inspect -f '{{range .Mounts}}{{.Destination}} {{end}}' $CADDY" | grep -q /etc/caddy/lojas; then
    echo "erro: o Caddy no ar é de antes das lojas. Rode uma vez sem --loja (ou com --loja principal)." >&2
    exit 1
  fi
fi

# --- subir -----------------------------------------------------------------

for loja in "${ALVO[@]}"; do
  usar_loja "$loja"
  echo "==> subindo $loja ($PROJETO)"
  # Sem `--build`: a imagem já chegou pronta, e o servidor não tem o código.
  compose_remoto "up -d --remove-orphans"
  # O compose recria pelo que mudou na config, não pela imagem: `latest`
  # apontando para uma imagem nova deixa o container de pé na antiga, e o
  # deploy diria "pronto" sem ter trocado nada. Só o app; o Caddy fica.
  rodando="$(ssh_run "$DOCKER inspect -f '{{.Image}}' $APP_CONTAINER")"
  nova="$(ssh_run "$DOCKER image inspect -f '{{.Id}}' $IMAGE:latest")"
  if [ "$rodando" != "$nova" ]; then
    echo "==> $APP_CONTAINER estava numa imagem anterior; recriando"
    compose_remoto "up -d --force-recreate --no-deps app"
  fi

  echo "==> esperando o healthcheck de $APP_CONTAINER"
  healthy=false
  for _ in $(seq 1 45); do
    status="$(ssh_run "$DOCKER inspect -f '{{.State.Health.Status}}' $APP_CONTAINER 2>/dev/null" || echo unknown)"
    case "$status" in
      healthy) healthy=true; break ;;
      unhealthy) break ;;
    esac
    sleep 2
  done

  if [ "$healthy" != true ]; then
    echo "erro: $APP_CONTAINER não ficou saudável (estado: ${status:-?}). Últimas linhas:" >&2
    compose_remoto "logs --tail 40 app" >&2 || true
    echo >&2
    echo "para voltar à versão anterior:" >&2
    echo "  ssh $TARGET 'docker tag $IMAGE:previous $IMAGE:latest' && ./deploy.sh --loja $loja" >&2
    exit 1
  fi

  if [ "$SEED" = true ]; then
    echo "==> seeds de $loja"
    compose_remoto "exec -T app /app/bin/seed"
  fi
done

# A subida da principal pode ter recriado o Caddy (que então já leu tudo);
# senão, este reload é o que faz uma loja nova passar a ser atendida.
caddy_de_pe && recarregar_caddy

# --- limpeza ---------------------------------------------------------------

# Só as imagens antigas do h_stock e o lixo solto do docker. Volume nenhum é
# tocado: é lá que mora o banco de cada loja.
echo "==> limpando imagens antigas no servidor"
ssh_run "$DOCKER images '$IMAGE' --format '{{.Repository}}:{{.Tag}}' \
  | grep -v -e ':latest\$' -e ':previous\$' -e ':$TAG\$' \
  | xargs -r $DOCKER rmi -f >/dev/null 2>&1 || true"
ssh_run "$DOCKER image prune -f >/dev/null"

echo
for loja in "${ALVO[@]}"; do
  echo "pronto: $loja -> https://${HOST_DE[$loja]}"
done
