#!/bin/bash
# limpar-mac.sh — limpa arquivos temporários e lixo do macOS para liberar espaço.

set -u

uso() {
  cat <<'TXT'
limpar-mac — limpa arquivos temporários e lixo do macOS para liberar espaço.

Uso:
  limpar-mac              simula: mostra o que seria apagado (não apaga nada)
  limpar-mac --executar   apaga de verdade (pede confirmação)

Opções:
  --dev        inclui caches de desenvolvimento (npm, pnpm, Homebrew, Docker,
               Playwright, Cypress, Go). Eles são baixados de novo quando preciso.
  --ram        também libera memória RAM inativa (pede a senha de administrador)
  --sim        não pede confirmação (útil para agendar)
  --instalar   cria o comando 'limpar-mac', que funciona em qualquer pasta
TXT
}

EXECUTAR=0; DEV=0; RAM=0; SEM_PERGUNTA=0; INSTALAR=0

for arg in "$@"; do
  case "$arg" in
    --executar) EXECUTAR=1 ;;
    --dev)      DEV=1 ;;
    --ram)      RAM=1 ;;
    --sim)      SEM_PERGUNTA=1 ;;
    --instalar) INSTALAR=1 ;;
    -h|--help)  uso; exit 0 ;;
    *) echo "Opção desconhecida: $arg (use --help)"; exit 1 ;;
  esac
done

if [ "$(uname)" != "Darwin" ]; then
  echo "Este script é só para macOS."; exit 1
fi
if [ -z "${HOME:-}" ] || [ "$HOME" = "/" ]; then
  echo "Variável HOME inválida, abortando por segurança."; exit 1
fi

