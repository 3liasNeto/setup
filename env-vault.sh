#!/usr/bin/env bash
# =============================================================================
#  env-vault.sh — backup criptografado de todos os arquivos de segredo
#
#  Uso:
#    ./env-vault.sh check             # ANTES DE FORMATAR: diz se é seguro
#    ./env-vault.sh backup            # cria o backup e copia para todos os destinos
#    ./env-vault.sh restore           # extrai para vault/{repo}/... (não toca nos repos)
#    ./env-vault.sh restore-in-place  # devolve cada arquivo direto ao seu repo
#    ./env-vault.sh verify            # compara o backup com os arquivos atuais
#    ./env-vault.sh audit             # procura arquivos ignorados pelo git fora do backup
#    ./env-vault.sh list              # mostra o que entraria no backup
#    ./env-vault.sh repos             # pergunta quais repos entram (testes ficam de fora)
#    ./env-vault.sh repos reset       # apaga as escolhas e pergunta tudo de novo
#
#  Configurações: config.sh   |   Requer: age (brew install age)
# =============================================================================
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=config.sh
source "$DIR/config.sh"
# shellcheck source=lib.sh
source "$DIR/lib.sh"

REPOS_FILE="$DIR/repos.list"      # suas escolhas: + inclui, - ignora
MANIFEST=".env-vault-manifest"   # mapa arquivo → repositório, salvo dentro do backup
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

# ---------- Helpers ----------------------------------------------------------
command -v age &>/dev/null || die "Instale o age: brew install age"

mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }   # GNU || macOS

# Lista os arquivos de segredo (caminhos relativos à home)
find_envs() {
  build_find_args
  {
    for d in "${PROJECT_DIRS[@]}"; do
      [[ -d "$d" ]] && find "$d" "${FIND_ARGS[@]}"
    done
    for p in ${EXTRA_PATHS[@]+"${EXTRA_PATHS[@]}"}; do
      if [[ -f "$p" ]]; then echo "$p"; elif [[ -d "$p" ]]; then find "$p" -type f; fi
    done
  } | while IFS= read -r f; do echo "${f#"$HOME"/}"; done | filter_skipped | filter_azure | sort -u
}

# Com AZURE_ONLY=true, repos do trabalho ficam só no Key Vault (fora deste backup)
filter_azure() {
  local l
  if [[ "${AZURE_ONLY:-false}" != true ]]; then cat; return; fi
  while IFS= read -r l; do is_azure_file "$l" || echo "$l"; done
}

# Primeiro destino que tem o backup
find_backup() {
  local d f
  for d in "${BACKUP_DIRS[@]}"; do
    f="$d/$BACKUP_NAME"
    # Arquivo do iCloud ainda na nuvem: força o download
    if [[ ! -f "$f" && -f "$d/.$BACKUP_NAME.icloud" ]]; then
      brctl download "$d/.$BACKUP_NAME.icloud" 2>/dev/null || true
      for _ in $(seq 60); do [[ -f "$f" ]] && break; sleep 1; done
    fi
    [[ -f "$f" ]] && { echo "$f"; return 0; }
  done
  return 1
}

# Descriptografa uma vez em $WORK/x
DECRYPTED=false
decrypt() {
  $DECRYPTED && return 0
  local src
  src=$(find_backup) || die "Nenhum backup encontrado em: ${BACKUP_DIRS[*]}"
  echo "Abrindo $src"
  mkdir -p "$WORK/x"
  age -d "$src" | tar -xzf - -C "$WORK/x" || die "Falha ao abrir o backup (senha errada ou arquivo corrompido)"
  DECRYPTED=true
}

backup_files() { (cd "$WORK/x" && find . -type f ! -name "$MANIFEST" | sed 's|^\./||' | sort); }

# Destino no vault: {repo}/{caminho dentro do repo}
vault_path() {
  local f="$1" root=""
  [[ -f "$WORK/x/$MANIFEST" ]] && root=$(awk -F'\t' -v k="$f" '$1==k {print $2; exit}' "$WORK/x/$MANIFEST")
  if [[ -n "$root" ]]; then echo "$(strip_project_dir "$root")/${f#"$root"/}"
  else strip_project_dir "$f"; fi
}

# Repositórios git dentro de PROJECT_DIRS
find_repos() {
  for d in "${PROJECT_DIRS[@]}"; do
    [[ -d "$d" ]] && find "$d" -name node_modules -prune -o -type d -name .git -print -prune
  done | while IFS= read -r g; do dirname "$g"; done
}

