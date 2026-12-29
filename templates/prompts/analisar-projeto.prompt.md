---
name: analisar-projeto
description: Analisa o projeto com o TL, registra arquitetura e diagnóstico priorizado e encaminha os achados aos donos, sem alterar código.
agent: tl
argument-hint: "[pasta ou foco opcional da análise]"
---
Analise este projeto como Tech Lead, seguindo as etapas abaixo. Não altere código, testes nem configurações. Se o usuário informou uma pasta ou foco, priorize-o sem ignorar riscos críticos.

## 1. Contexto e memória

1. Leia `.github/copilot-agents/memoria/README.md` e, em seguida, apenas `arquitetura.md`, `diagnostico.md` e os arquivos necessários.
2. Verifique se o repositório tem histórico Git (`git rev-parse --verify HEAD`).
   - Sem Git ou sem commits: informe a ausência de histórico, faça a análise completa e registre `Commit base: sem histórico`.
3. Se houver `Commit base` registrado, confirme que ele é utilizável (`git cat-file -e <hash>^{commit}` e `git merge-base --is-ancestor <hash> HEAD`).
   - Base válida: comece por `git diff --stat <hash>..HEAD` e `git log --oneline <hash>..HEAD` e aprofunde nos arquivos alterados.
   - Base inválida, inexistente ou fora do histórico atual: explique o motivo e analise o necessário a partir do estado atual.
4. Verifique mudanças não commitadas (`git status --short`) e trate-as separadamente das mudanças commitadas.

## 2. Mapeamento

Mapeie, com evidências `caminho:linha` ou caminho de arquivo:

- stack, linguagens, frameworks e versões declaradas;
- estrutura de pastas e módulos;
- negócio aparente (domínio, entidades, fluxos visíveis no código);
- arquitetura, componentes e integrações externas;
- back-end (por exemplo, Java/Spring Boot, wrapper Maven ou Gradle);
- front-end web;
- testes existentes, cobertura e ferramentas de qualidade, build e CI.

Execute build, testes ou medição de cobertura somente se as ferramentas estiverem disponíveis e o comando não alterar o ambiente. Não simule resultados: se não executar, registre como limitação.

## 3. Diagnóstico por papel

- Separe claramente **fatos** (com evidência), **hipóteses** (o que precisa ser confirmado) e **recomendações**.
- Liste os achados priorizados com ID, severidade (Crítico, Alto, Médio, Baixo), descrição, evidência e agente responsável (analista, po, dev-backend, dev-frontend ou qa).
- Se encontrar credenciais, tokens ou dados pessoais, registre apenas o local, nunca o valor.

## 4. Registro na memória

- Escreva somente em `arquitetura.md` e `diagnostico.md`, com resumo de até 15 linhas, `Última atualização` (data de hoje) e `Commit base` (hash de `HEAD` analisado).
- O que pertence a outros donos (negócio, backlog, back-end, front-end, qualidade) vai para a seção "Encaminhamentos para os donos" de `diagnostico.md`, com a evidência e o agente que deve registrar.

## 5. Resposta

Apresente um resumo com os principais achados por severidade, as limitações da análise e termine sugerindo: "Próximo passo: acione o agente PO para transformar o diagnóstico em backlog."
