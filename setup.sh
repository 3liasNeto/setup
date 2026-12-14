#!/usr/bin/env bash
# =============================================================================
#  setup.sh — configura o Mac do zero depois de formatar
#
#  Uso:
#    ./setup.sh                  pergunta o que instalar e roda
#    ./setup.sh --simular        mostra o que faria, sem instalar nem alterar nada
#    ./setup.sh --sim            não pergunta nada: usa suas últimas escolhas (ou o recomendado)
#    ./setup.sh --etapa apps     roda só uma etapa (pode repetir ou separar por vírgula)
#    ./setup.sh --listar         lista as etapas e os apps do catálogo
#    ./setup.sh --verbose        mostra a saída completa dos comandos
#
#  Pode rodar de novo quantas vezes quiser: o que já existe é pulado.
#  Configurações: config.sh  |  Apps: apps.list  |  Escolhas salvas: escolhas.list
# =============================================================================
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=config.sh
source "$DIR/config.sh"
# shellcheck source=lib.sh
source "$DIR/lib.sh"

CATALOG="$DIR/apps.list"
CHOICES="$DIR/escolhas.list"

# Etapas, na ordem em que rodam. As duas últimas precisam de você no teclado.
STEP_IDS=(base apps shell linguagens git macos contas dotfiles)
STEP_TITLES=(
  "Base: Command Line Tools, Rosetta e Homebrew"
  "Apps e ferramentas (apps.list)"
  "Terminal: Oh My Zsh, plugins e .zshrc"
  "Linguagens: Node ${NODE_MAJOR}.x e Go ${GO_VERSION} (asdf)"
  "Git e chave SSH"
  "Preferências do macOS (teclado, Finder, Dock, capturas de tela)"
  "Logins: GitHub e Azure"
  "Dotfiles (chezmoi)"
)
STEP_ON=(1 1 1 1 1 1 1 1)

AUTO=0; DRY=0; VERBOSE=0; LIST=0; ONLY=""
while (($# > 0)); do
  case "$1" in
    --sim|-y)   AUTO=1 ;;
    --simular)  DRY=1 ;;
    --verbose)  VERBOSE=1 ;;
    --listar)   LIST=1 ;;
    --etapa)    [[ -n "${2:-}" ]] || die "--etapa precisa de um nome: ${STEP_IDS[*]}"
                ONLY="$ONLY,$2"; shift ;;
    -h|--help)  sed -n '3,14p' "$0" | sed 's/^# \{0,2\}//'; exit 0 ;;
    *)          die "Opção desconhecida: $1 (use --help)" ;;
  esac
  shift
done
[[ -t 0 ]] || AUTO=1   # sem teclado para responder: vale o padrão

FAILED=()        # o que precisa de atenção no final
MANUAL=()        # passos manuais que sobraram
STEP_RESULT=()   # resultado de cada etapa
SUDO_PID=""
LOG=/dev/null

step() { echo -e "\n\033[1;34m==> $*\033[0m"; }
info() { echo "  $*"; }
fail() { FAILED+=("$1"); bad "  $1"; }

# ---------- Rodar comandos ---------------------------------------------------
# run: comando que conversa com você (senha, navegador). Saída aparece na tela.
run() {
  if ((DRY)); then info "(simulação) $*"; return 0; fi
  "$@"
}

# run_quiet: comando demorado. Mostra só uma linha; a saída vai para o log e,
# se falhar, as últimas linhas aparecem na tela.
run_quiet() { # $1 = rótulo, resto = comando
  local label="$1" out rc pid t0 frames='|/-\' i=0
  shift
  if ((DRY)); then info "(simulação) $label"; return 0; fi
  out=$(mktemp)
  printf '\n--- %s\n$ %s\n' "$label" "$*" >> "$LOG"
  if ((VERBOSE)) || [[ ! -t 1 ]]; then
    info "$label..."
    "$@" 2>&1 | tee "$out"
    rc=${PIPESTATUS[0]}
  elif [[ "${AO_VIVO:-0}" == 1 ]]; then
    # Em primeiro plano e sem animação: o comando pode pedir a senha do Mac
    echo -e "  \033[1m$label\033[0m"
    "$@" 2>&1 | tee "$out" | sed 's/^/      /'
    rc=${PIPESTATUS[0]}
  else
    t0=$SECONDS
    "$@" > "$out" 2>&1 < /dev/null &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
      printf '\r  %s %s (%ss) ' "${frames:i++%4:1}" "$label" "$((SECONDS - t0))"
      sleep 0.2
    done
    wait "$pid"; rc=$?
    printf '\r\033[K'
  fi
  cat "$out" >> "$LOG"
  if ((rc == 0)); then
    ok "  $label"
  else
    bad "  $label (falhou)"
    [[ "${AO_VIVO:-0}" == 1 ]] || tail -n 6 "$out" | sed 's/^/      /'
  fi
  LAST_OUT=$(cat "$out"); rm -f "$out"
  return "$rc"
}
LAST_OUT=""

