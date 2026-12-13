# shellcheck shell=bash disable=SC2034
# =============================================================================
#  config.sh — TODAS as configurações ficam aqui.
#  O setup.sh lê este arquivo. Edite só ele.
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
