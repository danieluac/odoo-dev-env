# Ambiente Odoo em Docker

Ambiente de desenvolvimento Odoo completo (Odoo + PostgreSQL) gerido
inteiramente por `make`. **Não precisas de saber Docker**: subir o ambiente,
fazer backups, restaurar bases de dados, criar módulos, migrar de versão —
tudo é um único `make <comando>`.

Toda a configuração vive num único ficheiro, o **`.env`** (criado
automaticamente na primeira utilização). Aí ficam a versão do Odoo, as
portas, as credenciais e o resto.

**O mesmo setup serve o Odoo 16.0, 17.0, 18.0, 19.0 e 20.0.** A versão é
escolhida no primeiro `make up` e fica gravada no `.env`; cada versão corre
num ambiente isolado.

---

## 1. Requisitos (uma única vez)

| Ferramenta | Onde obter |
|---|---|
| Docker (Desktop no Windows/macOS, Engine no Linux) com Compose v2 | https://docs.docker.com/get-docker/ |
| `make` | nem sempre vem instalado — ver abaixo |
| `git` | https://git-scm.com |

> No Windows, trabalha sempre dentro do WSL2 (Ubuntu). O Docker Desktop
> integra-se com o WSL2 automaticamente.

### Instalar o `make`

Confirma primeiro se já o tens: `make --version`. Se não:

| Sistema | Comando |
|---|---|
| Ubuntu / Debian (e WSL2 no Windows) | `sudo apt update && sudo apt install -y make` |
| Fedora / RHEL / Rocky | `sudo dnf install -y make` |
| Arch / Manjaro | `sudo pacman -S make` |
| macOS | `xcode-select --install` (instala as Command Line Tools, que incluem o `make`) — ou `brew install make` |
| Windows | abre o terminal do **WSL2 (Ubuntu)** e usa a linha do Ubuntu acima; não uses um `make` nativo do Windows |

Depois de instalar, `make --version` deve mostrar "GNU Make 4.x" (ou 3.81 no
macOS com as Command Line Tools — também serve).

## 2. Começar

```bash
git clone https://github.com/danieluac/odoo-dev-env.git odoo-dev
cd odoo-dev
make up                        # pergunta a versão do Odoo (16.0 … 20.0)
```

Se já sabes a versão, evita a pergunta: `make up ODOO_VERSION=18.0`.

Na primeira execução o `make up`:

1. cria o `.env` a partir do `.env.example` e grava lá a versão escolhida
   (podes editá-lo depois);
2. descarrega a **imagem base pré-construída** dessa versão (publicada a
   cada release do setup) e acrescenta-lhe as dependências dos teus repos de
   módulos — segundos, não minutos; se a imagem não estiver acessível,
   constrói tudo localmente a partir da imagem oficial (ver §3);
3. sobe o PostgreSQL e o Odoo;
4. inicializa a base de dados com os módulos base — **sem dados de
   demonstração**, salvo se puseres `ODOO_DEMO=1` no `.env`; e já em modo
   **Enterprise** se os addons Enterprise estiverem presentes (ver §7).

No fim aparece o endereço: **http://localhost:8069** — login `admin` / `admin`.

Para ver todos os comandos disponíveis:

```bash
make          # ou: make help
```

Se quiseres ajustar o `.env` **antes** do primeiro arranque (porta, versão do
PostgreSQL, credenciais…): `make init ODOO_VERSION=18.0` cria-o sem subir
nada; editas; depois `make up`.

## 3. Versões do Odoo

O `Makefile`, o `docker-compose.yml` e o `Dockerfile` são os mesmos para
todas as versões; o que muda é decidido pela versão em uso (`ODOO_VERSION`
no `.env`). As versões suportadas e os valores por omissão de cada uma:

| `ODOO_VERSION` | Imagem oficial `odoo:<v>` assenta em | Python | `POSTGRES_VERSION` por omissão | Estado da versão do Odoo |
|---|---|---|---|---|
| `16.0` | Debian 11 (bullseye) | 3.9 | 15 | fim de vida; imagem oficial sem actualizações desde set. 2025 |
| `17.0` | Ubuntu 22.04 (jammy) | 3.10 | 15 | fim de vida; imagem oficial sem actualizações desde set. 2026 |
| `18.0` | Ubuntu 24.04 (noble) | 3.12 | 16 | mantida |
| `19.0` | Ubuntu 24.04 (noble) | 3.12 | 17 | mantida |
| `20.0` | Ubuntu 24.04 (noble) | 3.12 | 17 | mantida (versão mais recente) |

Com `POSTGRES_VERSION` vazio no `.env` (o default), é usada a versão mínima
exigida pela versão do Odoo escolhida; preenche-a só se precisares de outra,
e nunca depois de já teres dados nesse ambiente. A imagem usada é
`pgvector/pgvector:pg<v>` (PostgreSQL oficial + extensão `vector`, útil para
funcionalidades de IA).

O build da imagem termina sempre com uma **verificação de importação**
(Odoo, `cryptography`/`pyOpenSSL`/`urllib3`, `psycopg2`, `lxml`, `pandas`,
`pyodbc`, `debugpy`…): se alguma dependência tiver ficado inconsistente, o
`make up` pára no build com o erro legível, em vez de o servidor falhar a
arrancar mais tarde. A última linha do build mostra `OK: Odoo <versão> |
Python <versão>`.

### Imagem base pré-construída

A parte pesada da imagem (imagem oficial do Odoo, toolchain, dependências do
`requirements.txt`, ajustes por versão) é construída pelo GitHub Actions a
cada release do setup e publicada no GitHub Container Registry, uma por
versão do Odoo:

