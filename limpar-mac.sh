#!/bin/bash
# limpar-mac.sh — limpa arquivos temporários e lixo do macOS para liberar espaço.
#
# Uso:
#   ./limpar-mac.sh              simula: mostra o que seria apagado (não apaga nada)
#   ./limpar-mac.sh --executar   apaga de verdade (pede confirmação)
#
# Opções extras:
#   --dev   inclui caches de desenvolvimento (npm, pnpm, Homebrew)
#   --ram   também libera memória RAM inativa (pede a senha de administrador)
#   --sim   não pede confirmação (útil para agendar)

set -u

EXECUTAR=0; DEV=0; RAM=0; SEM_PERGUNTA=0

for arg in "$@"; do
  case "$arg" in
    --executar) EXECUTAR=1 ;;
    --dev)      DEV=1 ;;
    --ram)      RAM=1 ;;
    --sim)      SEM_PERGUNTA=1 ;;
    -h|--help)  sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Opção desconhecida: $arg (use --help)"; exit 1 ;;
  esac
done

if [ "$(uname)" != "Darwin" ]; then
  echo "Este script é só para macOS."; exit 1
fi
if [ -z "${HOME:-}" ] || [ "$HOME" = "/" ]; then
  echo "Variável HOME inválida, abortando por segurança."; exit 1
fi

TOTAL_KB=0

tamanho_kb() { du -sk "$1" 2>/dev/null | awk '{print $1+0}'; }

legivel() {
  awk -v kb="${1:-0}" 'BEGIN {
    if (kb >= 1048576) printf "%.1f GB", kb/1048576;
    else if (kb >= 1024) printf "%.0f MB", kb/1024;
    else printf "%d KB", kb;
  }'
}

livre_kb() { df -k "$HOME" | awk 'NR==2 {print $4}'; }

# Apaga o CONTEÚDO de uma pasta (a pasta em si continua existindo).
# $1 = pasta, $2 = descrição, $3 (opcional) = só itens sem uso há mais de N dias
limpar_pasta() {
  local pasta="$1" nome="$2" dias="${3:-}"
  [ -d "$pasta" ] || return 0

  # Trava de segurança: só mexe dentro da sua pasta pessoal ou da pasta temporária.
  case "$pasta" in
    "$HOME"/?*|/private/var/folders/?*|/var/folders/?*) ;;
    *) echo "  Ignorado por segurança: $pasta"; return 0 ;;
  esac

  local kb
  if [ -n "$dias" ]; then
    kb=$(find "$pasta" -mindepth 1 -maxdepth 1 -atime +"$dias" -exec du -sk {} + 2>/dev/null | awk '{s+=$1} END {print s+0}')
  else
    kb=$(tamanho_kb "$pasta")
  fi
  kb=${kb:-0}
  TOTAL_KB=$((TOTAL_KB + kb))
  printf "  %-42s %10s\n" "$nome" "$(legivel "$kb")"

  if [ "$EXECUTAR" -eq 1 ]; then
    if [ -n "$dias" ]; then
      find "$pasta" -mindepth 1 -maxdepth 1 -atime +"$dias" -exec rm -rf {} + 2>/dev/null
    else
      find "$pasta" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null
    fi
  fi
  return 0
}

# Roda um comando de limpeza de uma ferramenta, se ela estiver instalada.
rodar() {
  local nome="$1"; shift
  command -v "$1" >/dev/null 2>&1 || return 0
  if [ "$EXECUTAR" -eq 1 ]; then
    printf "  %-42s " "$nome"
    if "$@" >/dev/null 2>&1; then echo "ok"; else echo "falhou (ignorado)"; fi
  else
    printf "  %-42s %10s\n" "$nome" "(rodaria)"
  fi
}

echo
if [ "$EXECUTAR" -eq 1 ]; then
  echo "== Limpeza do Mac =="
  if [ "$SEM_PERGUNTA" -eq 0 ]; then
    echo "Feche os aplicativos abertos antes de continuar (principalmente navegadores)."
    printf "Apagar os arquivos temporários agora? (s/N) "
    read -r resposta
    case "$resposta" in s|S|sim|SIM|Sim) ;; *) echo "Cancelado."; exit 0 ;; esac
  fi
else
  echo "== SIMULAÇÃO: nada será apagado =="
fi
echo

ANTES_KB=$(livre_kb)

echo "Sistema:"
limpar_pasta "$HOME/Library/Caches" "Caches dos aplicativos"
limpar_pasta "$HOME/Library/Logs"   "Logs e relatórios de erro"
limpar_pasta "$HOME/Library/Application Support/CrashReporter" "Relatórios de travamento"
if [ -n "${TMPDIR:-}" ]; then
  limpar_pasta "${TMPDIR%/}" "Temporários sem uso há 3+ dias" 3
fi

# Lixeira: esvaziada pelo Finder (o Terminal não tem permissão direta sobre ela).
LIXEIRA_KB=$(tamanho_kb "$HOME/.Trash"); LIXEIRA_KB=${LIXEIRA_KB:-0}
TOTAL_KB=$((TOTAL_KB + LIXEIRA_KB))
if [ "$LIXEIRA_KB" -gt 0 ]; then
  printf "  %-42s %10s\n" "Lixeira" "$(legivel "$LIXEIRA_KB")"
else
  printf "  %-42s %10s\n" "Lixeira" "(vazia ou sem permissão de leitura)"
fi
if [ "$EXECUTAR" -eq 1 ]; then
  osascript -e 'tell application "Finder" to empty trash' >/dev/null 2>&1 || true
fi

if [ "$DEV" -eq 1 ]; then
  echo
  echo "Desenvolvimento:"
  limpar_pasta "$HOME/.npm/_cacache" "Cache do npm"
  rodar "pnpm store prune"  pnpm store prune
  rodar "brew cleanup"      brew cleanup -s
fi

if [ "$RAM" -eq 1 ]; then
  echo
  echo "Memória RAM:"
  if [ "$EXECUTAR" -eq 1 ]; then
    echo "  Liberando memória inativa (pode pedir sua senha)..."
    sudo purge && echo "  ok"
  else
    printf "  %-42s %10s\n" "sudo purge" "(rodaria)"
  fi
fi

echo
if [ "$EXECUTAR" -eq 1 ]; then
  sleep 1
  DEPOIS_KB=$(livre_kb)
  GANHO_KB=$((DEPOIS_KB - ANTES_KB)); [ "$GANHO_KB" -lt 0 ] && GANHO_KB=0
  echo "Pronto. Espaço liberado: $(legivel "$GANHO_KB")"
  echo "Espaço livre agora:      $(legivel "$DEPOIS_KB")"
else
  echo "Espaço que seria liberado: cerca de $(legivel "$TOTAL_KB")"
  echo "Para limpar de verdade:    $0 --executar"
fi
echo
