# Memória do projeto

<!-- Índice estrutural instalado pelo copilot-agents. Os agentes apenas leem este arquivo; não registre conteúdo do projeto aqui. -->

Leia este índice primeiro e abra somente os arquivos necessários para a tarefa atual.

## Arquivos e donos

| Arquivo | Dono (único que escreve) | Conteúdo |
|---|---|---|
| negocio.md | analista | Visão, público, regras, glossário, fluxos, premissas e perguntas em aberto |
| estudos.md | analista | Estudos com resumo, fontes, data da consulta e recomendações |
| backlog.md | po | Épicos, histórias, tarefas, bugs, critérios de aceite e aceites |
| arquitetura.md | tl | Stack, estrutura, componentes, integrações e decisões técnicas |
| diagnostico.md | tl | Achados priorizados com severidade, evidência e agente responsável |
| backend.md | dev-backend | Contexto do back-end Java/Spring Boot e pendências técnicas |
| frontend.md | dev-frontend | Contexto do front-end web, acessibilidade e responsividade |
| qualidade.md | qa | Estratégia de testes, cobertura, validações e achados de qualidade |
| documentacao.md | documentador | Itens já documentados, commit base, divergências e pendências da documentação |
| `arquivo/<arquivo>-<ano>.md` | dono do arquivo de origem | Histórico arquivado quando o arquivo passar de cerca de 300 linhas |

## Regras de uso

- Todos os agentes podem ler qualquer arquivo; somente o dono escreve conteúdo no seu arquivo e nos arquivamentos dele.
- A documentação do projeto em `docs/projeto/` (parte de negócio em `negocio/` e parte técnica em `tecnico/`) pertence ao documentador; os demais agentes apenas leem.
- Fluxo: PO → TL → Dev → QA → Documentador → PO. Reprovação do QA volta ao Dev.
- Quem precisar alterar a área de outro agente registra um encaminhamento e pede que o dono seja acionado.
- Cada arquivo começa com um resumo de até 15 linhas, a data da última atualização e o commit base.
- Use referências no formato `caminho:linha` em vez de copiar trechos longos de código.
- Separe fatos (com evidência), hipóteses e recomendações.
- Nunca registre credenciais, tokens, chaves, senhas ou dados pessoais; descreva apenas que existem e onde devem ser protegidos.