```
ghcr.io/danieluac/odoo-dev-env:18.0          ← última release, para o Odoo 18
ghcr.io/danieluac/odoo-dev-env:18.0-v1.0.0   ← release concreta do setup
```

O `make up` descarrega a imagem base da tua versão (e actualiza-a quando há
uma nova release), e constrói por cima apenas a camada com as dependências
dos teus repos de módulos. Se a imagem não estiver acessível — sem rede,
registo bloqueado, pacote privado — avisa e **constrói tudo localmente** a
partir da imagem oficial, exactamente como antes; nada deixa de funcionar,
só demora mais. As imagens são publicadas para `linux/amd64` e
`linux/arm64` (Apple Silicon incluído).

No `.env`, `BASE_IMAGE` controla isto: vazio usa a imagem publicada; `local`
constrói sempre localmente e nunca consulta o registo; outro valor aponta
para outra imagem ou registo (por exemplo um registo interno da empresa).
`DEBIAN_SNAPSHOT` só tem efeito no build local.

### Notas por versão

**16.0** — A imagem oficial assenta em Debian 11, cujo suporte terminou em
Agosto de 2026, e os seus pacotes já não estão nos repositórios correntes do
Debian. O `Dockerfile` trata disso sozinho: ao detectar Debian 11, fixa as
fontes `apt` num snapshot datado do arquivo histórico do Debian
(`snapshot.debian.org`). Não precisas de configurar nada; conta apenas com
um primeiro build um pouco mais lento, porque esse serviço limita o débito.
Se quiseres outra data de snapshot, define `DEBIAN_SNAPSHOT` no `.env`. As
dependências Python do Odoo 16 que ficaram incompatíveis com bibliotecas
recentes (`pyOpenSSL`, `urllib3`) são também fixadas automaticamente.

**17.0** — Imagem baseada em Ubuntu 22.04. A Odoo deixou de a actualizar em
Setembro de 2026 (fim de vida da versão); continua a funcionar normalmente.

**18.0, 19.0, 20.0** — Imagens baseadas em Ubuntu 24.04, mantidas pela Odoo.
Nada de especial a configurar.

### Mudar de versão no mesmo clone

Altera `ODOO_VERSION` no `.env` e corre `make up`: é criado um ambiente
**novo e isolado** (containers, volumes, bases de dados e filestore
próprios) para essa versão, sem tocar no anterior. Voltar atrás é repor o
valor e correr `make up` outra vez. Para ter duas versões a correr **ao
mesmo tempo**, usa dois clones (§8).

## 4. Portas

| Variável (`.env`) | Por omissão | Para quê |
|---|---|---|
| `ODOO_PORT` | `8069` | Interface web do Odoo → http://localhost:`ODOO_PORT`. É a única porta publicada no arranque normal (`make up`). |
| `ODOO_DEBUG_PORT` | `5678` | Depurador Python (debugpy). Só é publicada pelo `make debug`; o `make up` não a abre. |
| `POSTGRES_PORT` | vazio | Acesso ao PostgreSQL a partir do host (DBeaver, pgAdmin, `psql` local…). Vazio = **não publicado** — o Odoo fala com a base de dados pela rede interna do Docker, e tu usas `make psql`. Define p.ex. `POSTGRES_PORT=5432` para publicar; depois `make up`. |

Dentro da rede Docker o PostgreSQL está sempre na porta 5432; essas portas
só dizem respeito ao que fica acessível na tua máquina. Se tiveres mais do
que um ambiente a correr (§8), cada um precisa dos seus valores.

**Só na máquina, ou na rede toda.** `BIND_ADDRESS` decide em que endereço
essas portas ficam publicadas:

| `BIND_ADDRESS` | Quem chega ao Odoo e ao Postgres |
|---|---|
| `127.0.0.1` (por omissão num `.env` novo) | Só a própria máquina: o browser, um reverse proxy ou um túnel (ngrok…) nela |
| `0.0.0.0` (o comportamento antigo, num `.env` sem a variável) | Qualquer computador da rede, p.ex. para testar no telemóvel |

Em Linux as portas publicadas pelo Docker passam por cima da firewall
(`ufw`), por isso `127.0.0.1` é a forma fiável de não as expor. Vale para
todas as portas: Odoo, debugpy, PostgreSQL e, em produção, o websocket.

## 5. Backups

```bash
make backup                          # BD activa, COM filestore (anexos/imagens)
make backup FILESTORE=0              # só a base de dados, sem filestore
make backup DB=outra_bd              # backup de outra BD
make backup-list                     # lista os backups existentes
```

Os backups ficam em `backups/` (configurável via `BACKUP_DIR` no `.env`) com
o nome `<bd>_<data>_<hora>.zip`, no **formato zip padrão do Odoo**
(`dump.sql` + `manifest.json` + `filestore/`). Por isso também podem ser
restaurados pela interface web do Odoo (gestor de bases de dados), e os
backups feitos pela interface web do Odoo (ou vindos de um servidor de
produção) podem ser restaurados aqui.

## 6. Restaurar uma base de dados

```bash
make restore FILE=backups/producao.zip            # cria/substitui a BD "producao"
make restore FILE=backups/producao.zip DB=teste   # restaura com outro nome
make restore FILE=dump.sql DB=minha_bd            # também aceita .sql e .dump
```

O que acontece automaticamente:

- a BD é (re)criada e o `dump.sql` é importado em **streaming** (dumps de
  produção com muitos GB nunca passam por ficheiros temporários);
- o **filestore** é reposto, se existir no zip;
- a BD é **neutralizada** para desenvolvimento — crons e servidores de
  email ficam desligados, para o ambiente não enviar emails reais nem
  correr tarefas agendadas de produção (`NEUTRALIZE=0` evita);
- a BD restaurada passa a ser a **BD activa** (o `.env` é actualizado).

