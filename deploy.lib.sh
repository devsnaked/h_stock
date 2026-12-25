# Parte comum ao deploy.sh, backup.sh e teardown.sh: ler o `deploy.env`,
# abrir o caminho até o servidor e saber de qual loja se fala. Não faz nada
# sozinho — é `source`-ado por eles, que chamam `carregar_config` e
# `preparar_acesso` quando já sabem o que vão fazer (assim um `-h` não vai
# bater no servidor à toa).

CONFIG="${DEPLOY_ENV:-deploy.env}"

carregar_config() {
  if [ ! -f "$CONFIG" ]; then
    echo "erro: '$CONFIG' não existe. Comece por 'cp deploy.env.example $CONFIG'." >&2
    exit 1
  fi

  # Lido linha a linha, e não com `source`: senha de verdade tem parêntese,
  # cifrão, aspas — e o shell tentaria executar isso. Aqui o valor entra
  # literal, exatamente como está escrito, e não precisa de aspas nenhuma.
  while IFS= read -r linha || [ -n "$linha" ]; do
    case "$linha" in
      '' | '#'*) continue ;;
    esac

    chave="${linha%%=*}"
    valor="${linha#*=}"
    chave="$(printf '%s' "$chave" | tr -d '[:space:]')"

    # Aspas em volta do valor são cortesia de quem escreveu, não parte da
    # senha: se vieram em par, saem.
    case "$valor" in
      \"*\") valor="${valor#\"}" && valor="${valor%\"}" ;;
      \'*\') valor="${valor#\'}" && valor="${valor%\'}" ;;
    esac

    case "$chave" in
      SERVER_HOST | SERVER_USER | SERVER_PORT | SERVER_PASSWORD | SSH_KEY | SERVER_SUDO | REMOTE_DIR)
        printf -v "$chave" '%s' "$valor"
        ;;
      *)
        echo "aviso: '$CONFIG' tem uma chave que o deploy não conhece: $chave" >&2
        ;;
    esac
  done <"$CONFIG"

  SERVER_HOST="${SERVER_HOST:?defina SERVER_HOST em $CONFIG}"
  SERVER_USER="${SERVER_USER:-root}"
  SERVER_PORT="${SERVER_PORT:-22}"
  SERVER_PASSWORD="${SERVER_PASSWORD:-}"
  SSH_KEY="${SSH_KEY:-}"
  SERVER_SUDO="${SERVER_SUDO:-false}"
  REMOTE_DIR="${REMOTE_DIR:-/opt/h_stock}"
  TARGET="$SERVER_USER@$SERVER_HOST"
}

preparar_acesso() {
  # `ssh`/`scp` com senha precisam do sshpass; sem senha, vale a chave do
  # agente, que é o caminho recomendado.
  SSH=(ssh -p "$SERVER_PORT" -o StrictHostKeyChecking=accept-new)
  SCP=(scp -P "$SERVER_PORT" -o StrictHostKeyChecking=accept-new)

  if [ -n "$SSH_KEY" ]; then
    [ -f "$SSH_KEY" ] || {
      echo "erro: chave '$SSH_KEY' não existe." >&2
      exit 1
    }
    SSH+=(-i "$SSH_KEY" -o IdentitiesOnly=yes)
    SCP+=(-i "$SSH_KEY" -o IdentitiesOnly=yes)
  fi

  if [ -n "$SERVER_PASSWORD" ]; then
    command -v sshpass >/dev/null || {
      echo "erro: SERVER_PASSWORD está definida mas o sshpass não está instalado." >&2
      echo "      instale (apt install sshpass) ou use chave SSH e deixe a senha vazia." >&2
      exit 1
    }
    # Pelo ambiente, não pela linha de comando: argumento de processo é público.
    export SSHPASS="$SERVER_PASSWORD"
    SSH=(sshpass -e "${SSH[@]}")
    SCP=(sshpass -e "${SCP[@]}")
  fi

  # `docker` ou `sudo docker`, conforme o usuário do servidor esteja ou não no
  # grupo docker.
  DOCKER="docker"
  # Para o compose receber variáveis: `sudo` limpa o ambiente, então elas vão
  # depois dele, pelo `env`.
  DOCKER_ENV="env"
  if [ "$SERVER_SUDO" = "true" ]; then
    DOCKER="sudo -n docker"
    DOCKER_ENV="sudo -n env"
    if [ -n "$SERVER_PASSWORD" ]; then
      # Aquece o sudo agora, para os comandos seguintes não pararem pedindo
      # senha no meio de um cano de dados.
      ssh_run "sudo -S -v" <<<"$SERVER_PASSWORD" 2>/dev/null || {
        echo "erro: sudo recusou a senha em $TARGET." >&2
        exit 1
      }
    fi
  fi
}