# Baixa um script de instalação e só roda se o download veio inteiro.
run_remote_script() { # $1 = rótulo, $2 = URL, $3 = shell, resto = argumentos
  local label="$1" url="$2" sh="$3" tmp rc
  shift 3
  if ((DRY)); then info "(simulação) $label"; return 0; fi
  tmp=$(mktemp)
  if ! curl -fsSL --retry 3 --max-time 120 -o "$tmp" "$url" || [[ ! -s "$tmp" ]]; then
    rm -f "$tmp"; bad "  $label: não consegui baixar $url"; return 1
  fi
  run_quiet "$label" "$sh" "$tmp" "$@"; rc=$?
  rm -f "$tmp"
  return "$rc"
}

append_once() { # $1 = arquivo, $2 = marcador, $3 = conteúdo. Adiciona só uma vez.
  grep -q "# >>> $2" "$1" 2>/dev/null && return 0
  if ((DRY)); then info "(simulação) adicionaria o bloco '$2' em ~${1#"$HOME"}"; return 0; fi
  mkdir -p "$(dirname "$1")"
  printf "\n# >>> %s\n%s\n# <<< %s\n" "$2" "$3" "$2" >> "$1"
}

have() { command -v "$1" &>/dev/null; }

cleanup() {
  [[ -n "$SUDO_PID" ]] && kill "$SUDO_PID" 2>/dev/null
  return 0
}
trap cleanup EXIT
trap 'echo; warn "Interrompido. Pode rodar ./setup.sh de novo: ele continua de onde parou."; exit 130' INT

# ---------- Catálogo de apps (apps.list) -------------------------------------
A_GROUP=(); A_TYPE=(); A_NAME=(); A_DESC=(); A_ON=(); A_DEF=()
GROUPS_LIST=()

trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; echo "${s%"${s##*[![:space:]]}"}"; }

load_catalog() {
  local line group="Apps" t n d desc lineno=0
  [[ -f "$CATALOG" ]] || die "Catálogo não encontrado: $CATALOG"
  while IFS= read -r line || [[ -n "$line" ]]; do
    lineno=$((lineno + 1))
    line=$(trim "$line")
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" == \[*\] ]]; then
      group="${line#[}"; group="${group%]}"; GROUPS_LIST+=("$group"); continue
    fi
    IFS='|' read -r t n d desc <<< "$line"
    t=$(trim "$t"); n=$(trim "${n:-}"); d=$(trim "${d:-}"); desc=$(trim "${desc:-}")
    n="${n//\{JAVA\}/$JAVA_VERSION}"
    if [[ "$t" != brew && "$t" != cask ]] || [[ -z "$n" ]] || [[ "$d" != on && "$d" != off ]]; then
      die "apps.list linha $lineno inválida: '$line' (formato: tipo | nome | on/off | descrição)"
    fi
    ((${#GROUPS_LIST[@]} == 0)) && GROUPS_LIST+=("$group")
    A_GROUP+=("$group"); A_TYPE+=("$t"); A_NAME+=("$n"); A_DESC+=("$desc")
    if [[ "$d" == on ]]; then A_DEF+=(1); A_ON+=(1); else A_DEF+=(0); A_ON+=(0); fi
  done < "$CATALOG"
  ((${#A_NAME[@]} > 0)) || die "apps.list está vazio"
}

apply_saved_choices() {
  local i
  for ((i = 0; i < ${#A_NAME[@]}; i++)); do
    if grep -qxF "${A_TYPE[$i]} ${A_NAME[$i]}" "$CHOICES"; then A_ON[$i]=1; else A_ON[$i]=0; fi
  done
}

save_choices() {
  local i
  ((DRY)) && return 0
  {
    echo "# Gerado pelo setup.sh: apps marcados na última vez. Guarde junto com a pasta."
    for ((i = 0; i < ${#A_NAME[@]}; i++)); do
      [[ "${A_ON[$i]}" == 1 ]] && echo "${A_TYPE[$i]} ${A_NAME[$i]}"
    done
  } > "$CHOICES"
}

count_selected() {
  local i c=0
  for ((i = 0; i < ${#A_NAME[@]}; i++)); do [[ "${A_ON[$i]}" == 1 ]] && c=$((c + 1)); done
  echo "$c"
}

customize_apps() {
  local g i idx
  for g in "${GROUPS_LIST[@]}"; do
    MENU_LABELS=(); MENU_ON=(); idx=()
    for ((i = 0; i < ${#A_NAME[@]}; i++)); do
      [[ "${A_GROUP[$i]}" == "$g" ]] || continue
      MENU_LABELS+=("$(printf '%-34s %s' "${A_NAME[$i]##*/}" "${A_DESC[$i]}")")
      MENU_ON+=("${A_ON[$i]}"); idx+=("$i")
    done
    ((${#idx[@]} > 0)) || continue
    menu_toggle "$g"
    for ((i = 0; i < ${#idx[@]}; i++)); do A_ON[${idx[$i]}]=${MENU_ON[$i]}; done
  done
}

choose_apps() {
  local has_saved=0 def=1 ans i
  [[ -f "$CHOICES" ]] && has_saved=1
  if ((AUTO)); then
    ((has_saved)) && apply_saved_choices
    return 0
  fi
  step "Quais apps instalar?"
  echo "  1) Recomendado      os $(count_selected) itens marcados como 'on' no apps.list"
  echo "  2) Personalizar     escolher item por item, grupo a grupo"
  echo "  3) Tudo             os ${#A_NAME[@]} itens do catálogo"
  if ((has_saved)); then
    echo "  4) Igual à última vez ($(grep -vc '^#' "$CHOICES") itens em escolhas.list)"
    def=4
  fi
  while true; do
    ask_text "Opção" "$def"; ans="$REPLY_TEXT"
    case "$ans" in
      1) break ;;
      2) ((has_saved)) && apply_saved_choices; customize_apps; break ;;
      3) for ((i = 0; i < ${#A_NAME[@]}; i++)); do A_ON[$i]=1; done; break ;;
      4) if ((has_saved)); then apply_saved_choices; break; fi; echo "  Opção inválida." ;;
      *) echo "  Opção inválida." ;;
    esac
  done
  # Docker Desktop e OrbStack fazem a mesma coisa e brigam entre si
  local docker=-1 orb=-1
  for ((i = 0; i < ${#A_NAME[@]}; i++)); do
    [[ "${A_ON[$i]}" == 1 && "${A_NAME[$i]}" == docker-desktop ]] && docker=$i
    [[ "${A_ON[$i]}" == 1 && "${A_NAME[$i]}" == orbstack ]] && orb=$i
  done
  if ((docker >= 0 && orb >= 0)); then
    if ask_yn "Docker Desktop e OrbStack fazem a mesma coisa. Ficar só com o OrbStack?" n; then
      A_ON[$docker]=0
    else
      A_ON[$orb]=0
    fi
  fi
}

is_selected() { # $1 = nome no catálogo
  local i
  for ((i = 0; i < ${#A_NAME[@]}; i++)); do
    [[ "${A_NAME[$i]##*/}" == "$1" && "${A_ON[$i]}" == 1 ]] && return 0
  done
  return 1
}

# ---------- Etapas -----------------------------------------------------------
step_enabled() { # $1 = id
  local i
  for ((i = 0; i < ${#STEP_IDS[@]}; i++)); do
    [[ "${STEP_IDS[$i]}" == "$1" && "${STEP_ON[$i]}" == 1 ]] && return 0
  done
  return 1
}

clt_ready() { xcode-select -p &>/dev/null && [[ -x "$(xcode-select -p)/usr/bin/git" ]]; }

install_clt() {
  local flag=/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress label waited=0
  # Jeito silencioso: pede o pacote direto ao Software Update
  touch "$flag"
  label=$(softwareupdate -l 2>/dev/null | grep -B 1 -E 'Command Line Tools' |
    awk -F'*' '/^ *\*/ {print $2}' | sed -e 's/^ *Label: //' -e 's/^ *//' | sort -V | tail -n 1)
  [[ -n "$label" ]] && run_quiet "Command Line Tools ($label)" sudo softwareupdate -i "$label"
  rm -f "$flag"
  clt_ready && return 0
  # Plano B: janela da Apple
  xcode-select --install &>/dev/null
  warn "  Clique em 'Instalar' na janela que abriu. Eu espero aqui (até 40 min)."
  until clt_ready; do
    sleep 10; waited=$((waited + 10))
    ((waited >= 2400)) && return 1
  done
}

etapa_base() {
  if clt_ready; then ok "  Command Line Tools"
  elif ((DRY)); then info "(simulação) instalaria os Command Line Tools"
  else install_clt || { fail "Command Line Tools não instalaram. Rode: xcode-select --install"; return 1; }
  fi

  if [[ "$(uname -m)" == "arm64" ]]; then
    if /usr/bin/pgrep -q oahd 2>/dev/null; then ok "  Rosetta 2"
    else run_quiet "Rosetta 2" sudo softwareupdate --install-rosetta --agree-to-license ||
      fail "Rosetta 2 não instalou (só faz falta para apps Intel)"
    fi
  fi

  local prefix=/usr/local
  [[ "$(uname -m)" == "arm64" ]] && prefix=/opt/homebrew
  if [[ -x "$prefix/bin/brew" ]]; then ok "  Homebrew"
  else
    NONINTERACTIVE=1 run_remote_script "Homebrew" \
      https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh /bin/bash
    if ((!DRY)) && [[ ! -x "$prefix/bin/brew" ]]; then
      fail "Homebrew não instalou. Veja o log e rode de novo."; return 1
    fi
  fi
  if [[ -x "$prefix/bin/brew" ]]; then
    eval "$("$prefix/bin/brew" shellenv)"
    run_quiet "Atualizando a lista de pacotes" brew update || warn "  brew update falhou, seguindo com a lista atual"
  fi
  append_once "$HOME/.zprofile" "homebrew" "eval \"\$($prefix/bin/brew shellenv)\""
  return 0
}

install_app() { # $1 = tipo, $2 = nome
  local type="$1" name="$2" short="${2##*/}"
  if [[ "$type" == brew ]]; then
    if grep -qxF "$short" <<< "$INSTALLED_FORMULAE"; then ok "  $short (já instalado)"; return 0; fi
    run_quiet "$short" brew install "$name"
  else
    if grep -qxF "$short" <<< "$INSTALLED_CASKS"; then ok "  $short (já instalado)"; return 0; fi
    # Apps rodam à vista: alguns pedem a senha do Mac no meio da instalação
    # (o Homebrew não reaproveita a senha digitada no começo)
    AO_VIVO=1 run_quiet "$short" brew install --cask "$name" && return 0
    # App já estava em /Applications sem ter vindo do Homebrew: passa a ser gerenciado por ele
    if grep -q "already an App at" <<< "$LAST_OUT"; then
      AO_VIVO=1 run_quiet "$short (adotando o app que já existe)" brew install --cask --adopt "$name"
    else
      return 1
    fi
  fi
}

etapa_apps() {
  local i pending=() still=() item total
  if ! have brew; then
    if ((DRY)); then
      for ((i = 0; i < ${#A_NAME[@]}; i++)); do
        [[ "${A_ON[$i]}" == 1 ]] && info "(simulação) instalaria ${A_NAME[$i]##*/}"
      done
      return 0
    fi
    fail "Homebrew não está instalado. Rode: ./setup.sh --etapa base"; return 1
  fi
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_INSTALL_CLEANUP=1 NONINTERACTIVE=1
  INSTALLED_FORMULAE=$(brew list --formula -1 2>/dev/null)
  INSTALLED_CASKS=$(brew list --cask -1 2>/dev/null)
  total=$(count_selected)
  info "$total item(ns) selecionado(s). Apps grandes podem levar alguns minutos cada."
  info "Se aparecer 'Password:', digite a senha do Mac e Enter (ela não aparece na tela)."

  for ((i = 0; i < ${#A_NAME[@]}; i++)); do
    [[ "${A_ON[$i]}" == 1 ]] || continue
    install_app "${A_TYPE[$i]}" "${A_NAME[$i]}" || pending+=("${A_TYPE[$i]} ${A_NAME[$i]}")
  done

  # Uma segunda chance: a maioria das falhas é rede ou download interrompido
  if ((${#pending[@]} > 0)) && ask_yn "  ${#pending[@]} item(ns) falharam. Tentar de novo agora?" s; then
    for item in "${pending[@]}"; do
      install_app "${item%% *}" "${item#* }" || still+=("$item")
    done
  elif ((${#pending[@]} > 0)); then
    still=("${pending[@]}")
  fi
  for item in ${still[@]+"${still[@]}"}; do
    if [[ "${item%% *}" == cask ]]; then FAILED+=("App ${item#* }: tente  brew install --cask ${item#* }")
    else FAILED+=("Ferramenta ${item#* }: tente  brew install ${item#* }"); fi
  done

  # Comando 'code' no terminal: o Homebrew já cria; se faltar, cria o atalho aqui
  local vscode="/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"
  if ((!DRY)) && is_selected visual-studio-code && [[ -x "$vscode" ]]; then
    if have code; then ok "  Comando code disponível no terminal"
    elif ln -sf "$vscode" "$(brew --prefix)/bin/code"; then ok "  Comando code criado no terminal"
    else FAILED+=("Comando code: no VS Code, Cmd+Shift+P → Shell Command: Install 'code' command in PATH")
    fi
  fi
  ((${#still[@]} == 0))
}

etapa_shell() {
  local zshrc="$HOME/.zshrc" custom p cur merged line
  if [[ -d "$HOME/.oh-my-zsh" ]]; then ok "  Oh My Zsh"
  else
    RUNZSH=no CHSH=no run_remote_script "Oh My Zsh" \
      https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh sh --unattended ||
      { fail "Oh My Zsh não instalou"; return 1; }
  fi
  custom="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
  for p in zsh-autosuggestions zsh-syntax-highlighting; do
    if [[ -d "$custom/plugins/$p" ]]; then ok "  $p"
    else run_quiet "$p" git clone --depth=1 "https://github.com/zsh-users/$p" "$custom/plugins/$p" ||
      fail "Plugin $p não baixou"
    fi
  done

  # Plugins: acrescenta os que faltam, sem apagar os que você já colocou
  if ((DRY)); then info "(simulação) garantiria os plugins no .zshrc: ${ZSH_PLUGINS[*]}"
  elif [[ ! -f "$zshrc" ]]; then fail ".zshrc não existe: abra o terminal uma vez e rode ./setup.sh --etapa shell"
  elif line=$(grep -m1 -E '^plugins=\([^)]*\)[[:space:]]*$' "$zshrc"); then
    cur="${line#plugins=(}"; cur="${cur%)*}"; merged="$cur"
    for p in "${ZSH_PLUGINS[@]}"; do
      [[ " $cur " == *" $p "* ]] || merged="$merged $p"
    done
    merged=$(trim "$merged")
    if [[ "$merged" != "$(trim "$cur")" ]]; then
      cp "$zshrc" "$zshrc.bak-setup"
      if sed -i '' -E "s|^plugins=\([^)]*\)[[:space:]]*$|plugins=($merged)|" "$zshrc"; then
        ok "  Plugins do .zshrc: $merged (cópia anterior em .zshrc.bak-setup)"
      else
        fail "Não consegui editar os plugins no .zshrc. Adicione à mão: ${ZSH_PLUGINS[*]}"
      fi
    else ok "  Plugins do .zshrc já estão completos"
    fi
  else
    warn "  Não achei a linha plugins=(...) no .zshrc. Adicione à mão: ${ZSH_PLUGINS[*]}"
  fi

  append_once "$zshrc" "asdf"   'export PATH="${ASDF_DATA_DIR:-$HOME/.asdf}/shims:$PATH"'
  append_once "$zshrc" "golang" 'export PATH="$HOME/go/bin:$PATH"'
  if is_selected "temurin@$JAVA_VERSION" || /usr/libexec/java_home -v "$JAVA_VERSION" &>/dev/null; then
    append_once "$zshrc" "java" "export JAVA_HOME=\$(/usr/libexec/java_home -v $JAVA_VERSION 2>/dev/null)"
  fi
  if have fzf    || is_selected fzf;    then append_once "$zshrc" "fzf"    'command -v fzf >/dev/null && source <(fzf --zsh)'; fi
  if have zoxide || is_selected zoxide; then append_once "$zshrc" "zoxide" 'command -v zoxide >/dev/null && eval "$(zoxide init zsh)"'; fi
  if have direnv || is_selected direnv; then append_once "$zshrc" "direnv" 'command -v direnv >/dev/null && eval "$(direnv hook zsh)"'; fi
  ((DRY)) || ok "  .zshrc configurado"

  # Comando 'limpar-mac' disponível em qualquer pasta
  if [[ -f "$DIR/limpar-mac.sh" ]]; then
    append_once "$zshrc" "local-bin" 'export PATH="$HOME/.local/bin:$PATH"'
    if ((DRY)); then info "(simulação) criaria o comando limpar-mac em ~/.local/bin"
    elif bash "$DIR/limpar-mac.sh" --instalar >/dev/null; then ok "  Comando limpar-mac criado em ~/.local/bin"
    else fail "Não criei o comando limpar-mac. Rode: ./limpar-mac.sh --instalar"
    fi
  fi

  if [[ "${SHELL:-}" != */zsh ]]; then
    info "Trocando o shell padrão para zsh (pode pedir sua senha)"
    run chsh -s /bin/zsh || fail "Não troquei o shell padrão. Rode: chsh -s /bin/zsh"
  fi
  return 0
}

asdf_install() { # $1 = plugin, $2 = versão, $3 = nome para mensagens
  if [[ -z "$2" ]]; then fail "$3: não descobri a versão (sem internet?). Rode: ./setup.sh --etapa linguagens"; return 1; fi
  if asdf list "$1" 2>/dev/null | grep -qE "(^|[ *])$2\$"; then ok "  $3 $2 (já instalado)"
  else run_quiet "$3 $2" asdf install "$1" "$2" || { fail "$3 $2 não instalou"; return 1; }
  fi
  asdf set --home "$1" "$2" 2>/dev/null || asdf global "$1" "$2" 2>/dev/null ||
    { fail "$3 $2 instalado, mas não virou a versão padrão. Rode: asdf set --home $1 $2"; return 1; }
}

etapa_linguagens() {
  local node_v go_v rc=0
  if ((DRY)); then info "(simulação) instalaria Node ${NODE_MAJOR}.x e Go ${GO_VERSION} pelo asdf"; return 0; fi
  have asdf || { fail "asdf não está instalado: marque-o em ./setup.sh --etapa apps"; return 1; }
  export PATH="${ASDF_DATA_DIR:-$HOME/.asdf}/shims:$PATH"
  asdf plugin add nodejs &>/dev/null || true
  asdf plugin add golang &>/dev/null || true

  node_v=$(asdf latest nodejs "$NODE_MAJOR" 2>/dev/null | tail -n 1)
  [[ "$node_v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || node_v=""
  asdf_install nodejs "$node_v" "Node" || rc=1

  go_v="$GO_VERSION"
  [[ "$go_v" == latest ]] && go_v=$(asdf latest golang 2>/dev/null | tail -n 1)
  [[ "$go_v" =~ ^[0-9]+\.[0-9]+ ]] || go_v=""
  asdf_install golang "$go_v" "Go" || rc=1

  # pnpm: o asdf instala os pacotes deste arquivo em TODA versão nova do Node,
  # então 'asdf install' num projeto com outra versão já traz o pnpm junto
  local padrao="$HOME/.default-npm-packages"
  grep -qxF pnpm "$padrao" 2>/dev/null || echo pnpm >> "$padrao"
  if pnpm --version &>/dev/null; then ok "  pnpm"
  elif npm install -g pnpm &>/dev/null && asdf reshim nodejs &>/dev/null; then ok "  pnpm instalado"
  else fail "pnpm não instalou. Rode: npm install -g pnpm && asdf reshim nodejs"; rc=1
  fi
  return "$rc"
}

etapa_git() {
  if ((DRY)); then info "(simulação) configuraria o Git para $GIT_NAME <$GIT_EMAIL> e a chave SSH"; return 0; fi
  git config --global user.name  "$GIT_NAME"
  git config --global user.email "$GIT_EMAIL"
  git config --global init.defaultBranch main
  git config --global pull.rebase true
  git config --global push.autoSetupRemote true
  if have code; then git config --global core.editor "code --wait"; fi
  ok "  Git: $GIT_NAME <$GIT_EMAIL>"

  local key="$HOME/.ssh/id_ed25519"
  mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
  if [[ -f "$key" ]]; then ok "  Chave SSH já existe"
  elif [[ "$SSH_PASSPHRASE" == 1 ]]; then
    info "Digite a senha da nova chave SSH:"
    ssh-keygen -t ed25519 -C "$GIT_EMAIL" -f "$key" || { fail "Chave SSH não foi criada"; return 1; }
  else
    ssh-keygen -q -t ed25519 -C "$GIT_EMAIL" -f "$key" -N "" || { fail "Chave SSH não foi criada"; return 1; }
    ok "  Chave SSH criada"
  fi
  append_once "$HOME/.ssh/config" "ssh-keychain" "Host *
  AddKeysToAgent yes
  UseKeychain yes
  IdentityFile ~/.ssh/id_ed25519"
  chmod 600 "$HOME/.ssh/config" 2>/dev/null
  ssh-add --apple-use-keychain "$key" &>/dev/null || true
  return 0
}

etapa_macos() {
  if ((DRY)); then info "(simulação) aplicaria as preferências e reiniciaria Finder e Dock"; return 0; fi
  # Comente o que não quiser
  defaults write NSGlobalDomain KeyRepeat -int 2                      # repetição de tecla rápida
  defaults write NSGlobalDomain InitialKeyRepeat -int 15
  defaults write NSGlobalDomain ApplePressAndHoldEnabled -bool false  # segurar tecla repete em vez de abrir acentos
  defaults write NSGlobalDomain AppleShowAllExtensions -bool true
  defaults write com.apple.finder AppleShowAllFiles -bool true        # mostra arquivos ocultos
  defaults write com.apple.finder ShowPathbar -bool true
  defaults write com.apple.dock autohide -bool true
  defaults write com.apple.dock show-recents -bool false
  mkdir -p "$HOME/Desktop/Screenshots"
  defaults write com.apple.screencapture location "$HOME/Desktop/Screenshots"
  killall Finder Dock SystemUIServer 2>/dev/null || true
  ok "  Preferências aplicadas"
}

etapa_contas() {
  if ((AUTO || DRY)); then
    MANUAL+=("gh auth login        → GitHub (envia sua chave SSH)" "az login             → Azure")
    info "Logins ficam para você: veja os passos manuais no final."
    return 0
  fi
  if ! have gh; then MANUAL+=("GitHub: instale o gh e rode  gh auth login")
  elif gh auth status &>/dev/null; then ok "  GitHub: já logado"
  elif ask_yn "  Entrar no GitHub agora? (abre o navegador e envia sua chave SSH)" s; then
    gh auth login --hostname github.com --git-protocol ssh --web || fail "Login no GitHub não terminou. Rode: gh auth login"
  else MANUAL+=("gh auth login        → GitHub (envia sua chave SSH)")
  fi
  # Faz 'git clone https://github.com/...' usar o login do gh em vez de pedir senha
  if have gh && gh auth status &>/dev/null; then
    gh auth setup-git &>/dev/null && ok "  git clone por HTTPS usa o login do GitHub"
  fi

  if ! have az; then MANUAL+=("Azure: instale o azure-cli e rode  az login")
  elif az account show &>/dev/null; then ok "  Azure: já logado"
  elif ask_yn "  Entrar no Azure agora? (abre o navegador)" s; then
    az login --output none || fail "Login no Azure não terminou. Rode: az login"
  else MANUAL+=("az login             → Azure")
  fi
  return 0
}

etapa_dotfiles() {
  if [[ -z "$DOTFILES_REPO" ]]; then info "Sem repositório de dotfiles configurado, pulando."; return 0; fi
  if ((DRY)); then info "(simulação) aplicaria os dotfiles de $DOTFILES_REPO"; return 0; fi
  have chezmoi || { fail "chezmoi não está instalado: marque-o em ./setup.sh --etapa apps"; return 1; }
  if [[ -d "$HOME/.local/share/chezmoi" ]]; then
    run chezmoi update --apply || { fail "chezmoi update falhou"; return 1; }
  else
    run chezmoi init --apply "$DOTFILES_REPO" ||
      { fail "chezmoi init falhou. Se o repo é privado, faça o login no GitHub e rode: ./setup.sh --etapa dotfiles"; return 1; }
  fi
  ok "  Dotfiles aplicados"
}

# ---------- Listar -----------------------------------------------------------
load_catalog
if ((LIST)); then
  echo -e "\033[1mEtapas\033[0m (use com --etapa)"
  for ((i = 0; i < ${#STEP_IDS[@]}; i++)); do printf "  %-11s %s\n" "${STEP_IDS[$i]}" "${STEP_TITLES[$i]}"; done
  for g in "${GROUPS_LIST[@]}"; do
    echo -e "\n\033[1m$g\033[0m"
    for ((i = 0; i < ${#A_NAME[@]}; i++)); do
      [[ "${A_GROUP[$i]}" == "$g" ]] || continue
      mark=" "; [[ "${A_DEF[$i]}" == 1 ]] && mark="x"
      printf "  [%s] %-34s %s\n" "$mark" "${A_NAME[$i]##*/}" "${A_DESC[$i]}"
    done
  done
  echo -e "\n[x] = marcado no modo Recomendado"
  exit 0
fi

# ---------- Verificações antes de começar ------------------------------------
echo -e "\n\033[1mSetup do Mac\033[0m"
((DRY)) && warn "SIMULAÇÃO: nada será instalado nem alterado."

if [[ "$(uname)" != "Darwin" ]]; then
  ((DRY)) && [[ "${SETUP_TESTE:-}" == 1 ]] || die "Este script é só para macOS."
fi
[[ "$(id -u)" != 0 ]] || die "Não rode com sudo: o script pede a senha quando precisar."
if ! curl -fsI --max-time 15 https://github.com &>/dev/null; then
  ((DRY)) && warn "Sem internet agora (a simulação continua)." || die "Sem internet. Conecte e rode de novo."
fi
FREE_GB=$(df -g "$HOME" 2>/dev/null | awk 'NR==2 {print $4}')
if [[ "${FREE_GB:-}" =~ ^[0-9]+$ ]] && ((FREE_GB < 20)); then
  warn "Só ${FREE_GB} GB livres. Docker, VS Code e os outros apps pedem uns 20 GB."
  ask_yn "Continuar mesmo assim?" n || exit 0
fi

# ---------- Perguntas (tudo no início; depois roda sozinho) ------------------
if [[ -n "$ONLY" ]]; then
  for ((i = 0; i < ${#STEP_IDS[@]}; i++)); do STEP_ON[$i]=0; done
  for want in ${ONLY//,/ }; do
    found=0
    for ((i = 0; i < ${#STEP_IDS[@]}; i++)); do
      [[ "${STEP_IDS[$i]}" == "$want" ]] && { STEP_ON[$i]=1; found=1; }
    done
    ((found)) || die "Etapa desconhecida: $want (etapas: ${STEP_IDS[*]})"
  done
else
  MENU_LABELS=("${STEP_TITLES[@]}"); MENU_ON=("${STEP_ON[@]}")
  menu_toggle "O que você quer fazer? (tudo marcado = Mac completo)"
  STEP_ON=("${MENU_ON[@]}")
fi

step_enabled apps && choose_apps

SSH_PASSPHRASE=0
if step_enabled git; then
  ((AUTO)) || step "Git"
  [[ -n "$GIT_NAME"  ]] || GIT_NAME=$(git config --global user.name 2>/dev/null || true)
  [[ -n "$GIT_EMAIL" ]] || GIT_EMAIL=$(git config --global user.email 2>/dev/null || true)
  ask_text "  Seu nome para os commits" "$GIT_NAME"; GIT_NAME="$REPLY_TEXT"
  while true; do
    ask_text "  Seu e-mail para os commits" "$GIT_EMAIL"; GIT_EMAIL="$REPLY_TEXT"
    [[ "$GIT_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] && break
    ((AUTO)) && break
    echo "  Isso não parece um e-mail."; GIT_EMAIL=""
  done
  if [[ -z "$GIT_NAME" || ! "$GIT_EMAIL" == *@* ]]; then
    die "Preencha GIT_NAME e GIT_EMAIL no config.sh (ou rode sem --sim para eu perguntar)."
  fi
  if [[ ! -f "$HOME/.ssh/id_ed25519" ]] && ask_yn "  Proteger a nova chave SSH com senha? (o Keychain lembra dela)" n; then
    SSH_PASSPHRASE=1
  fi
fi

if step_enabled dotfiles && [[ -z "$DOTFILES_REPO" ]] && ((!AUTO)); then
  step "Dotfiles"
  ask_text "  Repositório de dotfiles (usuário do GitHub ou URL; Enter = não tenho)" ""
  DOTFILES_REPO="$REPLY_TEXT"
fi

step "Plano"
for ((i = 0; i < ${#STEP_IDS[@]}; i++)); do
  [[ "${STEP_ON[$i]}" == 1 ]] || continue
  extra=""
  [[ "${STEP_IDS[$i]}" == apps ]] && extra=" → $(count_selected) de ${#A_NAME[@]} itens"
  [[ "${STEP_IDS[$i]}" == dotfiles && -z "$DOTFILES_REPO" ]] && extra=" → sem repositório, será pulado"
  echo "  • ${STEP_TITLES[$i]}$extra"
done
ask_yn "Começar?" s || { echo "Cancelado."; exit 0; }
step_enabled apps && save_choices

# ---------- Execução ---------------------------------------------------------
if ((!DRY)); then
  mkdir -p "$HOME/Library/Logs/mac-setup"
  LOG="$HOME/Library/Logs/mac-setup/setup-$(date +%Y%m%d-%H%M%S).log"
  : > "$LOG"
  info "Senha do Mac (pedida uma vez só):"
  sudo -v || die "Sem senha de administrador não dá para instalar."
  (while kill -0 "$$" 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done) &
  SUDO_PID=$!
fi

# O Homebrew pode já existir de uma rodada anterior
for p in /opt/homebrew /usr/local; do
  [[ -x "$p/bin/brew" ]] && { eval "$("$p/bin/brew" shellenv)"; break; }
done
export PATH="${ASDF_DATA_DIR:-$HOME/.asdf}/shims:$PATH"

ABORT=0
for ((i = 0; i < ${#STEP_IDS[@]}; i++)); do
  if [[ "${STEP_ON[$i]}" != 1 ]]; then STEP_RESULT[$i]="-"; continue; fi
  if ((ABORT)); then STEP_RESULT[$i]="não rodou"; continue; fi
  step "${STEP_TITLES[$i]}"
  before=${#FAILED[@]}
  if "etapa_${STEP_IDS[$i]}" && ((${#FAILED[@]} == before)); then
    STEP_RESULT[$i]="ok"
  else
    STEP_RESULT[$i]="atenção"
    ((${#FAILED[@]} == before)) && FAILED+=("Etapa '${STEP_IDS[$i]}' não terminou")
    # Sem a base (Homebrew) o resto não tem como funcionar
    [[ "${STEP_IDS[$i]}" == base ]] && ABORT=1
  fi
done

# ---------- Resumo -----------------------------------------------------------
step "Resumo"
for ((i = 0; i < ${#STEP_IDS[@]}; i++)); do
  case "${STEP_RESULT[$i]}" in
    ok)      ok   "  ${STEP_TITLES[$i]}" ;;
    atenção) warn "  ${STEP_TITLES[$i]}" ;;
    -)       ;;
    *)       bad  "  ${STEP_TITLES[$i]} (não rodou)" ;;
  esac
done

if ((${#FAILED[@]} > 0)); then
  echo; warn "Precisa de atenção:"
  for f in "${FAILED[@]}"; do echo "   - $f"; done
  echo "   Depois de resolver, rode ./setup.sh de novo: o que já está pronto é pulado."
fi

if ((!DRY)); then
  step_enabled apps && is_selected docker-desktop && MANUAL+=("Abra o Docker Desktop uma vez e aceite os termos")
  step_enabled apps && is_selected orbstack && MANUAL+=("Abra o OrbStack uma vez para ativar o comando docker")
  step_enabled apps && is_selected raycast && MANUAL+=("Abra o Raycast e o AltTab uma vez e libere as permissões que pedirem")
  step_enabled apps && is_selected instantview && MANUAL+=("InstantView: libere 'Gravação de Tela' para ele na primeira vez")
  MANUAL+=("Pencil: baixe em https://pencil.dev (não está no Homebrew)")
  step_enabled shell && MANUAL+=("Feche e abra o terminal (ou rode: exec zsh)")
fi
if ((${#MANUAL[@]} > 0)); then
  echo; echo -e "\033[1mPassos manuais:\033[0m"
  n=1
  for m in "${MANUAL[@]}"; do echo "  $n. $m"; n=$((n + 1)); done
fi
((DRY)) || echo -e "\nLog completo: $LOG"
((${#FAILED[@]} == 0))
