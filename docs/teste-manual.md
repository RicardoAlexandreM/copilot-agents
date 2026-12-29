# Registro do teste manual

- **Data:** 2026-12-28
- **Cliente:** Visual Studio Code 1.151.1 no Windows, com GitHub Copilot Chat
- **Catálogo:** versão 1.0.0, instalado a partir do checkout local deste repositório
- **Projeto:** exemplo descartável e fictício em uma pasta temporária (`exemplo-copilot-agents`), sem dados reais: `pom.xml` Spring Boot, um `PedidoController` em Java, uma página `web/index.html` e um `README.md`, com dois commits locais

## Passos executados

1. `copilot-agents.ps1 install -Project <pasta temporária>\exemplo-copilot-agents` → código 0; seis perfis, três prompts, nove arquivos de memória e o arquivo de controle criados; commit local no projeto de exemplo.
2. Projeto aberto em uma nova janela do VS Code (File > New Window > Open Folder). O VS Code abriu a pasta em **Modo Restrito** (pasta não confiável).
3. No Chat, ambiente alterado de **Copilot** para **Local**.
4. Digitado `/an` no campo do chat, sem enviar.
5. Aberto o seletor de agentes.
6. Ambiente restaurado para **Copilot** e janela de teste fechada; o texto digitado não foi enviado.

## Resultados observados

| Verificação | Resultado |
|---|---|
| `/analisar-projeto` aparece como comando no ambiente Local | Sim, com a descrição "Analisa o projeto com o TL, registra arquitetura e diagnóstico priorizado..." |
| `/iniciar-projeto` aparece como comando no ambiente Local | Sim, com a descrição "Inicia o entendimento de negócio com o Analista e registra..." |
| Perfis no seletor de agentes | `analista`, `dev-backend`, `dev-frontend`, `po`, `qa` e `tl`, com as descrições do catálogo |
| Ambiente Copilot | Exibiu o aviso "1 customization needs an update to keep working" (Review Migrations), coerente com a documentação: arquivos `.prompt.md` funcionam apenas no ambiente Local |
| Execução de `/analisar-projeto` | **Não executada** |
| Execução de `/iniciar-projeto` | **Não executada** |
| Projeto de exemplo após o teste | `git status` limpo e `status` do instalador sem alterações |

## Bloqueio

Os dois comandos não foram executados porque a pasta estava em Modo Restrito: o seletor de modelos mostrava "Models, unavailable while in Restricted mode" e a barra de status mostrava "Copilot disabled". Para executar, é preciso confiar na pasta (Workspace Trust). Essa decisão de consentimento não foi tomada automaticamente durante o teste.

Portanto, a descoberta dos comandos e dos perfis foi verificada na interface do VS Code, mas o comportamento dos agentes ao executar `/analisar-projeto` e `/iniciar-projeto` (respostas, gravação de `arquitetura.md`, `diagnostico.md` e `negocio.md`, ausência de alterações de código) **não foi verificado manualmente**.

## Como concluir o teste

1. Crie um projeto de exemplo sem dados reais e instale o catálogo com `install`.
2. Abra a pasta no VS Code e escolha **Trust** quando o VS Code perguntar se confia nos autores.
3. No Chat, selecione o ambiente **Local**.
4. Execute `/analisar-projeto` e confira: análise com fatos, hipóteses e recomendações; gravação somente em `arquitetura.md` e `diagnostico.md`; nenhuma alteração de código (`git status`); sugestão final de acionar o PO.
5. Execute `/iniciar-projeto Loja fictícia de pedidos` e confira: registro de visão, público, regras, glossário, fluxos, premissas e perguntas em aberto somente em `negocio.md`; sugestão de acionar TL e PO.
6. Atualize este arquivo com os resultados observados.