> Se o backup vier de um código/versão diferente, alinha o schema com:
> `make update MODULE=all`. Se vier de **outra versão major** do Odoo, ver §9.

## 7. Dia-a-dia

```bash
make up          # sobe (ou actualiza) o ambiente
make down        # pára tudo — os dados persistem
make restart     # reinicia o servidor Odoo (aplica mudanças do .env)
make status      # versão, projecto, BD activa, portas, estado dos containers
make logs        # logs do Odoo em directo (Ctrl-C para sair)
make logs-db     # logs do PostgreSQL
```

### Bases de dados

```bash
make db-list             # lista as BDs deste ambiente
make db-use DB=teste     # muda a BD activa (sem restaurar nada)
make db-drop DB=teste    # apaga uma BD + filestore (pede confirmação)
make psql                # terminal SQL na BD activa
make neutralize DB=x     # desliga crons/email numa BD (cópias de produção)
```

### Módulos custom

Para criar um módulo novo do zero:

```bash
make scaffold MODULE=minha_app
```

Cria a estrutura completa em `addons/minha_app/` (`__manifest__.py`,
`models/`, `views/`, `security/`, `README.md`), com o manifesto já
preenchido com o **autor**, o **website** e os **contribuidores** definidos
no `.env`:

```ini
MODULE_AUTHOR=A Minha Empresa
MODULE_WEBSITE=https://www.example.com
MODULE_CONTRIBUTORS=Ana Silva, Rui Costa
```

A versão do manifesto segue a versão do ambiente (ex.: `18.0.1.0.0`). Para
criar o módulo noutra pasta de addons (ver a secção seguinte), usa
`IN=<pasta>`, por exemplo `make scaffold MODULE=x IN=repos/repo-a/addons`.

Módulos existentes: coloca-os numa pasta de addons e:

```bash
make install MODULE=meu_modulo     # instala (aceita vários: a,b,c)
make update MODULE=meu_modulo      # actualiza após mudares o código
make shell                         # consola python do Odoo (odoo shell)
```

Com `ODOO_DEV=reload,qweb,xml` (o default do `.env`), o servidor reinicia
sozinho quando um `.py` muda — na maioria dos casos nem precisas do
`make restart`.

### Actualização automática de módulos

O auto-reload só recarrega código Python. Vistas, dados XML/CSV, traduções,
campos novos ou alterações ao manifesto só entram na base de dados com um
`make update`. Para não teres de o correr a cada gravação, indica no `.env`
os módulos em que estás a trabalhar:

```ini
AUTO_UPDATE=minha_app,outra_app
```

A partir do `make up` (ou `make restart`) seguinte, um observador dentro do
container vigia as pastas desses módulos, onde quer que estejam
(`addons/`, `repos/` ou `ADDONS_PATHS`), e a cada alteração corre
`odoo -u <módulos>` sobre a base de dados activa, num processo à parte. O
servidor apanha a alteração no pedido seguinte; basta actualizar a página.
Várias gravações seguidas dão origem a uma única actualização, e o resultado
(tempo, ou o erro, se a actualização falhar) aparece em `make logs` com o
prefixo `[auto-update]`. O `make status` mostra se está a correr.

Para um módulo pontual, sem mexer no `.env`:

```bash
make watch MODULE=minha_app      # em primeiro plano; Ctrl-C para parar
make watch-stop                  # pára o observador em segundo plano
```

Ficheiros temporários de editores, `__pycache__`, `.git` e `node_modules`
são ignorados. Uma actualização demora o mesmo que um `make update` (alguns
segundos num módulo pequeno), por isso lista só os módulos em que estás
mesmo a mexer.

### Módulos de outros repositórios

Os teus módulos vivem normalmente nos seus próprios repositórios git, com a
estrutura de pastas que tiverem. Há duas formas de os usar sem alterar
nenhum ficheiro deste setup — assim o `git pull` do setup nunca conflitua
com nada teu:

**1. A pasta `repos/` (sem configuração).** É ignorada pelo git deste setup.
Clona lá os repositórios de módulos, com qualquer estrutura interna:

```
repos/
├── repo-a/             ← git clone de um repositório de módulos
│   └── addons/                 (pasta com módulos)
└── repo-b/             ← git clone de outro repositório
    └── src/modulos/            (pasta com módulos — qualquer estrutura serve)
```

O `make up` (ou `make restart`) descobre automaticamente todas as pastas que
contêm módulos (pastas com `__manifest__.py` lá dentro) e põe-nas no
`addons_path`. Abre o setup como raiz do editor: o VS Code (e o PyCharm) detecta cada
repositório dentro de `repos/` e mostra-os todos no painel *Source Control*
(configuração incluída em `.vscode/settings.json`).

**2. `ADDONS_PATHS` no `.env` (pastas fora do setup).** Para pastas de addons
noutro sítio do disco, lista-as separadas por vírgula (absolutas, `~/…` ou
relativas à raiz do setup), pela ordem de prioridade que o Odoo deve usar:

```ini
ADDONS_PATHS=../repo-a/addons,~/projectos/repo-b/src/modulos
```

Cada pasta é montada no container em `/mnt/addons/<nome-da-pasta>`. Se a
pasta não existir, o `make up` pára com um erro claro em vez de arrancar
sem os módulos.

Em ambos os casos o `addons_path` final fica, por esta ordem: Enterprise (se
definido), `addons/`, pastas em `repos/` (ordem alfabética), `ADDONS_PATHS`
(ordem do `.env`). O `make status` lista as pastas em uso e o mapeamento
host → container. O `make install`, `make update`, `make migrate-module` e o
debug funcionam em todas elas.

