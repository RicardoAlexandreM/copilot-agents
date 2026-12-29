---
name: estudar-tema
description: Estuda um tema com o Analista e registra resumo, fontes com data da consulta e recomendações na memória do projeto.
agent: analista
argument-hint: "[tema a estudar]"
---
Estude o tema indicado pelo usuário como Analista de negócio. Se nenhum tema foi informado, pergunte qual é. Não altere código, testes nem configurações.

1. Leia `.github/copilot-agents/memoria/README.md` e depois `estudos.md`.
2. Se já existir um estudo sobre o tema, reaproveite-o: informe o que já se sabe e pesquise apenas o que falta ou o que pode estar desatualizado.
3. Pesquise preferindo fontes oficiais e primárias. Não invente fontes. Se não houver acesso à web, diga isso e baseie-se apenas no repositório e no conhecimento prévio, marcando o conteúdo como não verificado.
4. Registre em `.github/copilot-agents/memoria/estudos.md` uma entrada com:
   - título do tema;
   - data da consulta (AAAA-MM-DD);
   - resumo objetivo;
   - fontes (URL ou documento);
   - recomendações para o projeto, separadas de fatos.
5. Atualize o resumo do arquivo, `Última atualização` e `Commit base`. Escreva somente na memória do Analista e nunca registre credenciais, tokens ou dados pessoais.

Termine com o resumo do estudo, as fontes usadas e o agente mais adequado para agir sobre as recomendações (PO, TL ou um Dev).
