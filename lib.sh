# shellcheck shell=bash
# =============================================================================
#  lib.sh — funções compartilhadas por env-vault.sh e azure-env.sh
# =============================================================================

die()  { echo -e "\033[1;31m✖ $*\033[0m" >&2; exit 1; }
ok()   { echo -e "\033[1;32m✔ $*\033[0m"; }
warn() { echo -e "\033[1;33m⚠ $*\033[0m"; }
bad()  { echo -e "\033[1;31m✖ $*\033[0m"; }
title(){ echo -e "\n\033[1;34m$*\033[0m"; }

# Monta FIND_ARGS a partir de PRUNE_DIRS / ENV_PATTERNS / EXCLUDE_PATTERNS
build_find_args() {
  local i
  FIND_ARGS=( '(' )
  for i in "${!PRUNE_DIRS[@]}"; do
    (( i > 0 )) && FIND_ARGS+=( -o ); FIND_ARGS+=( -name "${PRUNE_DIRS[$i]}" )
  done
  FIND_ARGS+=( ')' -prune -o -type f '(' )
  for i in "${!ENV_PATTERNS[@]}"; do
    (( i > 0 )) && FIND_ARGS+=( -o ); FIND_ARGS+=( -name "${ENV_PATTERNS[$i]}" )
  done
  FIND_ARGS+=( ')' )
  for i in "${EXCLUDE_PATTERNS[@]}"; do FIND_ARGS+=( ! -name "$i" ); done
  FIND_ARGS+=( -print )
}

# Arquivos de segredo dentro de uma pasta (caminhos absolutos)
find_secret_files() {
  build_find_args
  [[ -d "$1" ]] && find "$1" "${FIND_ARGS[@]}" | sort
}

# "Documents/api/.env" → "api/.env"  |  fora dos projetos → "_home/..."
strip_project_dir() {
  local p="$1" prefix d
  for d in "${PROJECT_DIRS[@]}"; do
    prefix="${d#"$HOME"/}/"
    if [[ "$p" == "$prefix"* ]]; then echo "${p#"$prefix"}"; return; fi
  done
  echo "_home/$p"
}

# ---------- Repos do Azure (AZURE_REPOS no config.sh) ------------------------
# Entrada "Documents/x"        → vault padrão (AZURE_VAULT)
# Entrada "Documents/x=kv-abc" → vault específico
azure_entries() { for e in ${AZURE_REPOS[@]+"${AZURE_REPOS[@]}"}; do echo "$e"; done; }
entry_path()    { echo "${1%%=*}"; }
entry_vault()   { [[ "$1" == *=* ]] && echo "${1#*=}" || echo "$AZURE_VAULT"; }

is_azure_file() { # $1 = caminho relativo à home
  local e p
  while IFS= read -r e; do
    [[ -z "$e" ]] && continue
    p=$(entry_path "$e")
    [[ "$1" == "$p" || "$1" == "$p/"* ]] && return 0
  done < <(azure_entries)
  return 1
}

# ---------- Perguntas (usadas pelo setup.sh) ---------------------------------
# Com AUTO=1, ou sem terminal para responder, vale a resposta padrão.

ask_yn() { # $1 = pergunta, $2 = padrão (s|n). Retorna 0 para sim.
  local def="${2:-s}" hint="[S/n]" ans=""
  [[ "$def" == n ]] && hint="[s/N]"
  while [[ "${AUTO:-0}" != 1 ]]; do
    printf "%s %s " "$1" "$hint"
    IFS= read -r ans || { echo; ans=""; break; }
    case "$ans" in
      "")         break ;;
      [sSyY]*)    return 0 ;;
      [nN]*)      return 1 ;;
      *)          echo "  Responda s ou n." ;;
    esac
  done
  [[ "$def" == s ]]
}

# shellcheck disable=SC2034
ask_text() { # $1 = pergunta, $2 = padrão. Resposta em $REPLY_TEXT.
  REPLY_TEXT="${2:-}"
  [[ "${AUTO:-0}" == 1 ]] && return 0
  local ans=""
  if [[ -n "${2:-}" ]]; then printf "%s [%s]: " "$1" "$2"; else printf "%s: " "$1"; fi
  IFS= read -r ans || { echo; return 0; }
  [[ -n "$ans" ]] && REPLY_TEXT="$ans"
  return 0
}

# Lista numerada com caixas de marcar. Usa e altera MENU_LABELS[] e MENU_ON[] (0|1).
menu_toggle() { # $1 = título
  local n=${#MENU_LABELS[@]} i ans tok a b mark
  [[ "${AUTO:-0}" == 1 ]] && return 0
  while true; do
    echo -e "\n\033[1m$1\033[0m"
    for ((i = 0; i < n; i++)); do
      mark="[ ]"; [[ "${MENU_ON[$i]}" == 1 ]] && mark="\033[1;32m[x]\033[0m"
      echo -e "  $(printf '%2d' $((i + 1)))) $mark ${MENU_LABELS[$i]}"
    done
    printf "Números para marcar/desmarcar (ex: 1 3 5-7), t = todos, n = nenhum, Enter = confirmar: "
    IFS= read -r ans || { echo; return 0; }
    [[ -z "$ans" ]] && return 0
    for tok in ${ans//,/ }; do
      a=""; b=""
      case "$tok" in
        t|T) for ((i = 0; i < n; i++)); do MENU_ON[$i]=1; done; continue ;;
        n|N) for ((i = 0; i < n; i++)); do MENU_ON[$i]=0; done; continue ;;
        *-*) a="${tok%%-*}"; b="${tok#*-}" ;;
        *)   a="$tok"; b="$tok" ;;
      esac
      if [[ ! "$a" =~ ^[0-9]+$ || ! "$b" =~ ^[0-9]+$ ]] || ((10#$a < 1 || 10#$b > n || 10#$a > 10#$b)); then
        echo "  Ignorado: '$tok' (use números de 1 a $n)"; continue
      fi
      for ((i = 10#$a - 1; i < 10#$b; i++)); do MENU_ON[$i]=$((1 - MENU_ON[$i])); done
    done
  done
}
