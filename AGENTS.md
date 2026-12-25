# h_stock

Aplicação Phoenix com **Ash** no domínio e **Inertia.js + React/TypeScript** na
interface. Leia esta seção antes das genéricas mais abaixo: as partes de
LiveView/HEEx/core_components do guia padrão do Phoenix **não se aplicam** à
renderização de páginas aqui.

## Arquitetura

- `lib/core/` — domínio (`Core.*`), em recursos Ash sobre AshSqlite:
  - `Core.Accounts` — usuários, perfis (`:admin`/`:employee`/`:driver`) e as
    permissões `can_manage_stock` e `can_manage_orders`;
  - `Core.Inventory` — produtos e histórico de estoque;
  - `Core.Orders` — pedidos, seus itens, a entrega (endereço + entregador) e
    os clientes;
  - `Core.Analytics` — as séries do painel; `Core.Geocoding` — endereço para
    coordenada (Nominatim/OSM).
  - `Core.Notifications` — notificação no celular (Web Push) e os aparelhos
    inscritos de cada pessoa.
- `lib/web/` — camada web (`Web.*`). Controllers finos que devolvem páginas
  Inertia; nenhuma LiveView de aplicação.
- `assets/js/pages/` — uma página React por componente Inertia. O nome que o
  controller passa (`render_inertia(conn, "Orders/New")`) mapeia direto para
  `assets/js/pages/Orders/New.tsx`.
- OTP app: `:h_stock`. É o nome usado em `config :h_stock, ...`.

## Regras do domínio (não invente outras)

- **Peso é sempre grama** (`Decimal`) no banco. `unit` (`:g`/`:kg`) é só
  apresentação. Preço e custo são sempre **por grama**; converta na borda
  (controller ou front), nunca no meio do domínio.
- **Estoque é lote, e lote não se mistura.** Cada entrada abre um
  `Core.Inventory.Batch` com o custo pago e o saldo dele. Duas compras do
  mesmo produto por preços diferentes são dois lotes, e continuam dois.
- **Saldo não se edita.** `Product.stock_grams` é a soma dos lotes e só muda
  por `add_stock` (abre lote), `remove_stock`, `return_stock` ou
  `adjust_stock` (os três dizem em qual lote mexem), que gravam a
  `StockMovement` correspondente na mesma transação. `grams` da movimentação é
  assinado (+entra / −sai).
- **Custo de lote se corrige; saldo, não.** `Batch.correct_cost` (via
  `Inventory.correct_batch_cost/4`) acerta o `cost_per_gram` de um lote — é o
  número da compra digitado errado, não movimentação: peso não muda e nada
  entra no histórico de estoque, só no log de auditoria
  (`:stock_cost_corrected`, com o antes e o depois). Vale daqui para a frente:
  item de pedido já registrado guarda o custo que copiou.
- **Pagamento de produto é dinheiro que saiu, não estoque.**
  `Core.Inventory.ProductPayment` (aba "Pagamentos" do produto, rota
  `POST /produtos/:id/pagamentos`) guarda o que o admin pagou pela
  mercadoria, com o dia do pagamento (nunca no futuro). Não mexe em peso nem
  em custo de lote; é imutável e escreve no log
  (`:product_payment_registered`). O painel abate do faturamento os
  pagamentos do período pelo `paid_on` (`Analytics.sales/5`, `payments` e
  `net_revenue`) — só para o admin, a mesma régua da policy do recurso —,
  como uma conta à vista (vendas − pago em produtos = líquido), não numa
  dica. Na listagem do estoque, o card do admin traz o custo da compra
  (`Product.purchased_cost`, soma de `Batch.total_cost`) contra o pago
  (`Product.paid_total`); o serializer só manda os dois com `payments: true`.
- **Toda saída escolhe o lote** — inclusive a venda. É o custo daquele lote
  que vira o lucro; sem a escolha, o lucro seria chute. Cancelamento devolve
  ao **mesmo** lote (`return_stock`), nunca abre um novo.
- **Dinheiro é calculado no servidor.** O front manda produto, lote e peso;
  subtotal, desconto, total e `cost_total` saem de
  `Core.Orders.Changes.BuildOrder`. Nunca confie em total vindo do navegador.
- **Custo e preço são congelados na venda.** `OrderItem` copia
  `price_per_gram` do produto e `cost_per_gram`/`batch_label` do lote: mudar
  preço ou comprar mais caro depois não reescreve o lucro de um pedido antigo.
- **Custo e lucro são do grupo do estoque.** Admin ou `can_manage_stock` — a
  mesma régua do histórico de movimentações. Quem esconde é o
  `Web.Serializers` (`costs: true`), não a tela: o campo simplesmente não sai
  do servidor. O funcionário comum enxerga o lote (precisa, para vender), mas
  não o que ele custou.
- **O preço da linha é uma faixa do produto, e escolhê-lo é do grupo do
  estoque.** `Product.min_price_per_gram` ("valor de custo" na tela, o
  mínimo de venda) até `price_per_gram` (o preço de venda, o máximo e o que o
  balcão cobra). Admin ou `can_manage_stock` mandam `price_per_gram` por
  linha, conferido contra a faixa em `BuildOrder.price_for/3`; quem pode é a
  policy `Checks.SetsPrice` — manter o preço de uma linha na edição não
  conta, para o balcão poder editar o resto. `at_cost` (o atalho para o
  mínimo, por linha ou o pedido inteiro pela opção "Custo" do desconto) é
  **desconto**, e é de todo mundo que vende.
- **O desconto tem piso: o valor de custo.** O total do pedido não fica
  abaixo da soma, linha a linha, de peso × valor de custo do produto
  (`BuildOrder.check_discount_floor/4`, no registro e na edição dos itens).
  Produto sem valor de custo não entra no piso. Por isso o valor de custo
  sai também para quem monta pedido (`Serializers.product(min_price: true)`).
  O valor de custo **não é o custo do lote**: o lucro continua saindo do
  lote, e vender perto do mínimo pode dar prejuízo se o lote custou mais.
  Produto sem valor de custo (cadastrado antes da faixa) vende só pelo preço
  de venda; o cadastro e a edição do produto exigem o campo, as ações de
  estoque não. O mesmo lote a preços diferentes são linhas diferentes, e o
  saldo é conferido por lote, somando todas.