**Dependências Python dos módulos.** Se um repositório de módulos tiver um
`requirements.txt` (na raiz do repo ou junto dos módulos), as suas
dependências são instaladas **na imagem**: o `make up` junta todos os
`requirements.txt` que encontra em `addons/`, `repos/` e nas pastas de
`ADDONS_PATHS` (e nas pastas-mãe destas até à raiz do repo git) no ficheiro
gerado `config/requirements.addons.txt`, e o build instala-o numa camada
própria. Sempre que um desses ficheiros muda, o `make up` seguinte
reconstrói só essa camada. O `make status` lista os ficheiros encontrados.
Pacotes só declarados em `external_dependencies` do manifesto não são
instalados automaticamente — acrescenta-os a um `requirements.txt` do repo.

A instalação é tolerante a `requirements.txt` imperfeitos (por exemplo
feitos com `pip freeze` no Python do sistema, que trazem pacotes como
`apturl` ou `python-apt` que não existem no PyPI): esses pacotes de sistema
são retirados à partida (ficam como `# ignorado:` no ficheiro gerado;
acrescenta outros em `ADDONS_REQUIREMENTS_IGNORE` no `.env`) e, se mesmo
assim a resolução conjunta falhar, o build instala linha a linha, salta o
que não resolver e lista no fim o que ficou de fora. A verificação de
importação no fim do build continua a garantir que o Odoo arranca. Ainda
assim, o ideal é cada repo listar só as dependências reais dos módulos.

### Bibliotecas Python: `make lib-add`, `make lib-rm`, `make lib-ls`

Em vez de editares `requirements.txt` à mão e esperares pelo build, o `make`
faz as duas coisas de uma vez:

```bash
make lib-add PKG=requests                     # biblioteca geral do ambiente
make lib-add PKG=xlrd==2.0.1,pyyaml MODULE=minha_app # no requirements.txt do módulo
make lib-rm PKG=xlrd                          # retira de onde estiver e desinstala
make lib-rm PKG=xlrd MODULE=minha_app         # só desse módulo
make lib-ls                                   # tudo, com o que está instalado
make lib-ls MODULE=minha_app                  # só um módulo
```

Onde cada comando actua:

| | sem `MODULE`/`IN` | `MODULE=<nome>` | `IN=<pasta>` |
|---|---|---|---|
| `lib-add` | `addons/requirements.txt` (bibliotecas gerais) | `requirements.txt` do módulo | `requirements.txt` dessa pasta |
| `lib-rm` | de **todos** os `requirements.txt` que a listem | só do módulo | só dessa pasta |
| `lib-ls` | todos | só o módulo | só essa pasta |

- `lib-add` escreve o pacote no `requirements.txt` de destino (criado se não
  existir; se o pacote já lá estiver com outra versão, a linha é
  substituída), regenera `config/requirements.addons.txt` e, se o ambiente
  estiver a correr, instala-o já no container e reinicia o servidor. O
  `make up` seguinte grava-o na imagem, por isso fica para sempre e para
  quem clonar o repo.
- `lib-rm` faz o inverso. Só desinstala do ambiente se mais nenhum
  `requirements.txt` pedir o pacote e se ele não fizer parte da imagem base.
- `lib-ls` mostra cada `requirements.txt` encontrado e, com o ambiente a
  correr, a versão instalada de cada pacote ou que ainda falta um `make up`.

O módulo é procurado em todas as pastas de addons (`addons/`, `repos/`,
`ADDONS_PATHS`); `IN=<pasta>` serve para o `requirements.txt` de uma pasta
qualquer, por exemplo a raiz de um repo em `repos/`. Vários pacotes
separam-se por vírgula; especificações com `>` ou `<` precisam de aspas:
`make lib-add "PKG=pkg>=1.2"`.

### Depuração (VS Code e PyCharm)

```bash
make debug      # sobe o Odoo sob debugpy, à escuta em ODOO_DEBUG_PORT (5678)
```

O servidor fica à espera que um editor se ligue pelo protocolo do
`debugpy` (Debug Adapter Protocol). Em modo debug o auto-reload fica
desligado; `make up` volta ao modo normal. Para depurar o próprio arranque
do servidor, activa `ODOO_WAIT=1` no `.env`.

**VS Code**: `F5` com a configuração **"Odoo"**. O ficheiro
`.vscode/launch.json` é gerado pelo `make up`/`make conf` com um
mapeamento por pasta de addons (`addons/`, `repos/` e `ADDONS_PATHS`), por
isso os breakpoints funcionam em todos os módulos.

**PyCharm** (2026.1 ou mais recente): usa a configuração de execução
**"Attach to DAP"**, que liga o PyCharm a um `debugpy` já a correr, como o
do `make debug`. Os valores a preencher dependem das tuas pastas de addons,
por isso o `make` mostra-os:

```bash
make pycharm
```

Imprime o passo a passo: *Run → Edit Configurations → + → Attach to DAP*,
*Remote address* `localhost:5678`, e a lista de *Path Mappings* (pasta local
→ pasta no container), uma por pasta de addons. Depois é *Debug* com a
configuração "Odoo". Se marcares *Store as project file*, fica guardada em
`.idea/runConfigurations` (pasta ignorada pelo git) e não precisas de a
repetir. O PyCharm detecta sozinho os repositórios clonados em `repos/`
(*Settings → Version Control → Directory Mappings*).

Em versões do PyCharm anteriores à 2026.1 não há forma de ligar ao
`debugpy`: o ambiente serve na mesma para editar, instalar e actualizar
módulos, ver logs e usar a actualização automática, mas a depuração passo a
passo só está disponível no VS Code.

### Odoo Enterprise (opcional)

Se tiveres os addons Enterprise **da mesma versão** no disco, há duas formas
de os usar:

