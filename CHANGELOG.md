# Changelog

Todas as mudanças relevantes do catálogo são registradas aqui. O projeto segue [versionamento semântico](https://semver.org/lang/pt-BR/): versão maior para mudanças incompatíveis no formato instalado, menor para novos recursos do catálogo e correção para ajustes de texto e correções.

## [1.2.0] - 2026-12-29

### Adicionado

- Seção `Formato da resposta` nos sete perfis: retorno conciso no chat, com resultado no início, evidências por `caminho:linha` e um formato próprio para cada papel.

### Atualização

- O `update` leva o novo formato aos perfis já instalados. Perfis com alterações locais continuam protegidos e só são substituídos com `-Force` e confirmação separada.

## [1.1.0] - 2026-12-29

### Adicionado

- Perfil `documentador`, único dono da documentação do projeto em `docs/projeto`, separada em parte de negócio (`negocio/`) e parte técnica (`tecnico/`), e da memória `documentacao.md`.
- Comando de chat `/documentar-projeto` para gerar ou atualizar a documentação.
- Modelos de documentação, criados somente com o perfil `documentador` e nunca sobrescritos por `install` ou `update`.
- O `update` lista os perfis do catálogo ainda não instalados no projeto.

### Alterado

- Fluxo passa a ser PO → TL → Dev → QA → Documentador → PO: o QA encaminha a aprovação ao Documentador e o PO só aceita itens documentados.
- Perfis `dev-backend` e `dev-frontend` não alteram `docs/projeto`; o índice da memória registra a nova propriedade.

### Atualização

- Projetos instalados na versão 1.0.0 não recebem o novo perfil pelo `update`. Para adicioná-lo: `install -Project <caminho> -Agent documentador`.
- O índice `memoria/README.md` existente não é sobrescrito; o `update` apenas informa que o modelo mudou e cria `documentacao.md` se ele não existir.

## [1.0.0] - 2026-12-28

### Adicionado

- Perfis `analista`, `po`, `tl`, `dev-backend`, `dev-frontend` e `qa` com responsabilidades, limites de edição e fluxo PO → TL → Dev → QA → PO.
- Comandos de chat `/analisar-projeto` (TL), `/iniciar-projeto` e `/estudar-tema` (Analista) como arquivos `.prompt.md`.
- Modelos de memória por projeto em `.github/copilot-agents/memoria`, com dono único por arquivo.
- Instalador `copilot-agents.ps1` com os comandos `list`, `install`, `status` e `update`, arquivo de controle com hashes SHA-256 (finais de linha normalizados) e preservação de conflitos e memória.