- **Pedido pronto vai para um entregador.** O balcão escolhe para quem mandar
  na hora da venda (argumento `driver_id` do `:register`) ou depois, pela tela
  do pedido (`assign_driver`) — as duas portas passam pela mesma
  `Changes.AssignDriver`, que recusa quem não é entregador ativo e recusa
  entregador em pedido de retirada. O pedido
  continua `:pending` até alguém dizer que saiu — quem marca a saída e a
  entrega é quem está com a mercadoria. Reabrir devolve o pedido à fila **e**
  tira o entregador.
- **Entregador é o perfil de menos alcance.** Não vende, não vê estoque, não
  cancela e não despacha: só os pedidos que estão com ele
  (`Order.for_driver`). `can_manage_stock`/`can_manage_orders` são zerados
  para ele no domínio (`NormalizePermissions`), não na tela.
- **Visualizador (`role: :viewer`) enxerga como o admin e não age.** Ver é
  uma régua e agir é outra: as policies de leitura que são "só admin" (ou
  do grupo do estoque/pedidos) aceitam o visualizador, e todo recurso de
  estoque e pedido tem a trava "visualizador não cria, altera nem apaga" —
  explícita, porque algumas escritas só pedem `actor_present()`. Flags são
  zeradas para ele (`NormalizePermissions`), como no entregador. Na web,
  `sees_stock?`/`sees_orders?`/`admin_view?` decidem o que se mostra e
  `manages_*?` o que se oferece; o plug `ReadOnly` antecipa a recusa de
  escrita e de tela de formulário (`/novo`, `/editar`), menos `/seguranca`
  (a própria conta). Recurso ou ação nova: a leitura do admin vale para o
  visualizador, a escrita não. **A exceção é vender:** com
  `can_register_orders` (flag só dele; `NormalizePermissions` zera nos outros
  perfis) ele registra pedido — a policy de criação de `Order`/`OrderItem`
  e o plug abrem só `/pedidos/novo` e `POST /pedidos`. Editar, cancelar,
  despachar e lançar pagamento, nem na própria venda. Na web, quem vende é
  `registers_orders?` (é também quem recebe o link de acompanhamento).
- **`can_manage_orders` é a régua dos pedidos**, igual à do estoque: sem ela o
  funcionário só alcança os pedidos que registrou; com ela, os de toda a
  equipe (ver, cancelar, despachar) — e por isso também lê os usuários
  (policy de `User`), senão quem vendeu cada pedido sairia "—" na lista e no
  painel. Admin já tem por definição.
- **Cliente é cadastro (`Core.Orders.Customer`), e o pedido aponta para
  ele.** `Order.customer_id` diz quem é; `Order.customer_name` é o nome
  **como estava na venda** (retrato, como o preço do item): renomear o
  cliente não reescreve pedido antigo. O nome não se repete sem caixa,
  acento ou espaço (`Customer.key/1`, índice único em `key`). Quem vende
  cadastra na própria venda: nome novo digitado no pedido vira cliente na
  transação do registro/edição (`Changes.SetCustomer`); a tela de clientes
  (`/clientes`) cria e corrige só para o gestor de pedidos, e ler é de todo
  o balcão (entregador, não). Na tela, toda venda pede o cliente; no
  domínio, só a prazo — como a forma de pagamento. Quanto cada um deve é
  `Core.Orders.customer_balances/2`, lido **com o ator**: o funcionário
  comum vê a dívida das vendas dele. Sem destroy: cliente com pedido não
  some. Filtro de pedidos por cliente é pelo id (`?cliente=`), não pelo nome.
- **Endereço de entrega mora no pedido**, não no cliente: cada entrega tem o
  seu. As coordenadas (`delivery_lat/lon`) são gravadas junto quando a
  pessoa escolhe o ponto no mapa; a geocodificação (`Core.Geocoding`) é
  opcional — serviço fora do ar não pode impedir a venda.
- **Venda a prazo é o pedido com `payment_due_on`.** Sem ele, a venda é à
  vista e não há o que receber. A prazo exige o nome do cliente e vencimento
  de hoje em diante (dia da loja); fica em aberto (`paid_at` vazio) até os
  comprovantes cobrirem o restante. "Vencido" é `Core.Orders.overdue?/2`,
  nunca conta feita na tela. "Não pagos" é completo + a prazo + sem quitação
  — à vista e cancelado ficam de fora.
- **A prazo, o pagamento se divide em entrada, parcelas e restante, e
  parcela é comprovante com valor.** `down_payment` é o que o cliente pagou
  no balcão na venda. Depois, cada comprovante que o gestor de pedidos anexa
  diz quanto entrou (`PaymentReceipt.amount`): obrigatório enquanto falta
  receber, maior que zero e no máximo o restante
  (`Changes.CheckReceiptAmount`); à vista, quitado ou cancelado, o
  comprovante vem sem valor. A soma fica em `Order.amount_received`, que só
  `:settle_payments` mexe (`Changes.SettleReceipt`, na transação do
  comprovante, somando ao anexar e subtraindo ao remover). O restante é
  `Core.Orders.balance_due/1` (total − entrada − recebido); zerou, o pedido
  está quitado (`paid_at` e log `:order_paid`), e remover um comprovante
  antes da finalização reabre. **Não existe baixa sem comprovante**: o
  botão "Recebido" (`:mark_paid`) acabou, e quem vendeu não recebe a própria
  conta. Entrada menor que o total (`Changes.CheckDownPayment`, depois de
  `BuildOrder`/`EditItems`), zerada na venda à vista e travada depois da
  quitação; a edição não deixa o total abaixo de entrada + recebido, e a
  venda com parcela recebida não vira à vista. No painel a entrada é caixa
  ("à vista"); vendido a prazo é `Orders.financed/1` (do dia da venda); a
  receber e vencido, o que ainda falta; recebido, os valores dos
  comprovantes pela data de cada um.