- clonar o repositório `enterprise` para `repos/` (detectado sozinho, como
  qualquer outro repo de módulos), ou
- apontar o `.env` para a pasta, se estiver noutro sítio:

```ini
ENTERPRISE_DIR=../enterprise-18.0
```

Em qualquer dos casos o ambiente passa a correr **em modo Enterprise**: o
`make up` detecta o módulo `web_enterprise` e as bases de dados novas são
criadas já com ele instalado (interface Enterprise e módulos Enterprise
disponíveis). O `make status` mostra a edição detectada. Para uma base de
dados criada antes em modo Community: `make install MODULE=web_enterprise`.

Sem addons Enterprise em lado nenhum = modo Community.

### Dados de demonstração

As bases de dados novas são criadas **sem dados de demonstração**. Para as
criar com demo (útil para experimentar módulos), põe no `.env`:

```ini
ODOO_DEMO=1
```

A opção aplica-se às bases de dados criadas pelo `make up` e aos módulos
instalados com `make install`; não altera uma base de dados já existente nem
as restauradas de backup. Para mudar de ideias numa BD já criada, o mais
simples é criar outra: `make db-use DB=nova` seguido de `make up`.

### Personalizar o `odoo.conf`

O `config/odoo.conf` é gerado a partir do `.env` em cada `make up` e
`make restart`, por isso não vale a pena editá-lo. Para fixar uma opção à
mão, ou usar uma que o `.env` não cobre (servidor de email, limites, número
de workers…), usa o **`config/odoo.local.conf`**:

```ini
[options]
workers = 4
smtp_server = smtp.exemplo.com
smtp_port = 587
```

- É criado pelo `make` uma vez, com exemplos comentados, e **nunca mais é
  alterado nem apagado** (a pasta `config/` não vai para o git).
- Cada opção que lá escreves **substitui** a gerada com o mesmo nome; as que
  não existem no gerado são acrescentadas. No `odoo.conf` final as opções
  substituídas ficam comentadas, para se ver de onde veio cada valor.
- Depois de o alterares: `make restart`. O `make status` indica se há
  opções tuas em uso.

Funciona igual em desenvolvimento e em produção, e é o sítio certo para
segredos do servidor (password do SMTP, por exemplo), que assim não passam
pelo git.

## 8. Vários ambientes em simultâneo

Cada ambiente é um **projecto Docker** chamado `odoo-<versão>[-<INSTANCE>]`,
com containers, volumes e bases de dados próprios. Para ter dois a correr ao
mesmo tempo (dois clientes, ou duas versões), usa **dois clones** (duas
pastas), cada um com o seu `.env`:

| | Clone A (`.env`) | Clone B (`.env`) |
|---|---|---|
| Porta HTTP | `ODOO_PORT=8069` | `ODOO_PORT=8070` — tem de ser diferente |
| Mesma versão do Odoo? | `INSTANCE=cliente-a` | `INSTANCE=cliente-b` — obrigatório quando a versão é igual |
| Versões diferentes? | `ODOO_VERSION=16.0` | `ODOO_VERSION=18.0` — aqui o `INSTANCE` é opcional |
| Depurar os dois ao mesmo tempo? | `ODOO_DEBUG_PORT=5678` | `ODOO_DEBUG_PORT=5679` |
| PostgreSQL publicado nos dois? | `POSTGRES_PORT=5432` | `POSTGRES_PORT=5433` |

O `INSTANCE` dá a cada clone o seu próprio projecto Docker; o `make up`
confirma que o projecto pertence à pasta actual antes de avançar e, se não
pertencer, diz o que definir. `make status` mostra o projecto e a pasta a
que pertence. Os dados são isolados por projecto: o backup/restore de um
ambiente nunca toca no outro. A imagem final também é por projecto
(`odoo-custom:<versão>[-<INSTANCE>]`): cada clone leva as bibliotecas Python
dos seus próprios repositórios de módulos, sem interferir com o outro. Só a
imagem base, igual para todos, é partilhada.

### Rede partilhada e o mesmo PostgreSQL para dois ambientes

Por omissão cada ambiente vive na sua rede Docker, isolado. Com
`DOCKER_NETWORK` no `.env`, o ambiente liga-se também a uma **rede
partilhada** (o `make` cria-a na primeira vez), onde cada container tem um
nome único:

| Container | Nome na rede partilhada |
|---|---|
| Odoo | `odoo-<versão>[-<INSTANCE>]`, ex.: `odoo-18-0-cliente-a` |
| PostgreSQL | `odoo-<versão>[-<INSTANCE>]-db`, ex.: `odoo-18-0-cliente-a-db` |

Assim, outros containers na mesma rede chegam ao Odoo pelo nome, por
exemplo um reverse proxy (nginx, traefik, caddy), e um ambiente pode usar o
**PostgreSQL de outro**, em vez de ter o seu:

| | Ambiente A (tem o Postgres) | Ambiente B (usa o de A) |
|---|---|---|
| Rede | `DOCKER_NETWORK=odoo-net` | `DOCKER_NETWORK=odoo-net` |
| Postgres | `DB_HOST=` (vazio: próprio) | `DB_HOST=odoo-18-0-cliente-a-db` |
| Credenciais | `POSTGRES_USER` / `POSTGRES_PASSWORD` | as mesmas de A |
| Versão do Postgres | `POSTGRES_VERSION` | a mesma de A |
| Base de dados | `ODOO_DB=cliente_a` | `ODOO_DB=cliente_b` — tem de ser outra |

O `make status` de A mostra o nome exacto a pôr em `DB_HOST`. B não tem
container de PostgreSQL; o `make psql`, `backup`, `restore`, `db-list` e os
outros comandos de bases de dados funcionam na mesma, através de um cliente
PostgreSQL da mesma versão que o `make` arranca só para isso. A versão do
Postgres tem de servir às duas versões do Odoo (p.ex. 16 para um Odoo 16 e
um 18).