# ---------- Escolha de repositórios (repos.list) ----------------------------
SKIPS=""
load_skips() { SKIPS=$( [[ -f "$REPOS_FILE" ]] && sed -n 's/^- //p' "$REPOS_FILE" || true ); }

is_skipped() { # $1 = caminho relativo à home
  local s
  [[ -z "$SKIPS" ]] && return 1
  while IFS= read -r s; do
    [[ -n "$s" && ( "$1" == "$s" || "$1" == "$s/"* ) ]] && return 0
  done <<< "$SKIPS"
  return 1
}

filter_skipped() { local l; while IFS= read -r l; do is_skipped "$l" || echo "$l"; done; }

# Repos que você não marcou como teste (caminho absoluto)
find_repos_included() {
  local r
  while IFS= read -r r; do is_skipped "${r#"$HOME"/}" || echo "$r"; done < <(find_repos)
}

is_decided() { [[ -f "$REPOS_FILE" ]] && grep -qxF -e "+ $1" -e "- $1" "$REPOS_FILE"; }

count_undecided() {
  local r n=0
  while IFS= read -r r; do is_decided "${r#"$HOME"/}" || n=$((n+1)); done < <(find_repos)
  echo "$n"
}

# Pergunta, uma única vez, se cada repo novo entra no backup e nas verificações
ask_repos() {
  local r rel n remote dirty ans asked=0
  [[ -t 0 ]] || return 0
  [[ -f "$REPOS_FILE" ]] || printf "# Gerado pelo env-vault.sh. Edite à vontade.\n# + entra no backup e nas verificações | - ignorado (projeto de teste)\n" > "$REPOS_FILE"
  build_find_args
  while IFS= read -r r; do
    rel="${r#"$HOME"/}"
    is_decided "$rel" && continue
    (( asked == 0 )) && title "Repositórios novos: projetos de teste podem ficar de fora"
    asked=1
    n=$(find "$r" "${FIND_ARGS[@]}" | wc -l | tr -d ' ')
    remote=$( [[ -n "$(git -C "$r" remote 2>/dev/null)" ]] && echo "com remote" || echo "SEM remote" )
    dirty=$(git -C "$r" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    echo -e "\n  \033[1m$rel\033[0m  —  $n arquivo(s) de segredo, $remote, $dirty alteração(ões) sem commit"
    read -r -p "  Incluir no backup? [S/n] " ans < /dev/tty
    if [[ "$ans" =~ ^[nN]$ ]]; then echo "- $rel" >> "$REPOS_FILE"; echo "    → ignorado"
    else echo "+ $rel" >> "$REPOS_FILE"; echo "    → incluído"; fi
  done < <(find_repos)
  (( asked )) && echo -e "\nEscolhas salvas em $REPOS_FILE (edite para mudar)"
  load_skips
}

# ---------- Ações ------------------------------------------------------------
do_backup() {
  local files dests=() d root
  ask_repos
  files=$(find_envs)
  [[ -n "$files" ]] || die "Nenhum arquivo encontrado em: ${PROJECT_DIRS[*]}"
  echo "$files" | sed 's/^/  • /'
  echo "Total: $(echo "$files" | wc -l | tr -d ' ') arquivo(s)"

  for d in "${BACKUP_DIRS[@]}"; do
    if [[ -d "$(dirname "$d")" ]]; then dests+=("$d"); else warn "Destino indisponível, pulando: $d"; fi
  done
  (( ${#dests[@]} > 0 )) || die "Nenhum destino de backup disponível"
  (( ${#dests[@]} < MIN_COPIES )) && warn "Só ${#dests[@]} destino(s) disponível(is); o recomendado é $MIN_COPIES"

  # Cópia temporária + manifest (arquivo → raiz do repo git)
  mkdir -p "$WORK/stage"
  while IFS= read -r f; do
    mkdir -p "$WORK/stage/$(dirname "$f")"
    cp -p "$HOME/$f" "$WORK/stage/$f"
    root=$(git -C "$(dirname "$HOME/$f")" rev-parse --show-toplevel 2>/dev/null || true)
    [[ -n "$root" ]] && printf "%s\t%s\n" "$f" "${root#"$HOME"/}" >> "$WORK/stage/$MANIFEST"
  done <<< "$files"

  echo "Escolha uma senha forte (e salve no seu gerenciador de senhas):"
  tar -czf - -C "$WORK/stage" . | age -p -o "$WORK/$BACKUP_NAME"

  for d in "${dests[@]}"; do
    mkdir -p "$d"
    [[ -f "$d/$BACKUP_NAME" ]] && cp "$d/$BACKUP_NAME" "$d/$BACKUP_NAME.prev"
    cp "$WORK/$BACKUP_NAME" "$d/$BACKUP_NAME"
    ok "Salvo em: $d"
  done
  echo "→ Agora rode: ./env-vault.sh check"
}

do_restore() {
  decrypt
  local count=0 dest
  mkdir -p "$VAULT_DIR" && chmod 700 "$VAULT_DIR"
  while IFS= read -r f; do
    dest="$VAULT_DIR/$(vault_path "$f")"
    mkdir -p "$(dirname "$dest")"
    cp -p "$WORK/x/$f" "$dest"
    echo "  • ${dest#"$VAULT_DIR"/}"
    count=$((count+1))
  done < <(backup_files)
  ok "$count arquivo(s) extraídos em $VAULT_DIR"
}

do_restore_in_place() {
  decrypt
  echo "Arquivos que serão devolvidos aos repositórios:"
  backup_files | sed 's/^/  • /'
  read -r -p "Restaurar? Arquivos existentes serão sobrescritos [s/N] " ans
  [[ "$ans" =~ ^[sS]$ ]] || exit 0
  while IFS= read -r f; do
    mkdir -p "$HOME/$(dirname "$f")"
    cp -p "$WORK/x/$f" "$HOME/$f"
  done < <(backup_files)
  ok "Arquivos restaurados nos repositórios"
}

# Compara backup x arquivos atuais. Define V_TOTAL, V_MISSING, V_CHANGED
do_verify() {
  decrypt
  V_TOTAL=0; V_MISSING=0; V_CHANGED=0
  while IFS= read -r f; do
    V_TOTAL=$((V_TOTAL+1))
    if [[ ! -f "$WORK/x/$f" ]]; then bad "  FORA do backup: $f"; V_MISSING=$((V_MISSING+1))
    elif ! cmp -s "$HOME/$f" "$WORK/x/$f"; then warn "  mudou desde o backup: $f"; V_CHANGED=$((V_CHANGED+1)); fi
  done < <(find_envs)
  echo "  Arquivos: $V_TOTAL | Idênticos: $((V_TOTAL-V_MISSING-V_CHANGED)) | Fora: $V_MISSING | Desatualizados: $V_CHANGED"
}

# Arquivos ignorados pelo git que não estão no backup. Define A_FOUND
do_audit() {
  local backed noise extra repo rr f
  backed=$(find_envs)
  # Gerados por build/ferramentas: recriados sozinhos, não precisam de backup
  noise='(^|/)(node_modules|dist|build|out|out-tsc|target|\.next[^/]*|\.nuxt|\.turbo|\.nx|\.expo|\.tanstack|\.source|\.gradle|\.idea|\.vscode|\.cxx|Pods|DerivedData|xcuserdata|coverage|vendor|\.venv|venv|__pycache__|\.dart_tool|bin|obj|tmp|logs?|worktrees)(/|$)|\.DS_Store$|\.log$|\.iml$|\.tsbuildinfo$|(next|expo)-env\.d\.ts$'
  for extra in ${AUDIT_IGNORE[@]+"${AUDIT_IGNORE[@]}"}; do noise+="|$extra"; done

  : > "$WORK/audit"
  while IFS= read -r repo; do
    rr="${repo#"$HOME"/}"
    # Pastas suspeitas (já sem ruído) → lista os arquivos dentro, também sem ruído
    while IFS= read -r f; do
      [[ -z "$f" ]] && continue
      if [[ "$f" == */ ]]; then
        git -C "$repo" ls-files --others --ignored --exclude-standard -- "$f" 2>/dev/null | grep -Ev "$noise" || true
      else
        echo "$f"
      fi
    done < <(git -C "$repo" ls-files --others --ignored --exclude-standard --directory 2>/dev/null | grep -Ev "$noise" || true) \
      | sed "s|^|$rr/|" >> "$WORK/audit"
  done < <(find_repos_included)

  # Remove duplicados e o que já está no backup
  sort -u "$WORK/audit" | grep -vxF -f <(echo "$backed") > "$WORK/audit.missing" || true
  A_FOUND=$(grep -c . "$WORK/audit.missing" || true)

  # Pasta com mais de 3 arquivos aparece resumida
  awk '{ d=$0; sub(/\/[^\/]*$/, "", d); n[d]++; f[NR]=$0; dir[NR]=d }
       END { for (i=1;i<=NR;i++) { if (n[dir[i]]<=3) print f[i];
             else if (!shown[dir[i]]++) print dir[i] "/  (" n[dir[i]] " arquivos)" } }' \
      "$WORK/audit.missing" | while IFS= read -r l; do warn "  ? $l"; done
  (( A_FOUND == 0 )) && ok "  Nenhum arquivo ignorado ficou de fora"
  return 0
}

# Código que só existe nesta máquina. Define G_ISSUES
do_git_check() {
  local name dirty unpushed stashes
  G_ISSUES=0
  while IFS= read -r repo; do
    name="${repo#"$HOME"/}"
    if [[ -z "$(git -C "$repo" remote 2>/dev/null)" ]]; then
      bad "  $name: SEM remote (só existe neste Mac)"; G_ISSUES=$((G_ISSUES+1)); continue
    fi
    dirty=$(git -C "$repo" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    unpushed=$(git -C "$repo" log --branches --not --remotes --oneline 2>/dev/null | wc -l | tr -d ' ')
    stashes=$(git -C "$repo" stash list 2>/dev/null | wc -l | tr -d ' ')
    if (( dirty + unpushed + stashes > 0 )); then
      warn "  $name: $dirty alteração(ões) sem commit, $unpushed commit(s) sem push, $stashes stash(es)"
      G_ISSUES=$((G_ISSUES+1))
    fi
  done < <(find_repos_included)
  (( G_ISSUES == 0 )) && ok "  Todos os repositórios estão com tudo enviado"
}

do_check() {
  set +e
  local fails=0 warns=0 copies=0 hashes="" d f h age_h unique

  title "1/4  Cópias do backup"
  for d in "${BACKUP_DIRS[@]}"; do
    f="$d/$BACKUP_NAME"
    if [[ -f "$f" ]]; then
      h=$(shasum -a 256 "$f" | cut -d' ' -f1)
      age_h=$(( ($(date +%s) - $(mtime "$f")) / 3600 ))
      ok "  $d  (${age_h}h atrás)"
      copies=$((copies+1)); hashes+="$h"$'\n'
      (( age_h >= 24 )) && { warn "    backup com mais de 24h, considere rodar 'backup' de novo"; warns=$((warns+1)); }
    else
      bad "  $d  (não encontrado)"
    fi
  done
  unique=$(printf "%s" "$hashes" | sort -u | grep -c .)
  (( copies < MIN_COPIES )) && { bad "  Só $copies cópia(s), mínimo configurado: $MIN_COPIES"; fails=$((fails+1)); }
  (( unique > 1 )) && { bad "  As cópias são DIFERENTES entre si, rode 'backup' de novo"; fails=$((fails+1)); }

  title "2/4  Senha e conteúdo"
  decrypt && ok "  Backup abre com essa senha"
  do_verify
  (( V_MISSING + V_CHANGED > 0 )) && fails=$((fails+1))

  local undecided
  undecided=$(count_undecided)
  (( undecided > 0 )) && { warn "  $undecided repositório(s) novo(s) sem escolha: rode ./env-vault.sh repos"; warns=$((warns+1)); }

  title "3/4  Arquivos ignorados pelo git fora do backup"
  do_audit
  (( A_FOUND > 0 )) && warns=$((warns+1))

  title "4/4  Código que só existe neste Mac"
  do_git_check
  (( G_ISSUES > 0 )) && warns=$((warns+1))

  echo
  if (( fails > 0 )); then
    bad "NÃO formate ainda: $fails problema(s) no backup."
    exit 1
  elif (( warns > 0 )); then
    warn "Backup OK, mas revise os avisos acima antes de formatar."
  else
    ok "PRONTO PARA FORMATAR"
  fi
  cat <<'TXT'

Confirme manualmente:
  [ ] A senha do backup está salva no seu gerenciador de senhas
  [ ] O arquivo aparece em icloud.com → Drive → env-backup (upload concluído)
TXT
}

load_skips

# ---------- Comandos ---------------------------------------------------------
case "${1:-}" in
  check)            do_check ;;
  backup)           do_backup ;;
  restore)          do_restore ;;
  restore-in-place) do_restore_in_place ;;
  verify)           do_verify ;;
  audit)            do_audit ;;
  list)             find_envs ;;
  repos)
    if [[ "${2:-}" == "reset" ]]; then rm -f "$REPOS_FILE"; ok "Escolhas apagadas"; fi
    ask_repos
    [[ -f "$REPOS_FILE" ]] && { echo; grep -v '^#' "$REPOS_FILE"; } ;;
  *)                sed -n '3,17p' "$0"; exit 1 ;;
esac