- **Pedido se edita, e o estoque anda junto.** `Order.edit` mexe em
  cliente, observação, endereço/ponto, forma de pagamento e itens (peso,
  incluir, tirar — `Changes.EditItems`). Peso a mais sai do lote, peso a
  menos e linha tirada voltam **ao mesmo lote**, na transação da edição.
  Linha que já existia guarda preço e custo da venda; linha nova copia os de
  agora; lote que já está no pedido é sempre a mesma linha. O desconto é o
  que o pedido tinha, refeito sobre o novo subtotal. Retirada não ganha
  endereço, cancelado não se edita, conta paga não troca forma de pagamento
  nem itens, e vencimento só é validado (hoje em diante) quando muda. Régua
  do cancelamento. Quem editou (`edited_by`/`edited_at`) e o estado anterior
  (log `:order_updated`, com `antes`/`depois`, itens inclusos) são **só do
  admin**: o serializer só manda os campos com `edits: true`.
- **Comprovante de pagamento é anexo do pedido, e é do gestor de pedidos.**
  `Core.Orders.PaymentReceipt` (cartão "Comprovantes" na tela do pedido,
  rotas `/pedidos/:id/comprovantes`) guarda foto ou PDF: anexar, abrir e
  remover são de admin ou `can_manage_orders` (policy do recurso; o
  serializer só manda `receipts` com `receipts: true`). **O arquivo mora no
  banco**, para o backup e o `restore-dev.sh` levarem junto; o conteúdo
  (`content`) fica fora das leituras normais e é pedido só por
  `Orders.receipt_file/3`. **O tipo sai dos bytes** (JPEG, PNG, WebP, PDF;
  `Changes.ReadReceiptFile`), nunca do nome ou do navegador, e é com ele que
  o arquivo volta (`nosniff`). Até 5 MB; a foto é reduzida no navegador
  (`lib/receipt.ts`) antes de subir. Anexar e remover vão para o log
  (`:order_receipt_attached`/`:order_receipt_removed`); o arquivo removido
  não volta.
- **Pedido se finaliza, e finalizar é do gestor.** `Order.finalize` (admin
  ou `can_manage_orders`) fecha o pedido; antes disso ele está "a
  finalizar" (`finalized_at` vazio; filtro `situacao=a-finalizar`). Exige
  entrega terminada (entregue ou retirada), venda a prazo quitada e
  comprovante anexado em **qualquer** forma de pagamento — em dinheiro, a
  foto das notas serve (`Validations.ReceiptBeforeFinalize`). A forma de pagamento (dinheiro,
  Pix, cartão, transferência) é obrigatória na venda pela tela; no domínio,
  só na finalização — pedido antigo sem ela a recebe ali. Finalizado não
  perde comprovante, não troca a forma de pagamento nem volta à fila de
  entrega; o log é `:order_finalized`.
- **O cliente acompanha a entrega por um link, e o link é a chave.**
  Quando o pedido sai, `Changes.EnsureTrackingToken` cria o
  `tracking_token` (192 bits; reaberto, continua o mesmo) e
  `Changes.NotifySeller` avisa quem vendeu — toast em tempo real
  (`Web.UserChannel`) e push —, para ele mandar `/acompanhar/<token>` pelo
  compartilhar do celular (o pedido não guarda telefone). A página pública
  (sem login, `Referrer-Policy: no-referrer` por causa dos tiles) entra em
  `Web.TrackingChannel`. **A posição é sinal, não dado**: o GPS do
  entregador chega por `Web.DriverChannel`, `Core.Tracking` guarda só a
  última em memória (ETS, sem trajeto) e a repassa **só enquanto o pedido
  está a caminho**; entregue, cancelado ou reaberto, o link mostra o
  estágio e mais nada. O socket (`Web.UserSocket`, `/socket`) conecta a
  equipe pelo `socketToken` dos props compartilhados (só existe depois do
  segundo fator) e o cliente anônimo, que só entra em `tracking:*`.
  Navegador não manda GPS com a tela apagada: a tela do entregador pede
  para ficar aberta e segura a tela acesa (Wake Lock).
- **O painel é permissão, e cada seção dele também.** `can_view_dashboard`
  abre a home; `dashboard_sections` diz quais das nove seções (mapa, vendas,
  a prazo, horários, produtos, equipe, entrega, estoque, últimos pedidos)
  existem para a pessoa. A lista canônica é `Core.Accounts.Permissions` — seção nova entra
  ali e aparece no recurso, no controller e no formulário de permissões, sem
  migração. Quem não abre o painel tem a home nos pedidos
  (`RequireDashboard`), e **seção fechada não é escondida na tela: ela não
  vira prop** — o `DashboardController` monta os props percorrendo as seções
  liberadas, então não existe um `if` por bloco para alguém esquecer, e
  `?only=team` pedido à mão não acha o que calcular. Sem `can_view_dashboard`,
  `NormalizePermissions` esvazia a lista de seções: permissão pendurada é a
  que volta a valer sozinha.
- **Permissão é policy do Ash**, não `if` em controller. Os plugs
  (`RequireAuth`, `RequireAdmin`, `RequireStockManager`, `RequireCounter`,
  `RequireDriver`, `RequireDashboard`) só antecipam a negativa com uma
  mensagem decente.
- Chamadas internas que já passaram por uma ação autorizada usam
  `authorize?: false` explicitamente (é o caso da baixa de estoque feita pelo
  pedido, e das ações de TOTP durante o login, quando ainda não há ator).
- **Datas são do fuso da loja**, não UTC. Para "hoje", "ontem", intervalos:
  `Core.Clock`. O banco continua guardando UTC.
- **Login é por `nickname`, e não existe e-mail.** Nada de campo de e-mail,
  envio de mensagem ou "esqueci minha senha" por link: quem esquece a senha
  pede ao admin, que define uma nova em `/usuarios/:id/senha`. Se for
  preciso mexer no login, é o `identity_field` da strategy `password`.
- **Não existe login de longa duração.** Nada de "manter conectado": sem
  strategy `remember_me`, sem cookie fora a sessão. Toda visita começa uma
  sessão nova — um celular de balcão passa de mão em mão, e credencial de
  semanas é a mais fácil de esquecer aberta.
- **A exigência do 2FA é uma chave, não código apagado.**
  `config :h_stock, :totp_required` (via `Web.TotpSession.required?/0`) decide
  se o segundo fator é cobrado; desligada, ninguém é parado, mas segredo,
  códigos de recuperação e a tela de Segurança continuam de pé, e religar
  volta a cobrar o mesmo código. **Está ligada em todos os ambientes** —
  desligar é exceção pontual (`TOTP_REQUIRED=false mix phx.server`), não o
  padrão de desenvolvimento. O nome exibido no autenticador é
  `config :h_stock, :totp_issuer` (`TOTP_ISSUER`), não o nome do projeto.