`DB_HOST` também serve para um PostgreSQL noutra máquina (o nome ou IP dela,
com `DB_PORT`) ou instalado na própria máquina fora do Docker
(`DB_HOST=host.docker.internal`).

> **Cuidados com o Postgres partilhado**
> - O `make destroy` de A apaga as BDs de B também; o de B só apaga o
>   filestore e os containers de B.
> - O `make db-list` de B mostra todas as BDs do servidor, incluindo as de A.
> - O `make migrate` não está disponível em B: cada passo restaura a BD com
>   o mesmo nome no ambiente da versão seguinte, o que no mesmo servidor
>   apagaria a original. Migra num clone com Postgres próprio e depois faz
>   `make backup` lá e `make restore` aqui.

## 9. Migrar de versão (ex.: 16 → 17 → 18)

O que o Odoo permite e o que não permite:

| O quê | É possível? | Como |
|---|---|---|
| Migrar a **base de dados** (Community) | Sim, uma versão de cada vez | `make migrate` (OpenUpgrade, da OCA) |
| Migrar a **base de dados** com módulos Enterprise | Sim, só via Odoo | `make migrate-odoo` (serviço oficial, requer contrato Enterprise) |
| Migrar o **código dos módulos custom** | Em parte — a parte mecânica | `make migrate-module` (odoo-module-migrator, da OCA) + revisão manual |
| Voltar atrás (downgrade) | Não | usa o backup que o `make migrate` deixa antes de cada passo |

O Odoo Community não migra bases de dados entre versões sozinho — o
OpenUpgrade é a solução open-source da comunidade e funciona passo a passo
(16→17→18); o `make migrate` encadeia os passos por ti.

### 9.1 Migrar o código dos módulos custom (fazer PRIMEIRO)

```bash
make migrate-module MODULE=minha_app TO=18.0          # da versão do .env para a 18.0
make migrate-module MODULE=minha_app FROM=16.0 TO=17.0
```

Corre o `odoo-module-migrator` sobre o módulo **no lugar**, em qualquer das
pastas de addons (`addons/`, `repos/` ou `ADDONS_PATHS`) — faz commit antes. Trata do que é mecânico: versão no manifesto, ficheiros
renomeados e substituições conhecidas de cada versão. O que fica para ti está
no log em `migrations/` e no diff — tipicamente:

- **17.0**: `attrs="..."` e `states="..."` nas vistas passam a expressões
  (`invisible="state != 'draft'"`); `name_get()` → `_compute_display_name`
- **18.0**: `<tree>` → `<list>` nas vistas; vários métodos e assets renomeados
- JavaScript/Owl: quase sempre à mão

Testa cada módulo migrado na versão de destino antes de migrar a BD (num
clone com `ODOO_VERSION` da versão de destino: `make up` →
`make install MODULE=minha_app`).

### 9.2 Migrar a base de dados

```bash
make migrate DB=prod TO=17.0             # da versão do .env (ex.: 16.0) para a 17.0
make migrate DB=prod TO=18.0             # encadeia: 16.0 → 17.0 → 18.0
make migrate DB=prod TO=18.0 SWITCH=1    # …e no fim muda o .env e sobe o ambiente 18.0
```

Para cada passo, o `make migrate`:

1. faz um backup da BD na versão actual (`backups/prod_antes-de-17.0.zip` —
   o teu ponto de retorno);
2. obtém o OpenUpgrade dessa versão (`migrations/openupgrade-17.0/`);
3. restaura a BD no ambiente isolado da versão seguinte;
4. corre `odoo -u all` com os scripts de migração (log em `migrations/`).

A BD original na versão antiga **fica intacta** — a migrada vive no ambiente
da versão nova. Sem `SWITCH=1`, no fim dizes tu quando mudar:
`ODOO_VERSION=17.0` e `ODOO_DB=prod` no `.env` → `make up`.

> **Requisitos e limites**
> - Os módulos custom instalados na BD **têm de existir já migrados** numa
>   pasta de addons para a versão de destino — senão o `-u all` falha (ou
>   deixa-os de fora). Alternativa: desinstalá-los antes de migrar.
> - O OpenUpgrade só cobre módulos Community (e nem todos os da OCA). Não
>   migra módulos Enterprise — para esses só o serviço oficial.
> - Funciona a partir da 14.0 (quando o OpenUpgrade passou a scripts sobre o
>   Odoo oficial).
> - Migração é trabalho sério: faz sempre um ensaio numa cópia, verifica os
>   dados na versão nova e só depois migra a BD real.

### 9.3 Serviço oficial da Odoo (Enterprise)

```bash
make migrate-odoo DB=prod TO=17.0                 # ensaio (MODE=test)
make migrate-odoo DB=prod TO=17.0 MODE=production
```

Corre o script oficial de `upgrade.odoo.com` dentro do container: a BD é
enviada à Odoo, migrada nos servidores deles e devolvida para o mesmo
PostgreSQL. Requer subscrição Enterprise válida; segue as mensagens do
script. Para usar a BD devolvida na versão nova: `make backup DB=<nome
devolvido>` e depois, no ambiente da versão nova, `make restore FILE=…`.

### 9.4 Scripts de migração nos teus módulos

Quando um módulo muda de forma incompatível (campo renomeado, modelo
fundido, dados a converter), o sítio certo para a conversão é um **script de
migração** dentro do próprio módulo, que o Odoo corre sozinho no `make
update` quando a versão do manifesto sobe:

```
minha_app/
└── migrations/
    └── 18.0.1.1.0/          ← a versão nova do manifesto
        ├── pre-renomear.py  ← antes de carregar o módulo
        └── post-dados.py    ← depois
```