# ---------- Instalar o comando ------------------------------------------------
# Cria um atalho em ~/.local/bin apontando para este arquivo. Se a pasta do
# script mudar de lugar, rode --instalar de novo.
if [ "$INSTALAR" -eq 1 ]; then
  eu="$0"
  while [ -L "$eu" ]; do
    alvo=$(readlink "$eu")
    case "$alvo" in /*) eu="$alvo" ;; *) eu="$(dirname "$eu")/$alvo" ;; esac
  done
  eu="$(cd "$(dirname "$eu")" && pwd)/$(basename "$eu")"
  destino="$HOME/.local/bin"
  mkdir -p "$destino" && chmod +x "$eu" && ln -sf "$eu" "$destino/limpar-mac" ||
    { echo "Não consegui criar $destino/limpar-mac"; exit 1; }
  echo "Comando criado: $destino/limpar-mac → $eu"
  case ":$PATH:" in
    *":$destino:"*) echo "Pronto: rode 'limpar-mac' de qualquer pasta." ;;
    *)
      if ! grep -q "# >>> local-bin" "$HOME/.zshrc" 2>/dev/null; then
        printf '\n# >>> local-bin\nexport PATH="$HOME/.local/bin:$PATH"\n# <<< local-bin\n' >> "$HOME/.zshrc"
      fi
      echo "Abra um terminal novo (ou rode: exec zsh) e use 'limpar-mac' de qualquer pasta." ;;
  esac
  exit 0
fi

# ---------- Limpeza -----------------------------------------------------------
TOTAL_KB=0

# Caches de ferramentas de desenvolvimento que custam caro para refazer
# (navegadores do Playwright e do Cypress, compilação do Go). Só saem com --dev.
CACHES_DEV=(ms-playwright Cypress go-build)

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
# $1 = pasta, $2 = descrição, $3 (opcional) = só itens parados há mais de N dias,
# demais argumentos = nomes dentro da pasta que devem ser preservados
limpar_pasta() {
  local pasta="$1" nome="$2" dias="${3:-}" kb n
  [ $# -ge 3 ] && shift 3 || shift $#
  [ -d "$pasta" ] || return 0

  # Trava de segurança: só mexe dentro da sua pasta pessoal ou da pasta temporária.
  case "$pasta" in
    "$HOME"/?*|/private/var/folders/?*|/var/folders/?*) ;;
    *) echo "  Ignorado por segurança: $pasta"; return 0 ;;
  esac

  local filtro=(-mindepth 1 -maxdepth 1)
  for n in "$@"; do filtro+=(! -name "$n"); done
  # Sem leitura E sem alteração há N dias: não pega arquivo de app aberto
  [ -n "$dias" ] && filtro+=(-atime +"$dias" -mtime +"$dias")

  kb=$(find "$pasta" "${filtro[@]}" -exec du -sk {} + 2>/dev/null | awk '{s+=$1} END {print s+0}')
  kb=${kb:-0}
  TOTAL_KB=$((TOTAL_KB + kb))
  printf "  %-42s %10s\n" "$nome" "$(legivel "$kb")"

  if [ "$EXECUTAR" -eq 1 ]; then
    find "$pasta" "${filtro[@]}" -exec rm -rf {} + 2>/dev/null
  fi
  return 0
}

# Mostra os maiores itens de uma pasta (só na simulação, acima de 200 MB).
maiores() {
  [ "$EXECUTAR" -eq 0 ] && [ -d "$1" ] || return 0
  find "$1" -mindepth 1 -maxdepth 1 -exec du -sk {} + 2>/dev/null | sort -rn | head -n 5 |
    while read -r kb caminho; do
      [ "$kb" -ge 204800 ] && printf "      %-38s %10s\n" "$(basename "$caminho" | cut -c1-38)" "$(legivel "$kb")"
    done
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
limpar_pasta "$HOME/Library/Caches" "Caches dos aplicativos" "" "${CACHES_DEV[@]}"
maiores "$HOME/Library/Caches"
limpar_pasta "$HOME/Library/Logs"   "Logs e relatórios de erro"
limpar_pasta "$HOME/Library/Application Support/CrashReporter" "Relatórios de travamento"
if [ -n "${TMPDIR:-}" ]; then
  limpar_pasta "${TMPDIR%/}" "Temporários parados há 3+ dias" 3
fi

# Lixeira: esvaziada pelo Finder (o Terminal não tem permissão direta sobre ela).
LIXEIRA_KB=$(tamanho_kb "$HOME/.Trash"); LIXEIRA_KB=${LIXEIRA_KB:-0}
TOTAL_KB=$((TOTAL_KB + LIXEIRA_KB))
if [ "$EXECUTAR" -eq 1 ]; then
  printf "  %-42s " "Lixeira"
  if osascript -e 'with timeout of 60 seconds' -e 'tell application "Finder" to empty trash' -e 'end timeout' >/dev/null 2>&1; then
    echo "esvaziada"
  else
    echo "não esvaziou (libere o Terminal em Ajustes > Privacidade > Automação)"
  fi
elif [ "$LIXEIRA_KB" -gt 0 ]; then
  printf "  %-42s %10s\n" "Lixeira" "$(legivel "$LIXEIRA_KB")"
else
  printf "  %-42s %10s\n" "Lixeira" "(vazia ou sem permissão de leitura)"
fi

if [ "$DEV" -eq 1 ]; then
  echo
  echo "Desenvolvimento:"
  limpar_pasta "$HOME/.npm/_cacache" "Cache do npm"
  for n in "${CACHES_DEV[@]}"; do
    limpar_pasta "$HOME/Library/Caches/$n" "Cache: $n"
  done
  rodar "pnpm store prune"          pnpm store prune
  rodar "brew cleanup"              brew cleanup -s --prune=all
  rodar "Docker: cache de build"    docker builder prune -f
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
  if [ "$TOTAL_KB" -gt 512000 ] && [ "$GANHO_KB" -lt $((TOTAL_KB / 2)) ]; then
    echo "O macOS pode levar alguns minutos para devolver o resto (snapshots locais)."
  fi
else
  echo "Espaço que seria liberado: cerca de $(legivel "$TOTAL_KB")"
  EU="$0"; [ "$(basename "$0")" = limpar-mac ] && EU=limpar-mac
  [ "$DEV" -eq 0 ] && echo "Com caches de dev também:  $EU --dev"
  echo "Para limpar de verdade:    $EU --executar"
fi
echo