- **Mexeu no login, teste o que ele impede.** O caminho da senha é fácil de
  acertar; o que quebra em silêncio é o atalho — token na sessão antes do
  segundo fator, código aceito duas vezes, cookie que reponha a sessão sozinho.
  `test/web/controllers/totp_controller_test.exs` existe para isso.
- **Notificação no celular é Web Push próprio, e é opcional.**
  `Core.Notifications.notify_user/2` manda para todos os aparelhos da pessoa
  (`PushSubscription`, um por `endpoint`, cada um só mexe nos seus) numa
  tarefa supervisionada: devolve `:ok` na hora e nunca derruba quem chamou;
  404/410 do serviço apaga o aparelho. A cifra (RFC 8291) e o VAPID (RFC 8292)
  estão em `Core.Notifications.WebPush`, só com `:crypto` e `Req` — nada de
  biblioteca de push. **Sem `VAPID_*` no ambiente é no-op**, e a tela de
  Segurança diz isso em vez de mostrar o switch; o aviso dentro do app não
  depende do push. O service worker (`priv/static/sw.js`) só mostra a
  notificação e abre a URL: nada de cache offline. No iPhone o push só existe
  com o site adicionado à Tela de Início (PWA, `manifest.webmanifest`).

## Regras da interface

- **Mobile primeiro.** Navegação na barra inferior, alvos de toque altos
  (`h-11`+), resumo/ação principal fixos ao alcance do polegar.
- **shadcn/ui em tudo** (`assets/js/components/ui/`). Precisa de um componente
  novo? Escreva no mesmo padrão (Radix + `cva` + `cn`), não traga outra lib.
- **Nada de widget nativo**: sem `window.confirm`/`alert`, `<dialog>`,
  `<details>` ou `<input type="date">` — o navegador desenha cada um do seu
  jeito, ignora o tema e muda de cara entre iOS e Android. O que existe no
  lugar: `AlertDialog` (confirmação destrutiva), `Dialog` (formulário em
  folha), `ui/collapsible.tsx` (abre/fecha) e `ui/calendar.tsx` (datas, com
  intervalo). Feedback é **toast do sonner** — as flash do Phoenix já viram
  toast sozinhas pelo `useFlashToasts`.
- **Tema é `data-theme` no `<html>`**, aplicado por um script inline antes do
  primeiro paint (root layout) e escolhido no `ThemeToggle` (claro/escuro/
  sistema, guardado em `localStorage.theme`). React lê e escreve pelo
  `useTheme` — nunca por contexto próprio, que chegaria tarde demais.
- **No escuro, nada de branco.** O texto para em 92% de luminosidade e o
  preenchimento mais claro (botão primário) em 52%; badge nenhum usa cor
  cheia — todos são fundo a 10% com o texto na cor. Mexeu na paleta escura,
  confira contraste: 3:1 para elemento de interface, 4,5:1 para texto.
- Tailwind v4 sem `tailwind.config.js`: os tokens vivem em `@theme` dentro de
  `assets/css/app.css`.
- **A paleta é neutra de propósito.** Cinza carrega a interface; cor só onde
  significa algo (`destructive` para o que apaga/cancela, `warning` para
  estoque baixo, `success` para entrada de estoque). Não introduza uma cor de
  marca nova sem motivo. Como `primary` é quase preto, link não se distingue
  por cor — use `underline underline-offset-4`.
- Números para o usuário passam por `assets/js/lib/format.ts` (`money`,
  `unitPrice`, `weight`). Preço por grama usa `unitPrice`, que mantém 4 casas —
  `money` arredondaria R$ 0,062 para R$ 0,06.
- **Campo de dinheiro é `MoneyInput`**, nunca um `Input` solto: a máscara
  entra pela direita (digitar "6200" vira "62,00") e devolve o valor canônico
  ("1234,56", sem separador de milhar) — que é o que `to_decimal/1` entende.
  **Sempre duas casas**, na entrada, em qualquer unidade: é o que se escreve
  num preço no Brasil. Exibir é outra história — `unitPrice` mostra as casas
  que o valor por grama tiver, porque lá elas existem de verdade.
- **Interruptor morto não vai para a tela.** No formulário de equipe as
  permissões só aparecem para o **funcionário**: administrador passa por cima
  de toda flag no servidor e entregador tem todas zeradas pelo domínio, então
  para esses dois a tela diz a regra em uma frase em vez de mostrar switches
  travados — que leem como defeito.
- **Gráficos são Recharts com os tokens `--chart-*`**, e seguem a mesma
  paleta neutra: cinza é a série principal, verde é lucro, âmbar é estoque a
  resolver, vermelho é venda perdida. Nada de eixo duplo, e todo gráfico traz
  a tabela dos números junto (`ChartTable`).

## O banco é SQLite (e isso restringe o Ash)

Um arquivo, `h_stock_dev.db`, na raiz. Não há servidor de banco: `mix
ash.setup` cria e migra. Em produção, `DATABASE_PATH` aponta para um volume
persistente.

O `AshSqlite` faz menos que o `AshPostgres`, e três buracos já custaram
código. Antes de escrever recurso novo, saiba deles:

- **Não existe agregado de relacionamento.** `sum`/`count` num bloco
  `aggregates` nem compilam (`can?({:aggregate, _})` é `false`). Use
  `Core.Calculations.Rollup`, que carrega o relacionamento e soma no Elixir.
  O preço é não dar para filtrar nem ordenar por eles no banco.
- **Não existe transação automática.** O Ash responde `false` para
  `can?(:transact)` com este data layer: uma ação que escreve em três tabelas
  vai gravando uma a uma, e um erro no meio deixa lixo. Ação de escrita
  múltipla **precisa** de `Core.Changes.InTransaction.wrap(changeset)`.
- **Não existe `SELECT ... FOR UPDATE`.** Quem serializa é o próprio SQLite:
  `default_transaction_mode: :immediate` faz o `BEGIN` já tomar o lock de
  escrita do banco inteiro. Não tente travar linha.

