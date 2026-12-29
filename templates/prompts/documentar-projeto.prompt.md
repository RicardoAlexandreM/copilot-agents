---
name: documentar-projeto
description: Gera ou atualiza com o Documentador a documentação do projeto em docs/projeto, separada em regras de negócio e parte técnica.
agent: documentador
argument-hint: "[item do backlog, pasta ou foco opcional]"
---
Gere ou atualize a documentação deste projeto como Documentador. Não altere código, testes nem configurações.

1. Leia `.github/copilot-agents/memoria/README.md` e `.github/copilot-agents/memoria/documentacao.md`.
2. Se o usuário informou um item do backlog, uma pasta ou um foco, documente apenas esse escopo.
3. Sem escopo informado:
   - com `Commit base` válido em `documentacao.md`, documente o que mudou desde ele (`git diff --stat <hash>..HEAD`) e mudanças não commitadas (`git status --short`) separadamente;
   - sem histórico Git, sem base registrada ou com base inutilizável, explique o motivo e faça a documentação completa a partir do estado atual.
4. Atualize em `docs/projeto/`:
   - **Parte de negócio** (`negocio/`): regras de negócio com IDs `RN-n` e funcionalidades do ponto de vista do usuário;
   - **Parte técnica** (`tecnico/`): arquitetura, componentes, APIs, modelo de dados e operação (build, execução, testes e configuração sem valores de segredos);
   - o índice `docs/projeto/README.md`, com uma linha no histórico de atualizações (data, itens e commit).
5. Separe o que foi confirmado no código ou na memória do que é hipótese; o que não puder ser confirmado vira pergunta em aberto.
6. Atualize `.github/copilot-agents/memoria/documentacao.md` com resumo, `Última atualização` (data de hoje), `Commit base` (hash de `HEAD`) e pendências. Nunca registre credenciais, tokens ou dados pessoais.

Termine com o resumo das seções atualizadas em cada parte, as pendências e o próximo agente a acionar (PO para o aceite de um item ou o dono de uma divergência encontrada).
