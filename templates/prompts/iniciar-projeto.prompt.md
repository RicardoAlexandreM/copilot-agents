---
name: iniciar-projeto
description: Inicia o entendimento de negócio com o Analista e registra visão, público, regras, glossário, fluxos, premissas e perguntas em aberto.
agent: analista
argument-hint: "[descrição da ideia ou do projeto]"
---
Conduza a iniciação deste projeto como Analista de negócio. Não altere código, testes nem configurações.

1. Leia `.github/copilot-agents/memoria/README.md` e depois `negocio.md` e `estudos.md`, se já tiverem conteúdo.
2. Use a descrição fornecida pelo usuário e, se houver código, o que for observável no repositório. Se faltar informação essencial, faça no máximo cinco perguntas objetivas antes de registrar; o que continuar sem resposta vira pergunta em aberto.
3. Registre em `.github/copilot-agents/memoria/negocio.md`:
   - visão do produto;
   - público e perfis de usuário (sem dados pessoais reais);
   - regras de negócio;
   - glossário;
   - fluxos principais;
   - premissas;
   - perguntas em aberto.
4. Separe fatos informados pelo usuário ou observados no repositório de hipóteses suas.
5. Mantenha o resumo de até 15 linhas, `Última atualização` com a data de hoje e `Commit base` (hash de `HEAD` ou "sem histórico").
6. Escreva somente na memória do Analista (`negocio.md` e, se fizer pesquisa, `estudos.md`). Nunca registre credenciais, tokens ou dados pessoais.

Termine com um resumo do que foi registrado, as perguntas em aberto e a sugestão: "Próximo passo: acione o agente TL para definir a arquitetura e o agente PO para montar o backlog."