E uma armadilha de tipo: **SQLite não tem decimal**. Valor guardado faz
round-trip exato (o `ecto_sqlite3` grava `Decimal` como texto), mas conta
feita pelo banco vira `REAL` — `expr(remaining_grams * cost_per_gram)`
devolvia `7.1000000000000005` em vez de `7.10`. Aritmética de dinheiro vai
para `Core.Calculations.Arithmetic`, que faz a conta em `Decimal` no Elixir.
`expr(...)` continua certo para comparação e filtro; o que não pode é
produzir dinheiro.

`nickname` é `ci_string`. No SQLite quem garante isso no banco é
`collate: :nocase` **na coluna** (o índice único herda a colação) — está
escrito à mão na migration inicial, porque o gerador do AshSqlite não emite
`collate`.

Os testes rodam com `max_cases: 1`: SQLite tem um escritor só, e dois
sandboxes concorrentes se bloqueiam.

**Nunca apague `h_stock_dev.db` com a aplicação de pé.** O banco agora é um
arquivo, e um servidor que já o abriu continua segurando o inode antigo
depois do `rm` — enquanto o `-wal` e o `-shm` são recriados pelo *caminho*.
O resultado é um WAL órfão: as escritas novas parecem funcionar, o log mostra
`commit`, e na abertura seguinte o SQLite descarta tudo por não bater com o
arquivo principal. Foi assim que um `mix ash.setup` + seeds "bem-sucedido"
deixou o banco vazio e o login recusando senha certa. Pare o servidor antes
de recriar o banco. Com Postgres isso não existia.

## Log de auditoria (`Core.Audit`)

Toda ação que mexe em estoque ou em pedido grava uma linha em
`audit_entries` dizendo **quem fez e o quê**. A tela é `/auditoria`, só do
admin — e quem garante isso é a policy de `Core.Audit.Entry`, não o plug da
rota.

O log é uma tabela à parte do `StockMovement` de propósito. A movimentação é
um **livro-razão**: existe para o saldo bater, e por isso só enxerga o que
mexe em gramas. Alteração de preço, cadastro de produto, cancelamento de
venda e despacho de entrega não passam por ela. A tela do administrador lê só
o log, que é completo por construção — juntar duas fontes faria a completude
depender de alguém lembrar de consultar as duas.

**Ação nova que mexe em estoque ou pedido precisa escrever no log.** Os
pontos de registro já existentes:

- `Core.Inventory.Changes.ApplyStockChange` — o funil das quatro ações de
  estoque; escreve dentro do mesmo `record/5` que grava a movimentação.
- `Core.Inventory.Changes.SetInitialStock` — o saldo inicial do cadastro, que
  não passa pelo funil acima.
- `Core.Inventory.Changes.LogProductChange` — cadastro e alteração de produto
  (só o que de fato mudou vira linha).
- `Core.Inventory.Changes.LogProductPayment` — pagamento lançado para um
  produto.
- `Core.Orders.Changes.LogOrderEvent` — venda, cancelamento, despacho,
  saída, entrega, reabertura, quitação de venda a prazo e edição (esta só
  quando algo de fato mudou, com o retrato do pedido antes e depois).
- `Core.Orders.Changes.LogReceipt` — comprovante de pagamento anexado ou
  removido, com o valor quando é parcela.

Três coisas a respeitar ao mexer nisso:

- **A linha é imutável e auto-suficiente.** Não há ação de update nem de
  destroy no recurso. Nome de quem agiu, rótulo do produto/pedido e a frase
  ficam **congelados** na linha: pessoa desativada e produto renomeado não
  reescrevem o passado.
- **`Core.Audit.record/4` levanta.** Log que falha derruba a ação inteira, e
  a transação desfaz o resto. Mudança de estoque sem registro é o que ele
  existe para tornar impossível.
- **A change do log vai por último** na lista do recurso — os hooks rodam na
  ordem em que são registrados, e a frase descreve o registro depois da ação.
  A exceção é `Product.create`, onde o log do cadastro vem antes do
  `SetInitialStock` para a linha do produto anteceder a do saldo inicial.

Ação nova na lista exige três lugares: a constraint `one_of` de
`Core.Audit.Entry.action`, o `AuditAction` em `assets/js/types.ts` e o mapa
`LOOK` em `assets/js/pages/Audit/Index.tsx`.

## Fluxo de trabalho

- Página nova = rota + `render_inertia/2,3` no controller + arquivo em
  `assets/js/pages/`. Props via `assign_prop/3`.
- **Prop caro não vai no carregamento inicial.** `fn -> ... end` só adia a
  execução (continua saindo em toda resposta); o que fica de fora é
  `inertia_optional(fn -> ... end)`, buscado quando a tela pede — no painel,
  cada categoria tem o seu, e o React pede com `WhenVisible` (categoria
  fechada não monta o `WhenVisible`, então não gera consulta). Tela que troca
  de recorte com props opcionais navega com `preserveState: false`, senão os
  blocos não remontam e mostram o recorte anterior.
- **Lista longa é paginada no recurso**, não com `limit` no controller: as
  actions `Core.Orders.Order.read` e `StockMovement.for_product` declaram
  `pagination offset?: true, required?: false` — a tela passa `page:` e quem
  precisa varrer tudo (painel, relatório) continua lendo sem pedir página. Na
  tela, `assets/js/components/Pagination.tsx`.
- **Os filtros da lista de pedidos moram na URL**, em português, e o
  `OrderController.index/2` os devolve como `filters` já entendidos (valor
  desconhecido vira `nil`, nunca erro). Filtro novo entra em três lugares:
  `filters/2` e a função de query no controller, e `OrderFilters.tsx` (folha
  e chip). "Quem vendeu" só vale para quem tem `can_manage_orders` — para os
  outros a policy já limita a lista aos próprios pedidos.
- **`OrderItem.list_price_per_gram` é o preço de venda do dia**, congelado
  na linha ao entrar no pedido. É contra ele que o painel mede o que se
  deixou de faturar abaixo do preço; linhas de antes da faixa não têm e
  ficam fora da conta.
- Props chegam ao React em camelCase (`camelize_props: true`), mesmo escritos
  em snake_case no Elixir. Structs do domínio passam por `Web.Serializers`.
  Os erros de validação também chegam camelizados (`customerName`): leia-os
  por `fieldErrors(form.errors)` (`assets/js/lib/errors.ts`), que devolve as
  chaves em snake_case, nunca direto de `useForm().errors`.