ssh_run() { "${SSH[@]}" "$TARGET" "$@"; }

# --- lojas -------------------------------------------------------------------
#
# Cada loja é um `.env.prod*` aqui: `.env.prod` é a principal e
# `.env.prod.<loja>` cada uma das outras. Do nome saem o projeto do compose, o
# container e, por consequência, o volume do banco — que é por isso que o nome
# da principal não muda: `h_stock` é o projeto que já está no ar, e o volume
# dele (`h_stock_h_stock_data`) é o banco que já existe.

# Nome que vale para loja: vira projeto, container, arquivo e nome de backup.
# Começa por letra para o glob dos backups da principal (`h_stock-<data>`) não
# pegar os de loja.
loja_valida() { [[ "$1" =~ ^[a-z][a-z0-9]*(-[a-z0-9]+)*$ ]] && [ "$1" != principal ] && [ "$1" != example ]; }

# As lojas configuradas aqui, a principal primeiro.
lojas_locais() {
  local arquivo nome
  [ -f .env.prod ] && echo principal
  for arquivo in .env.prod.*; do
    [ -f "$arquivo" ] || continue
    nome="${arquivo#.env.prod.}"
    [ "$nome" = example ] && continue
    if loja_valida "$nome"; then
      echo "$nome"
    else
      echo "aviso: '$arquivo' ignorado — nome de loja é minúscula, número e hífen, começando por letra." >&2
    fi
  done
}

# Escolhe a loja com que os comandos seguintes trabalham.
usar_loja() {
  LOJA="$1"
  if [ "$LOJA" = principal ]; then
    ENV_FILE=".env.prod"
    PROJETO="h_stock"
  else
    loja_valida "$LOJA" || {
      echo "erro: '$LOJA' não é nome de loja (minúscula, número e hífen, começando por letra)." >&2
      exit 2
    }
    ENV_FILE=".env.prod.$LOJA"
    PROJETO="h_stock_$LOJA"
  fi
  APP_CONTAINER="$PROJETO"
}
usar_loja principal

# Onde o backup da loja atual cai por padrão.
backup_padrao() {
  if [ "$LOJA" = principal ]; then
    echo "backups/h_stock-$(date +%Y%m%d-%H%M%S).db"
  else
    echo "backups/h_stock-$LOJA-$(date +%Y%m%d-%H%M%S).db"
  fi
}

# O compose da loja atual no servidor, sempre com o arquivo, o projeto e o
# `.env` certos. Só a principal liga o perfil do Caddy.
compose_remoto() {
  local perfil=""
  [ "$LOJA" = principal ] && perfil="--profile proxy"
  ssh_run "cd $REMOTE_DIR && $DOCKER_ENV APP_CONTAINER=$APP_CONTAINER APP_ENV_FILE=$ENV_FILE docker compose -p $PROJETO -f $COMPOSE_FILE $perfil $*"
}

# Gera a cópia no servidor e a traz para `$1`, conferida. A cópia só sai do
# volume depois de conferida aqui: se algo der errado no caminho, ela fica lá.
# Retorna 1 (com a mensagem) em vez de sair — quem chama decide o que dizer.
baixar_backup() {
  local destino="$1" remoto tamanho assinatura
  mkdir -p "$(dirname "$destino")" || return 1

  echo "==> gerando a cópia no servidor"
  # `bin/backup` é `VACUUM INTO` por dentro: com o WAL ligado, copiar o
  # arquivo cru traria um banco pela metade.
  remoto="$(compose_remoto "exec -T app /app/bin/backup" | tr -d '\r')"
  if [ $? -ne 0 ] || [ -z "$remoto" ]; then
    echo "erro: não consegui gerar o backup — a aplicação está de pé lá?" >&2
    return 1
  fi

  echo "==> trazendo $remoto"
  # Direto do container para o seu disco, sem escala.
  if ! compose_remoto "exec -T app cat '$remoto'" >"$destino"; then
    echo "erro: o download falhou; a cópia continua no servidor em $remoto." >&2
    return 1
  fi

  # Um arquivo vazio, ou o texto de um erro que tenha vazado pelo cano, não é
  # backup nenhum.
  tamanho=$(wc -c <"$destino" | tr -d ' ')
  assinatura=$(head -c 15 "$destino" || true)
  if [ "$tamanho" -lt 4096 ] || [ "$assinatura" != "SQLite format 3" ]; then
    echo "erro: '$destino' não parece um banco SQLite ($tamanho bytes);" >&2
    echo "      a cópia continua no servidor em $remoto." >&2
    return 1
  fi

  compose_remoto "exec -T app rm -f '$remoto'" ||
    echo "aviso: não consegui apagar $remoto do servidor." >&2

  echo "==> backup em $destino ($(numfmt --to=iec "$tamanho" 2>/dev/null || echo "$tamanho bytes"))"
}