Dentro desses scripts tens à disposição os **utilitários oficiais de
migração da Odoo** ([odoo/upgrade-util](https://github.com/odoo/upgrade-util)),
que a imagem já traz instalados em todas as versões — os mesmos que a Odoo
usa no seu serviço de upgrade:

```python
from odoo.upgrade import util

def migrate(cr, version):
    util.rename_field(cr, "res.partner", "old_name", "new_name")
    util.remove_view(cr, "minha_app.vista_antiga")
```

Documentação: [como escrever scripts de migração](https://www.odoo.com/documentation/master/developer/reference/upgrades/upgrade_scripts.html)
e a [referência dos utilitários](https://www.odoo.com/documentation/master/developer/reference/upgrades/upgrade_utils.html).
Os scripts correm também durante o `make migrate` (OpenUpgrade) e no serviço
oficial, por isso o mesmo código serve para os três caminhos.

## 10. Variáveis do `.env`

| Variável | Por omissão | Descrição |
|---|---|---|
| `ODOO_VERSION` | vazio → perguntada no 1º `make up` | Versão do Odoo (`16.0` … `20.0`); cada versão = ambiente isolado |
| `POSTGRES_VERSION` | vazio → a mínima da versão do Odoo (§3) | Versão do PostgreSQL (só o número major). Não mudar depois de já teres dados nesse ambiente |
| `ODOO_PORT` | `8069` | Porta HTTP → http://localhost:`porta` |
| `ODOO_DEBUG_PORT` | `5678` | Porta do debugpy (publicada só pelo `make debug`) |
| `POSTGRES_PORT` | vazio | Porta do PostgreSQL no host (vazio = não publicado) |
| `BIND_ADDRESS` | `127.0.0.1` (sem a variável: `0.0.0.0`) | Endereço onde as portas ficam publicadas: só a máquina ou toda a rede (§4) |
| `INSTANCE` | vazio | Identificador do ambiente; obrigatório para dois clones da mesma versão (§8) |
| `ENVIRONMENT` | `dev` | `prod` = modo de produção (§12) |
| `ODOO_WORKERS` | vazio → 2 × CPUs + 1 | Produção: número de processos do Odoo (§12) |
| `ODOO_GEVENT_PORT` | `8072` | Produção: porta do websocket, para o reverse proxy (§12) |
| `DOCKER_NETWORK` | vazio | Rede Docker partilhada com outros ambientes ou containers (§8) |
| `DB_HOST` / `DB_PORT` | vazio / `5432` | PostgreSQL de outro sítio em vez de um próprio (§8) |
| `ODOO_PROXY_MODE` | `1` | Confiar nos cabeçalhos `X-Forwarded-*` de um proxy ou túnel HTTPS; em produção sempre ligado |
| `ODOO_DB` | `odoo` | BD activa (actualizada pelo `make restore`/`db-use`) |
| `POSTGRES_USER` / `POSTGRES_PASSWORD` | `odoo`/`odoo` | Credenciais do PostgreSQL |
| `ADMIN_PASSWD` | `admin` | Master password do gestor de BDs do Odoo |
| `ODOO_LOG` | `info` | Nível de log (`debug`, `info`, `warn`, `error`) |
| `ODOO_DEV` | `reload,qweb,xml` | Modos dev do Odoo (`none` desactiva) |
| `ODOO_DEMO` | `0` | `1` = BDs novas e `make install` com dados de demonstração (§7) |
| `AUTO_UPDATE` | vazio | Módulos (separados por vírgula) actualizados automaticamente a cada alteração nos seus ficheiros (§7) |
| `ODOO_DEBUG` / `ODOO_WAIT` | — | Debug permanente / esperar que o editor (VS Code ou PyCharm) se ligue antes de arrancar |
| `ENTERPRISE_DIR` | vazio | Caminho dos addons Enterprise fora do setup (em `repos/` são detectados sozinhos); com Enterprise presente as BDs novas nascem em modo Enterprise (§7) |
| `ADDONS_PATHS` | vazio | Pastas de addons fora do setup, separadas por vírgula (§7); alternativa sem configuração: pasta `repos/` |
| `ADDONS_REQUIREMENTS_IGNORE` | vazio | Pacotes a não instalar dos `requirements.txt` dos repos de módulos (§7) |
| `BACKUP_DIR` | `./backups` | Pasta dos backups |
| `MODULE_AUTHOR` / `MODULE_WEBSITE` / `MODULE_CONTRIBUTORS` | genéricos | Identidade usada no manifesto do `make scaffold` |
| `PG_TUNING` | `1` | PostgreSQL afinado para desenvolvimento (restores rápidos; nunca em produção) |
| `BASE_IMAGE` | vazio | Imagem base do build: vazio = a publicada no GHCR para a versão (com fallback para build local); `local` = construir sempre localmente; ou outra imagem/registo (§3) |
| `DEBIAN_SNAPSHOT` | `20260901T000000Z` | Só Odoo 16 e só no build local: data do snapshot Debian (§3) |

O `.env` nunca é regenerado — é teu. A precedência é simples: **tudo vem do
`.env`**; os únicos "parâmetros" de linha de comando são os argumentos por
operação (`DB=`, `FILE=`, `MODULE=`, `FILESTORE=`, `NEUTRALIZE=`, `TO=`…) e
o `ODOO_VERSION=` do primeiro arranque, que é gravado no `.env`. As opções do
`odoo.conf` que queiras fixar à mão vão para `config/odoo.local.conf` (§7).

## 11. Perguntas frequentes

**"port is already allocated" ao subir** — outra aplicação (ou outro
ambiente deste setup) usa a porta. Muda `ODOO_PORT` (ou `POSTGRES_PORT` /
`ODOO_DEBUG_PORT`, conforme o caso) no `.env` e corre `make up`.

**"o Docker não está a correr"** — abre o Docker Desktop (Windows/macOS)
ou `sudo systemctl start docker` (Linux).

**Esqueci-me dos comandos** — `make` (sem argumentos) mostra sempre a ajuda.

**Quero começar do zero** — `make destroy` apaga containers, volumes e
todas as BDs **deste ambiente** (pede confirmação; outros ambientes e a
pasta `backups/` não são tocados).

**Restaurei uma BD e o Odoo dá erros de módulos** — o backup vem de outro
código: `make update MODULE=all`. Se vem de outra versão major: §9.

**O `make up` avisa que a imagem base não está acessível** — não conseguiu
chegar ao GitHub Container Registry (sem rede, proxy, pacote privado) e
passou ao build local, que funciona na mesma mas demora mais. Para não
voltar a tentar o registo, `BASE_IMAGE=local` no `.env`. Para voltar a usar
a imagem publicada, deixa `BASE_IMAGE` vazio.

**O primeiro build do Odoo 16 é lento ou falha a descarregar pacotes** —
isto só acontece no build local (sem a imagem base publicada):
os pacotes vêm do arquivo histórico do Debian, que limita o débito. Repete o
`make up` (as camadas já construídas ficam em cache); se persistir,
experimenta outra data em `DEBIAN_SNAPSHOT` no `.env`.

**Quero ligar o DBeaver/pgAdmin à base de dados** — define `POSTGRES_PORT`
no `.env` (§4) e corre `make up`; liga a `localhost:<porta>` com as
credenciais `POSTGRES_USER`/`POSTGRES_PASSWORD`.

## 12. Segurança e produção

Por omissão o setup está pensado para **desenvolvimento**: credenciais
fracas, tuning do PostgreSQL sem durabilidade em crash (`PG_TUNING=1`),
gestor de bases de dados visível (`list_db = True`) e um só processo. Se o
ambiente ficar acessível fora da tua máquina, mantém `BIND_ADDRESS=127.0.0.1`
(§4), muda as credenciais e não publiques `POSTGRES_PORT`.

### Modo de produção

Para correr um servidor de produção com o mesmo setup, no `.env`:

```ini
ENVIRONMENT=prod
ADMIN_PASSWD=<password forte>
POSTGRES_PASSWORD=<password forte>
PG_TUNING=0
BIND_ADDRESS=127.0.0.1
```

O que muda:

| | Desenvolvimento | Produção |
|---|---|---|
| Processos | 1 (`workers = 0`) | `ODOO_WORKERS` (vazio = 2 × CPUs + 1) |
| Websocket (chat, notificações) | na porta do Odoo | porta à parte, `ODOO_GEVENT_PORT` (8072) |
| Gestor de bases de dados | visível | escondido (`list_db = False`) |
| Limites por pedido | largos (1 h) | 10 min de CPU, 20 min no total, ~2,5 GB de memória |
| Modo dev, `make debug`, `make watch`, `AUTO_UPDATE` | sim | não |
| `make restore` | neutraliza crons e email | **não** neutraliza (`NEUTRALIZE=1` força) |
| Substituir ou apagar dados (`restore` sobre uma BD existente, `db-drop`, `destroy`) | confirma com `y` | pede o nome por extenso |
| Logs do Odoo | sem limite | com rotação (5 × 50 MB) |

O `make` recusa arrancar em produção com as passwords de fábrica, com
`PG_TUNING=1` ou com `ODOO_DEMO=1`, e avisa se as portas estiverem expostas
na rede (`BIND_ADDRESS=0.0.0.0`).

**Reverse proxy com HTTPS.** Em produção o Odoo deve ficar atrás de um
reverse proxy (nginx, caddy, traefik) que trata do HTTPS e encaminha:

- `/websocket` → `127.0.0.1:ODOO_GEVENT_PORT` (8072)
- tudo o resto → `127.0.0.1:ODOO_PORT` (8069)

Se o proxy correr ele próprio num container, liga-o à rede partilhada
(`DOCKER_NETWORK`, §8) e aponta para `odoo-<versão>[-<INSTANCE>]:8069` e
`:8072`, sem passar pela máquina. O `proxy_mode` fica sempre ligado em
produção, para o Odoo usar os cabeçalhos `X-Forwarded-*` do proxy.

Valores que o `.env` não cobre (servidor de email, limites diferentes,
workers fixos) vão para `config/odoo.local.conf` (§7). Faz backups regulares
(`make backup`, por exemplo num cron da máquina) para fora do servidor.

## 13. Contribuir

Sugestões, correcções e novas funcionalidades são bem-vindas. Lê o
[`CONTRIBUTING.md`](CONTRIBUTING.md): explica os princípios do projecto
(tudo vem do `.env`, `make` como única interface, um só código para todas
as versões), o fluxo de pull requests contra `main` e a validação mínima
antes de submeter. Para reportar um problema, abre um issue com a saída
completa do comando, o `.env` sem credenciais e a saída de `make status`.

As alterações de cada versão do setup estão no [`CHANGELOG.md`](CHANGELOG.md).
Cada versão do setup tem a sua release no GitHub, com a tag `v<versão>`
(ex.: `v1.0.0`), que publica as imagens base de todas as versões do Odoo.

## 14. Licença

Distribuído sob a licença **MIT** — ver [`LICENSE`](LICENSE). Podes usar,
alterar e redistribuir livremente, mantendo o aviso de copyright. O Odoo e os
seus módulos têm as suas próprias licenças (LGPL-3 para o Community; os
addons Enterprise exigem contrato com a Odoo S.A.), independentes desta.