- Props compartilhados (`user`, `csrfToken`, `flash`) vêm do
  `Web.Plugs.SetCurrentUser` — não os repita nos controllers.
- **Os seeds criam só o administrador em produção**; em desenvolvimento criam
  também a loja de exemplo (`Core.Demo`: funcionário, entregador e catálogo). A
  diferença é `Mix.env() == :dev` — dentro do release não existe `Mix`, então
  produção não depende de ninguém lembrar de uma variável. As vendas de
  exemplo são `mix demo.orders`, que usa o mesmo `Core.Demo` e se recusa a
  rodar em produção.
- Mudou recurso Ash? `mix ash.codegen <nome>`. Migration escrita à mão, nunca.
- **Variável de ambiente nova se lê em `config/runtime.exs`**, nunca em
  `config/config.exs`: este último é lido em tempo de compilação, e numa
  imagem Docker o valor de produção nunca chegaria nele. O deploy (release
  em container, Caddy na frente, banco num volume) está no README.
- **Cada loja é uma instância, não um inquilino.** Lojas de outras regiões
  rodam no mesmo servidor como projetos separados do compose
  (`.env.prod.<loja>`, container `h_stock_<loja>`, volume próprio), com
  banco, segredos, domínio e admin próprios; o domínio não tem `store_id` e
  não deve ganhar um sem decisão explícita. O Caddy repassa **pelo nome do
  container**, nunca por `app` (que resolve para qualquer loja na rede
  compartilhada). Ver "Mais de uma loja" no README.
- `mix precommit` e `npm --prefix assets run check` antes de encerrar.

## Project guidelines

- Use `mix precommit` alias when you are done with all changes and fix any pending issues
- Use the already included and available `:req` (`Req`) library for HTTP requests, **avoid** `:httpoison`, `:tesla`, and `:httpc`. Req is included by default and is the preferred HTTP client for Phoenix apps

### Phoenix v1.8 guidelines

- Anytime you run into errors with no `current_scope` assign:
  - You failed to follow the Authenticated Routes guidelines, or you failed to pass `current_scope` to `<Layouts.app>`
  - **Always** fix the `current_scope` error by moving your routes to the proper `live_session` and ensure you pass `current_scope` as needed
- If you override the default input classes (`<.input class="myclass px-2 py-1 rounded-lg">)`) class with your own values, no default classes are inherited, so your
custom classes must fully style the input

### JS and CSS guidelines

- **Use Tailwind CSS classes and custom CSS rules** to create polished, responsive, and visually stunning interfaces.
- Tailwindcss v4 **no longer needs a tailwind.config.js** and uses a new import syntax in `app.css`:

      @import "tailwindcss" source(none);
      @source "../css";
      @source "../js";
      @source "../../lib/my_app_web";

- **Always use and maintain this import syntax** in the app.css file for projects generated with `phx.new`
- **Never** use `@apply` when writing raw css
- **Always** manually write your own tailwind-based components instead of using daisyUI for a unique, world-class design
- Out of the box **only the app.js and app.css bundles are supported**
  - You cannot reference an external vendor'd script `src` or link `href` in the layouts
  - You must import the vendor deps into app.js and app.css to use them
  - **Never write inline <script>custom js</script> tags within templates**

### UI/UX & design guidelines

- **Produce world-class UI designs** with a focus on usability, aesthetics, and modern design principles
- Implement **subtle micro-interactions** (e.g., button hover effects, and smooth transitions)
- Ensure **clean typography, spacing, and layout balance** for a refined, premium look
- Focus on **delightful details** like hover effects, loading states, and smooth page transitions


<!-- usage-rules-start -->

<!-- phoenix:elixir-start -->
## Elixir guidelines

- Elixir lists **do not support index based access via the access syntax**

  **Never do this (invalid)**:

      i = 0
      mylist = ["blue", "green"]
      mylist[i]

  Instead, **always** use `Enum.at`, pattern matching, or `List` for index based list access, ie:

      i = 0
      mylist = ["blue", "green"]
      Enum.at(mylist, i)

- Elixir variables are immutable, but can be rebound, so for block expressions like `if`, `case`, `cond`, etc
  you *must* bind the result of the expression to a variable if you want to use it and you CANNOT rebind the result inside the expression, ie:

      # INVALID: we are rebinding inside the `if` and the result never gets assigned
      if connected?(socket) do
        socket = assign(socket, :val, val)
      end

      # VALID: we rebind the result of the `if` to a new variable
      socket =
        if connected?(socket) do
          assign(socket, :val, val)
        end

- **Never** nest multiple modules in the same file as it can cause cyclic dependencies and compilation errors
- **Never** use map access syntax (`changeset[:field]`) on structs as they do not implement the Access behaviour by default. For regular structs, you **must** access the fields directly, such as `my_struct.field` or use higher level APIs that are available on the struct if they exist, `Ecto.Changeset.get_field/2` for changesets
- Elixir's standard library has everything necessary for date and time manipulation. Familiarize yourself with the common `Time`, `Date`, `DateTime`, and `Calendar` interfaces by accessing their documentation as necessary. **Never** install additional dependencies unless asked or for date/time parsing (which you can use the `date_time_parser` package)
- Don't use `String.to_atom/1` on user input (memory leak risk)
- Predicate function names should not start with `is_` and should end in a question mark. Names like `is_thing` should be reserved for guards
- Elixir's builtin OTP primitives like `DynamicSupervisor` and `Registry`, require names in the child spec, such as `{DynamicSupervisor, name: MyApp.MyDynamicSup}`, then you can use `DynamicSupervisor.start_child(MyApp.MyDynamicSup, child_spec)`
- Use `Task.async_stream(collection, callback, options)` for concurrent enumeration with back-pressure. The majority of times you will want to pass `timeout: :infinity` as option

## Mix guidelines

- Read the docs and options before using tasks (by using `mix help task_name`)
- To debug test failures, run tests in a specific file with `mix test test/my_test.exs` or run all previously failed tests with `mix test --failed`
- `mix deps.clean --all` is **almost never needed**. **Avoid** using it unless you have good reason

