# Changelog

Todas as mudanças relevantes do catálogo são registradas aqui. O projeto segue [versionamento semântico](https://semver.org/lang/pt-BR/): versão maior para mudanças incompatíveis no formato instalado, menor para novos perfis, comandos ou campos de memória e correção para ajustes de texto e correções.

## [1.0.0] - 2026-12-28

### Adicionado

- Perfis `analista`, `po`, `tl`, `dev-backend`, `dev-frontend` e `qa` com responsabilidades, limites de edição e fluxo PO → TL → Dev → QA → PO.
- Comandos de chat `/analisar-projeto` (TL), `/iniciar-projeto` e `/estudar-tema` (Analista) como arquivos `.prompt.md`.
- Modelos de memória por projeto em `.github/copilot-agents/memoria`, com dono único por arquivo.
- Instalador `copilot-agents.ps1` com os comandos `list`, `install`, `status` e `update`, arquivo de controle com hashes SHA-256 (finais de linha normalizados) e preservação de conflitos e memória.
