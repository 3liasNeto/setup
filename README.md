# setup

Configura o Mac do zero depois de formatar.

```
├── setup.sh       ← instala e configura o Mac (interativo)
├── apps.list      ← catálogo de apps e ferramentas, por grupo
├── config.sh      ← configurações (Git, dotfiles, versões)
├── limpar-mac.sh  ← libera espaço (caches, logs, lixeira)
└── lib.sh         ← funções compartilhadas
```

## Depois de formatar

```bash
./setup.sh
```

O setup faz todas as perguntas no começo e depois roda sozinho:

1. **O que fazer**: lista de etapas com caixas de marcar.
2. **Quais apps**: Recomendado, Personalizar (grupo a grupo), Tudo ou Igual à última vez.
3. **Git**: nome, e-mail e se a chave SSH terá senha.
4. Mostra o plano e pede confirmação.

No final ele oferece o login no GitHub e no Azure, mostra o que falhou
(com o comando para tentar de novo) e os passos manuais que sobraram.
Pode rodar de novo quantas vezes quiser: o que já existe é pulado.

| Comando                      | O que faz                                          |
|------------------------------|----------------------------------------------------|
| `./setup.sh --simular`       | mostra o que faria, sem instalar nem alterar nada  |
| `./setup.sh --sim`           | sem perguntas: últimas escolhas ou o recomendado   |
| `./setup.sh --etapa apps`    | roda só uma etapa (`--listar` mostra os nomes)     |
| `./setup.sh --listar`        | etapas e apps do catálogo                          |
| `./setup.sh --verbose`       | saída completa dos comandos na tela                |

O log de cada rodada fica em `~/Library/Logs/mac-setup/`.
As escolhas de apps ficam em `escolhas.list`: faça commit dele para o
próximo Mac já vir com a mesma seleção.

## Dia a dia

| Quando                       | Comando                                             |
|------------------------------|-----------------------------------------------------|
| Instalar um app novo         | adicione uma linha no `apps.list` e rode `./setup.sh --etapa apps` |
| Liberar espaço em disco      | `limpar-mac` (simula) e `limpar-mac --executar`, de qualquer pasta |
| Criar o comando `limpar-mac` | `./limpar-mac.sh --instalar` (o setup já faz isso na etapa do terminal) |