## Test guidelines

- **Always use `start_supervised!/1`** to start processes in tests as it guarantees cleanup between tests
- **Avoid** `Process.sleep/1` and `Process.alive?/1` in tests
  - Instead of sleeping to wait for a process to finish, **always** use `Process.monitor/1` and assert on the DOWN message:

      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

   - Instead of sleeping to synchronize before the next call, **always** use `_ = :sys.get_state/1` to ensure the process has handled prior messages
<!-- phoenix:elixir-end -->

<!-- phoenix:phoenix-start -->
## Phoenix guidelines

- Remember Phoenix router `scope` blocks include an optional alias which is prefixed for all routes within the scope. **Always** be mindful of this when creating routes within a scope to avoid duplicate module prefixes.

- You **never** need to create your own `alias` for route definitions! The `scope` provides the alias, ie:

      scope "/admin", AppWeb.Admin do
        pipe_through :browser

        live "/users", UserLive, :index
      end

  the UserLive route would point to the `AppWeb.Admin.UserLive` module

- `Phoenix.View` no longer is needed or included with Phoenix, don't use it
<!-- phoenix:phoenix-end -->


<!-- phoenix:html-start -->
## Phoenix HTML guidelines

- Phoenix templates **always** use `~H` or .html.heex files (known as HEEx), **never** use `~E`
- **Always** use the imported `Phoenix.Component.form/1` and `Phoenix.Component.inputs_for/1` function to build forms. **Never** use `Phoenix.HTML.form_for` or `Phoenix.HTML.inputs_for` as they are outdated
- When building forms **always** use the already imported `Phoenix.Component.to_form/2` (`assign(socket, form: to_form(...))` and `<.form for={@form} id="msg-form">`), then access those forms in the template via `@form[:field]`
- **Always** add unique DOM IDs to key elements (like forms, buttons, etc) when writing templates, these IDs can later be used in tests (`<.form for={@form} id="product-form">`)
- For "app wide" template imports, you can import/alias into the `my_app_web.ex`'s `html_helpers` block, so they will be available to all LiveViews, LiveComponent's, and all modules that do `use MyAppWeb, :html` (replace "my_app" by the actual app name)

- Elixir supports `if/else` but **does NOT support `if/else if` or `if/elsif`**. **Never use `else if` or `elseif` in Elixir**, **always** use `cond` or `case` for multiple conditionals.

  **Never do this (invalid)**:

      <%= if condition do %>
        ...
      <% else if other_condition %>
        ...
      <% end %>

  Instead **always** do this:

      <%= cond do %>
        <% condition -> %>
          ...
        <% condition2 -> %>
          ...
        <% true -> %>
          ...
      <% end %>

- HEEx require special tag annotation if you want to insert literal curly's like `{` or `}`. If you want to show a textual code snippet on the page in a `<pre>` or `<code>` block you *must* annotate the parent tag with `phx-no-curly-interpolation`:

      <code phx-no-curly-interpolation>
        let obj = {key: "val"}
      </code>

  Within `phx-no-curly-interpolation` annotated tags, you can use `{` and `}` without escaping them, and dynamic Elixir expressions can still be used with `<%= ... %>` syntax

- HEEx class attrs support lists, but you must **always** use list `[...]` syntax. You can use the class list syntax to conditionally add classes, **always do this for multiple class values**:

      <a class={[
        "px-2 text-white",
        @some_flag && "py-5",
        if(@other_condition, do: "border-red-500", else: "border-blue-100"),
        ...
      ]}>Text</a>

  and **always** wrap `if`'s inside `{...}` expressions with parens, like done above (`if(@other_condition, do: "...", else: "...")`)

  and **never** do this, since it's invalid (note the missing `[` and `]`):

      <a class={
        "px-2 text-white",
        @some_flag && "py-5"
      }> ...
      => Raises compile syntax error on invalid HEEx attr syntax

- **Never** use `<% Enum.each %>` or non-for comprehensions for generating template content, instead **always** use `<%= for item <- @collection do %>`
- HEEx HTML comments use `<%!-- comment --%>`. **Always** use the HEEx HTML comment syntax for template comments (`<%!-- comment --%>`)
- HEEx allows interpolation via `{...}` and `<%= ... %>`, but the `<%= %>` **only** works within tag bodies. **Always** use the `{...}` syntax for interpolation within tag attributes, and for interpolation of values within tag bodies. **Always** interpolate block constructs (if, cond, case, for) within tag bodies using `<%= ... %>`.

  **Always** do this:

      <div id={@id}>
        {@my_assign}
        <%= if @some_block_condition do %>
          {@another_assign}
        <% end %>
      </div>

  and **Never** do this – the program will terminate with a syntax error:

      <%!-- THIS IS INVALID NEVER EVER DO THIS --%>
      <div id="<%= @invalid_interpolation %>">
        {if @invalid_block_construct do}
        {end}
      </div>
<!-- phoenix:html-end -->

<!-- phoenix:liveview-start -->
## Phoenix LiveView guidelines

- **Never** use the deprecated `live_redirect` and `live_patch` functions, instead **always** use the `<.link navigate={href}>` and  `<.link patch={href}>` in templates, and `push_navigate` and `push_patch` functions LiveViews
- **Avoid LiveComponent's** unless you have a strong, specific need for them
- LiveViews should be named like `AppWeb.WeatherLive`, with a `Live` suffix. When you go to add LiveView routes to the router, the default `:browser` scope is **already aliased** with the `AppWeb` module, so you can just do `live "/weather", WeatherLive`

### LiveView streams

- **Always** use LiveView streams for collections for assigning regular lists to avoid memory ballooning and runtime termination with the following operations:
  - basic append of N items - `stream(socket, :messages, [new_msg])`
  - resetting stream with new items - `stream(socket, :messages, [new_msg], reset: true)` (e.g. for filtering items)
  - prepend to stream - `stream(socket, :messages, [new_msg], at: -1)`
  - deleting items - `stream_delete(socket, :messages, msg)`

- When using the `stream/3` interfaces in the LiveView, the LiveView template must 1) always set `phx-update="stream"` on the parent element, with a DOM id on the parent element like `id="messages"` and 2) consume the `@streams.stream_name` collection and use the id as the DOM id for each child. For a call like `stream(socket, :messages, [new_msg])` in the LiveView, the template would be:

      <div id="messages" phx-update="stream">
        <div :for={{id, msg} <- @streams.messages} id={id}>
          {msg.text}
        </div>
      </div>

