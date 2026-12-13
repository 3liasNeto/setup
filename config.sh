# shellcheck shell=bash disable=SC2034
# =============================================================================
#  config.sh — TODAS as configurações ficam aqui.
#  setup.sh e env-vault.sh leem este arquivo. Edite só ele.
# =============================================================================

# ---------- Pessoal ----------------------------------------------------------
GIT_NAME=""                # vazio = o setup pergunta (sugere o que já estiver no git)
GIT_EMAIL=""
DOTFILES_REPO=""           # usuário do GitHub (usa <user>/dotfiles) ou URL. Vazio = pula

# ---------- Versões ----------------------------------------------------------
NODE_MAJOR="24"            # asdf instala a última 24.x
GO_VERSION="latest"
JAVA_VERSION="21"          # Temurin LTS (usado também pelo apps.list)

# Plugins do Oh My Zsh (os que faltarem são adicionados ao seu .zshrc)
ZSH_PLUGINS=(git gh docker kubectl asdf zsh-autosuggestions zsh-syntax-highlighting)

# ---------- Projetos e arquivos de segredo -----------------------------------
# Pastas onde ficam seus repositórios
PROJECT_DIRS=("$HOME/Documents")

# Arquivos que entram no backup (padrões do find, um por item)
ENV_PATTERNS=(
  ".env" ".env.*" ".envrc"
  "local.properties"                       # Android: caminho do SDK + chaves
  "google-services.json"                   # Firebase Android
  "GoogleService-Info.plist"               # Firebase iOS
  "*.keystore" "*.jks"                     # assinatura Android (CRÍTICO)
  "*.p12" "*.p8"                           # certificados / chaves Apple
  "*.local.json"                           # configs locais (inclui .claude/settings.local.json)
)

# Arquivos que NUNCA entram (exemplos e templates vão pro git normalmente)
EXCLUDE_PATTERNS=("*.example" "*.sample" "*.template" "*.tpl" "*.dist")

# Pastas ignoradas na busca (dependências e builds)
PRUNE_DIRS=(node_modules .git vendor .venv venv Pods DerivedData .gradle .next .nuxt .turbo .nx dist worktrees)

# Padrões (regex) que o 'audit' não deve mais apontar. Ex: uploads de runtime
AUDIT_IGNORE=(
  "(^|/)quarantine/"        # RainBird-Portal: arquivos temporários do servidor
  "(^|/)public/pyodide/"   # studar: runtime Python baixado no build
)

# Arquivos/pastas fora dos projetos que também devem ir pro backup
# Ex: ("$HOME/keys" "$HOME/.android/debug.keystore")
EXTRA_PATHS=()

# ---------- Azure Key Vault (repos do trabalho) -------------------------------
# Repos listados aqui têm seus arquivos de segredo salvos no Key Vault
# pelo azure-env.sh (1 secret por arquivo, sem digitar nada linha a linha).
AZURE_VAULT=""             # vault padrão, ex: "kv-elias-dev"
AZURE_REPOS=(
  # "Documents/bornan/RainBird-Portal"
  # "Documents/bornan/rainbird-finance=kv-outro-vault"   # vault específico
)
AZURE_ONLY=true            # true = esses repos saem do backup do Google Drive

# ---------- Onde o backup é salvo --------------------------------------------
# O backup é copiado para TODOS os destinos disponíveis.
# Destino indisponível (pendrive desconectado, app não instalado) é pulado.
ICLOUD="$HOME/Library/Mobile Documents/com~apple~CloudDocs"
BACKUP_DIRS=(
  "$ICLOUD/env-backup"
  # "$HOME/Library/CloudStorage/GoogleDrive-SEU@EMAIL.com/Meu Drive/env-backup"
  # "/Volumes/NOME_DO_PENDRIVE/env-backup"
)
BACKUP_NAME="envs.tar.age"
MIN_COPIES=2               # o 'check' só libera a formatação com pelo menos N cópias

# Para onde o 'restore' extrai: vault/{repo}/...
VAULT_DIR="$HOME/vault"
