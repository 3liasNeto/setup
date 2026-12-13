#!/usr/bin/env bash
# =============================================================================
#  azure-env.sh — salva os arquivos de segredo dos repos do trabalho no
#                 Azure Key Vault. Cada arquivo inteiro vira 1 secret.
#
#  Uso:
#    ./azure-env.sh init <vault> <resource-group> [região]   # cria o vault (1x)
#    ./azure-env.sh list                # mostra o que seria enviado
#    ./azure-env.sh save-all            # envia todos os repos de AZURE_REPOS
#    ./azure-env.sh save <trecho>       # envia só os repos que contêm <trecho>
#    ./azure-env.sh load-all            # baixa tudo de volta para os repos
#    ./azure-env.sh load-all --vault    # baixa para ~/vault/{repo}/ (não toca nos repos)
#
#  Configuração: AZURE_VAULT e AZURE_REPOS no config.sh
#  Requer: az login  +  papel "Key Vault Secrets Officer" no vault
# =============================================================================
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=config.sh
source "$DIR/config.sh"
# shellcheck source=lib.sh
source "$DIR/lib.sh"

MAX_BYTES=25000   # limite de tamanho de um secret no Key Vault (~25 KB)
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

usage() { sed -n '3,17p' "$0"; exit 1; }

need_az() {
  command -v az &>/dev/null || die "Instale o Azure CLI: brew install azure-cli"
  az account show &>/dev/null || die "Rode 'az login' primeiro"
}

need_repos() {
  [[ -n "$(azure_entries)" ]] || die "Nenhum repo em AZURE_REPOS no config.sh"
  [[ -n "$AZURE_VAULT" ]] || ! azure_entries | grep -qv '=' || die "Defina AZURE_VAULT no config.sh"
}

# Nome do secret: env-<repo>-<arquivo>-<hash curto> (só letras, números e hífen)
slug() { echo "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'; }
secret_name() { # $1=repo (rel. home)  $2=arquivo (rel. repo)
  local h
  h=$(printf '%s/%s' "$1" "$2" | shasum | cut -c1-6)
  echo "env-$(slug "$(basename "$1")" | cut -c1-50)-$(slug "$2" | cut -c1-50)-$h"
}

is_binary() { [[ "$(file -b --mime-encoding "$1")" == binary ]]; }

# ---------- Ações ------------------------------------------------------------
do_init() {
  local vault="${1:-}" rg="${2:-}" loc="${3:-brazilsouth}" me scope
  [[ -n "$vault" && -n "$rg" ]] || usage
  need_az
  echo "Criando resource group $rg ($loc)..."
  az group create --name "$rg" --location "$loc" --output none
  echo "Criando Key Vault $vault (autorização via RBAC)..."
  az keyvault create --name "$vault" --resource-group "$rg" --location "$loc" \
    --enable-rbac-authorization true --output none
  me=$(az ad signed-in-user show --query id -o tsv)
  scope=$(az keyvault show --name "$vault" --query id -o tsv)
  echo "Dando a você o papel 'Key Vault Secrets Officer'..."
  az role assignment create --role "Key Vault Secrets Officer" --assignee-object-id "$me" \
    --assignee-principal-type User --scope "$scope" --output none
  ok "Vault $vault pronto. A permissão pode levar alguns minutos para valer."
  echo "→ Coloque AZURE_VAULT=\"$vault\" no config.sh"
}

do_list() {
  local e repo vault f
  while IFS= read -r e; do
    repo=$(entry_path "$e"); vault=$(entry_vault "$e")
    echo -e "\n\033[1m$repo\033[0m → $vault"
    [[ -d "$HOME/$repo" ]] || { warn "  pasta não existe"; continue; }
    while IFS= read -r f; do echo "  • ${f#"$HOME/$repo"/}"; done < <(find_secret_files "$HOME/$repo")
  done < <(azure_entries)
}

save_repo() { # $1 = entrada do AZURE_REPOS
  local repo vault abs f rel name enc count=0
  repo=$(entry_path "$1"); vault=$(entry_vault "$1"); abs="$HOME/$repo"
  echo -e "\n\033[1m$repo\033[0m → $vault"
  [[ -d "$abs" ]] || { warn "  pasta não existe, pulando"; return 0; }
  while IFS= read -r f; do
    rel="${f#"$abs"/}"
    if (( $(wc -c < "$f") > MAX_BYTES )); then warn "  $rel: maior que 25 KB, pulado"; continue; fi
    enc=utf-8; is_binary "$f" && enc=base64            # keystores, .p12 etc.
    name=$(secret_name "$repo" "$rel")
    az keyvault secret set --vault-name "$vault" --name "$name" --file "$f" --encoding "$enc" \
      --tags envRepo="$repo" envFile="$rel" envEncoding="$enc" --output none
    echo "  • $rel"
    count=$((count+1))
  done < <(find_secret_files "$abs")
  ok "  $count arquivo(s) salvos"
}

do_save() { # $1 = filtro opcional
  local e found=0
  need_az; need_repos
  while IFS= read -r e; do
    [[ -n "${1:-}" && "$(entry_path "$e")" != *"$1"* ]] && continue
    save_repo "$e"; found=1
  done < <(azure_entries)
  (( found )) || die "Nenhum repo de AZURE_REPOS contém '${1:-}'"
}

do_load() {
  local to_vault=false vaults v name repo file enc dest tmp count=0
  [[ "${1:-}" == "--vault" ]] && to_vault=true
  need_az
  # vaults usados: o padrão + os específicos de cada repo
  vaults=$( { [[ -n "$AZURE_VAULT" ]] && echo "$AZURE_VAULT"
              while IFS= read -r e; do entry_vault "$e"; done < <(azure_entries); } | sort -u)
  [[ -n "$vaults" ]] || die "Defina AZURE_VAULT ou AZURE_REPOS no config.sh"

  for v in $vaults; do
    echo -e "\n\033[1m$v\033[0m"
    while IFS=$'\t' read -r name repo file enc; do
      [[ -z "$name" ]] && continue
      if $to_vault; then dest="$VAULT_DIR/$(strip_project_dir "$repo")/$file"
      else dest="$HOME/$repo/$file"; fi
      tmp="$WORK/$name"
      az keyvault secret download --vault-name "$v" --name "$name" --file "$tmp" --encoding "${enc:-utf-8}"
      mkdir -p "$(dirname "$dest")"
      if [[ -f "$dest" ]] && ! cmp -s "$tmp" "$dest"; then cp "$dest" "$dest.bak"; fi
      mv "$tmp" "$dest"; chmod 600 "$dest"
      echo "  • ${dest#"$HOME"/}"
      count=$((count+1))
    done < <(az keyvault secret list --vault-name "$v" \
               --query "[?tags.envFile!=null].[name, tags.envRepo, tags.envFile, tags.envEncoding]" -o tsv)
  done
  $to_vault && chmod 700 "$VAULT_DIR" 2>/dev/null
  ok "$count arquivo(s) restaurados (versões anteriores diferentes ficaram como .bak)"
}

# ---------- Comandos ---------------------------------------------------------
case "${1:-}" in
  init)     do_init "${2:-}" "${3:-}" "${4:-}" ;;
  list)     need_repos; do_list ;;
  save-all) do_save ;;
  save)     [[ -n "${2:-}" ]] || usage; do_save "$2" ;;
  load-all) do_load "${2:-}" ;;
  *)        usage ;;
esac