- LiveView streams are *not* enumerable, so you cannot use `Enum.filter/2` or `Enum.reject/2` on them. Instead, if you want to filter, prune, or refresh a list of items on the UI, you **must refetch the data and re-stream the entire stream collection, passing reset: true**:

      def handle_event("filter", %{"filter" => filter}, socket) do
        # re-fetch the messages based on the filter
        messages = list_messages(filter)

        {:noreply,
         socket
         |> assign(:messages_empty?, messages == [])
         # reset the stream with the new messages
         |> stream(:messages, messages, reset: true)}
      end

- LiveView streams *do not support counting or empty states*. If you need to display a count, you must track it using a separate assign. For empty states, you can use Tailwind classes:

      <div id="tasks" phx-update="stream">
        <div class="hidden only:block">No tasks yet</div>
        <div :for={{id, task} <- @streams.tasks} id={id}>
          {task.name}
        </div>
      </div>

  The above only works if the empty state is the only HTML block alongside the stream for-comprehension.

- When updating an assign that should change content inside any streamed item(s), you MUST re-stream the items
  along with the updated assign:

      def handle_event("edit_message", %{"message_id" => message_id}, socket) do
        message = Chat.get_message!(message_id)
        edit_form = to_form(Chat.change_message(message, %{content: message.content}))

        # re-insert message so @editing_message_id toggle logic takes effect for that stream item
        {:noreply,
         socket
         |> stream_insert(:messages, message)
         |> assign(:editing_message_id, String.to_integer(message_id))
         |> assign(:edit_form, edit_form)}
      end

  And in the template:

      <div id="messages" phx-update="stream">
        <div :for={{id, message} <- @streams.messages} id={id} class="flex group">
          {message.username}
          <%= if @editing_message_id == message.id do %>
            <%!-- Edit mode --%>
            <.form for={@edit_form} id="edit-form-#{message.id}" phx-submit="save_edit">
              ...
            </.form>
          <% end %>
        </div>
      </div>

- **Never** use the deprecated `phx-update="append"` or `phx-update="prepend"` for collections

### LiveView JavaScript interop

- Remember anytime you use `phx-hook="MyHook"` and that JS hook manages its own DOM, you **must** also set the `phx-update="ignore"` attribute
- **Always** provide an unique DOM id alongside `phx-hook` otherwise a compiler error will be raised

LiveView hooks come in two flavors, 1) colocated js hooks for "inline" scripts defined inside HEEx,
and 2) external `phx-hook` annotations where JavaScript object literals are defined and passed to the `LiveSocket` constructor.

#### Inline colocated js hooks

**Never** write raw embedded `<script>` tags in heex as they are incompatible with LiveView.
Instead, **always use a colocated js hook script tag (`:type={Phoenix.LiveView.ColocatedHook}`)
when writing scripts inside the template**:

    <input type="text" name="user[phone_number]" id="user-phone-number" phx-hook=".PhoneNumber" />
    <script :type={Phoenix.LiveView.ColocatedHook} name=".PhoneNumber">
      export default {
        mounted() {
          this.el.addEventListener("input", e => {
            let match = this.el.value.replace(/\D/g, "").match(/^(\d{3})(\d{3})(\d{4})$/)
            if(match) {
              this.el.value = `${match[1]}-${match[2]}-${match[3]}`
            }
          })
        }
      }
    </script>

- colocated hooks are automatically integrated into the app.js bundle
- colocated hooks names **MUST ALWAYS** start with a `.` prefix, i.e. `.PhoneNumber`

#### External phx-hook

External JS hooks (`<div id="myhook" phx-hook="MyHook">`) must be placed in `assets/js/` and passed to the
LiveSocket constructor:

    const MyHook = {
      mounted() { ... }
    }
    let liveSocket = new LiveSocket("/live", Socket, {
      hooks: { MyHook }
    });

#### Pushing events between client and server

Use LiveView's `push_event/3` when you need to push events/data to the client for a phx-hook to handle.
**Always** return or rebind the socket on `push_event/3` when pushing events:

    # re-bind socket so we maintain event state to be pushed
    socket = push_event(socket, "my_event", %{...})

    # or return the modified socket directly:
    def handle_event("some_event", _, socket) do
      {:noreply, push_event(socket, "my_event", %{...})}
    end

Pushed events can then be picked up in a JS hook with `this.handleEvent`:

    mounted() {
      this.handleEvent("my_event", data => console.log("from server:", data));
    }

Clients can also push an event to the server and receive a reply with `this.pushEvent`:

    mounted() {
      this.el.addEventListener("click", e => {
        this.pushEvent("my_event", { one: 1 }, reply => console.log("got reply from server:", reply));
      })
    }

Where the server handled it via:

    def handle_event("my_event", %{"one" => 1}, socket) do
      {:reply, %{two: 2}, socket}
    end

### LiveView tests

- `Phoenix.LiveViewTest` module and `LazyHTML` (included) for making your assertions
- Form tests are driven by `Phoenix.LiveViewTest`'s `render_submit/2` and `render_change/2` functions
- Come up with a step-by-step test plan that splits major test cases into small, isolated files. You may start with simpler tests that verify content exists, gradually add interaction tests
- **Always reference the key element IDs you added in the LiveView templates in your tests** for `Phoenix.LiveViewTest` functions like `element/2`, `has_element/2`, selectors, etc
- **Never** tests again raw HTML, **always** use `element/2`, `has_element/2`, and similar: `assert has_element?(view, "#my-form")`
- Instead of relying on testing text content, which can change, favor testing for the presence of key elements
- Focus on testing outcomes rather than implementation details
- Be aware that `Phoenix.Component` functions like `<.form>` might produce different HTML than expected. Test against the output HTML structure, not your mental model of what you expect it to be
- When facing test failures with element selectors, add debug statements to print the actual HTML, but use `LazyHTML` selectors to limit the output, ie:

      html = render(view)
      document = LazyHTML.from_fragment(html)
      matches = LazyHTML.filter(document, "your-complex-selector")
      IO.inspect(matches, label: "Matches")
