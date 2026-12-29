# copilot-agents

Catálogo de agentes de IA reutilizáveis para o GitHub Copilot, em português, com um instalador por projeto.

O catálogo instala seis perfis de agente, três comandos de chat e uma memória do projeto em Markdown, com um dono para cada arquivo. O instalador acompanha os arquivos gerenciados por SHA-256, preserva alterações locais e só atualiza com a sua confirmação.

## Conteúdo

### Perfis (`.github/agents`)

| Perfil | Papel | Escreve na memória |
|---|---|---|
| `analista` | Negócio e estudos com fontes e data da consulta | `negocio.md`, `estudos.md` |
| `po` | Backlog com épicos, histórias, tarefas, bugs e critérios de aceite; integrações opcionais somente se configuradas e autorizadas | `backlog.md` |
| `tl` | Arquitetura e diagnóstico priorizado com severidade, evidência e agente responsável | `arquitetura.md`, `diagnostico.md` |
| `dev-backend` | Java/Spring Boot, usando o wrapper Maven ou Gradle quando existir | `backend.md` |
| `dev-frontend` | Front-end web acessível e responsivo (sem Android ou iOS) | `frontend.md` |
| `qa` | Testes e dados de teste; achados Crítico/Alto/Médio/Baixo; não altera código de produção | `qualidade.md` |

Fluxo de trabalho: **PO → TL → Dev → QA → PO**. Uma reprovação do QA volta ao Dev; o PO só aceita um item com a evidência de aprovação do QA em `qualidade.md`. Ao concluir, o Dev termina com `Próximo passo: acione o agente QA para o item <ID>`.

### Comandos de chat (`.github/prompts`)

| Comando | Agente | O que faz |
|---|---|---|
| `/analisar-projeto` | `tl` | Mapeia stack, estrutura, negócio, arquitetura, back-end, front-end, testes, cobertura e ferramentas; separa fatos, hipóteses e recomendações; registra arquitetura e diagnóstico; não altera código; sugere acionar o PO |
| `/iniciar-projeto` | `analista` | Registra visão, público, regras, glossário, fluxos, premissas e perguntas em aberto; sugere TL e PO |
| `/estudar-tema` | `analista` | Reaproveita estudos existentes e registra resumo, fontes com data da consulta e recomendações |

Na análise, o TL parte do `Commit base` registrado: se for válido, examina primeiro o diff desde ele; mudanças não commitadas são tratadas à parte; sem histórico Git ou com base inutilizável, explica o motivo e analisa o necessário. O TL não delega a subagentes: grava apenas `arquitetura.md` e `diagnostico.md` e deixa encaminhamentos com evidências para os demais donos.

### Memória (`.github/copilot-agents/memoria`)

`README.md` (índice), `negocio.md`, `estudos.md`, `backlog.md`, `arquitetura.md`, `diagnostico.md`, `backend.md`, `frontend.md` e `qualidade.md`. Os modelos são instalados vazios, apenas com a estrutura.

- Todos os agentes leem começando pelo índice e abrem só o que precisam.
- Somente o dono escreve no seu arquivo; o índice é estrutural e não é editado pelos agentes.
- Cada arquivo tem resumo de até 15 linhas, data da última atualização, commit base e referências `caminho:linha`.
- Acima de cerca de 300 linhas, o dono arquiva o histórico em `memoria/arquivo/<arquivo>-<ano>.md`.
- Credenciais, tokens e dados pessoais nunca são registrados.

## Requisitos

- Windows PowerShell 5.1 ou PowerShell 7 ou mais recente.
- Git (obrigatório para `update`).
- VS Code com GitHub Copilot Chat para usar os agentes e os comandos.

## Instalação

```powershell
git clone https://github.com/RicardoAlexandreM/copilot-agents.git
cd copilot-agents
.\copilot-agents.ps1 list
.\copilot-agents.ps1 install -Project ..\meu-projeto
```

Se a política de execução bloquear scripts, use `powershell -ExecutionPolicy Bypass -File .\copilot-agents.ps1 <comando> ...` ou desbloqueie o arquivo com `Unblock-File .\copilot-agents.ps1`. O instalador não altera o perfil global do PowerShell.

Depois de instalar, revise e faça commit da pasta `.github` no seu projeto.

## Comandos

```text
copilot-agents.ps1 list
copilot-agents.ps1 install -Project <caminho> [-Agent <nomes>] [-Force]
copilot-agents.ps1 status  -Project <caminho>
copilot-agents.ps1 update  -Project <caminho> [-Check] [-Yes] [-Force]
```

| Comando | Comportamento |
|---|---|
| `list` | Mostra a versão, os perfis, os comandos de chat e os arquivos de memória do catálogo |
| `install` | Instala todos os perfis, ou só os indicados em `-Agent` (por exemplo, `-Agent po,tl`), sempre com os três comandos e toda a memória |
| `status` | Mostra versão, revisão de origem, data da instalação e o estado de cada arquivo gerenciado (`ok`, `modificado`, `ausente`) e da memória (`modelo`, `preenchida`, `ausente`) |
| `update` | Busca `origin/main`, mostra mudanças, bloqueios e notas do CHANGELOG e aplica somente com confirmação |

Códigos de saída: `0` sucesso (em `update -Check`, nenhuma atualização); `1` erro; `2` argumentos inválidos; `3` concluído com conflitos ou bloqueios preservados; `4` atualização cancelada; `10` `update -Check` encontrou atualização.

### Instalação e reinstalação

- Somente caminhos previstos sob `.github/agents`, `.github/prompts` e `.github/copilot-agents` são gravados. `.github/copilot-instructions.md` e outros arquivos nunca são tocados.
- Reinstalar é idempotente: arquivos sem mudança mantêm bytes e data de modificação, e ausências são restauradas.
- A memória existente nunca é sobrescrita; apenas arquivos de memória ausentes são criados.
- O arquivo de controle `.github/copilot-agents/copilot-agents.lock.json` registra versão, revisão de origem, data da instalação, perfis e hashes SHA-256 dos perfis e prompts gerenciados. A memória fica fora dele. Os hashes são calculados com finais de linha normalizados (CRLF → LF), para que a conversão automática do Git (`core.autocrlf`) não seja tratada como modificação.
- Se um perfil exigido por um comando não estiver instalado, o instalador orienta como instalá-lo.

### Conflitos

Um conflito é um arquivo do catálogo que já existia sem ser gerenciado ou que foi modificado depois da instalação.

- Por padrão, conflitos são preservados e listados (código `3`).
- `install -Force` mostra os conflitos e pede uma confirmação explícita antes de substituí-los. Sem a resposta `s`, nada é alterado.
- Um arquivo em conflito não é adotado no arquivo de controle sem essa confirmação.

### Atualização

```powershell
.\copilot-agents.ps1 update -Project ..\meu-projeto -Check   # 0 = atualizado, 10 = há atualização
.\copilot-agents.ps1 update -Project ..\meu-projeto          # pergunta "Deseja atualizar? [s/N]"
```

- `-Check` não grava no projeto nem altera o checkout do catálogo (apenas `git fetch` atualiza a referência `origin/main`).
- Sem aceite, nada é alterado no projeto nem no clone.
- `-Yes` pula apenas a pergunta `Deseja atualizar? [s/N]`.
- Arquivos modificados localmente só são substituídos com `-Force` e uma confirmação separada, que é pedida mesmo com `-Yes`.
- O `update` não adota arquivos não gerenciados; para isso use `install -Force`.
- O clone do catálogo precisa estar limpo, no branch `main` e apto a fast-forward. O script executa `git pull --ff-only`, confirma que o `HEAD` corresponde à revisão aprovada e só então chama o `copilot-agents.ps1` do próprio clone para aplicar o conteúdo dessa revisão. Nenhum script avulso é baixado e nenhum conteúdo remoto é executado diretamente.
- O subconjunto de perfis instalado é preservado. Arquivos de memória ausentes são criados; mudanças nos modelos de memória são apenas informadas, sem alterar a memória existente.
- Conteúdo bloqueado não é registrado como aplicado: o arquivo continua aparecendo como `modificado` no `status` e o `update -Check` continua indicando a pendência.

### Segurança das operações de arquivo

- Nomes de perfil e opções são validados contra uma lista permitida.
- Caminhos são canonicalizados; escapes da pasta do projeto, links simbólicos, junções e outros pontos de reanálise são recusados no destino, em seus ancestrais e na própria pasta do projeto. Pastas sincronizadas sob demanda (como o OneDrive com arquivos sob demanda) podem ser recusadas por esse motivo.
- Cada arquivo é gravado em um temporário exclusivo na mesma pasta e publicado de forma atômica. Um arquivo novo não substitui um destino que surgiu depois da validação, e um arquivo alterado durante a operação é preservado.
- O arquivo de controle é validado (esquema, versão, revisão, caminhos e hashes) antes de ser usado. No `install`, um controle inválido é ignorado e tudo que diverge do catálogo é tratado como conflito; o `update` recusa continuar.

## Uso no VS Code

Os arquivos `.prompt.md` funcionam como comandos `/` apenas em sessões do ambiente **Local** do chat do VS Code. A documentação do VS Code informa que o ambiente Local está depreciado e será removido em fevereiro de 2027.

1. Abra o projeto no VS Code e, no Chat, selecione o ambiente **Local**.
2. Digite `/analisar-projeto`, `/iniciar-projeto <descrição>` ou `/estudar-tema <tema>`.

Sem o ambiente Local, use o mesmo fluxo por conversa: selecione o agente no seletor de agentes (`tl` para análise, `analista` para iniciação e estudos) e peça, por exemplo, `Siga as instruções de .github/prompts/analisar-projeto.prompt.md`. Não há Skills equivalentes neste catálogo.

### Propriedade e limites

- As restrições de cada papel são instruções para o modelo, não controle de acesso. O Copilot não garante propriedade de arquivos por agente; revise os diffs antes de fazer commit.
- O catálogo não usa subagentes nem handoff automático: a passagem entre papéis é feita por encaminhamentos, e o Dev indica `Próximo passo: acione o agente QA para o item <ID>`.

### Economia de contexto

- Os agentes leem o índice da memória primeiro e abrem apenas os arquivos necessários.
- Resumos de até 15 linhas, referências `caminho:linha` em vez de trechos copiados e arquivamento acima de cerca de 300 linhas mantêm a memória curta.
- Na análise, o diff desde o `Commit base` é examinado antes do restante.
- Estudos existentes são reaproveitados antes de uma nova pesquisa.

## Versionamento

- `VERSION` contém a versão semântica do catálogo; `CHANGELOG.md` descreve cada versão.
- Versão maior: mudanças incompatíveis no formato instalado. Menor: novos perfis, comandos ou seções de memória. Correção: ajustes de texto e correções.
- O `update` mostra as notas do CHANGELOG posteriores à versão instalada.

## Extensão futura (Android e iOS)

O perfil `dev-frontend` cobre apenas web. Para apps móveis, adicione um perfil como `templates/agents/dev-mobile.agent.md`, um modelo `templates/memoria/mobile.md` com o mesmo padrão de dono único, uma linha no índice `templates/memoria/README.md` e uma entrada de versão menor no `CHANGELOG.md`. O instalador descobre perfis, prompts e modelos novos automaticamente; projetos existentes recebem o novo modelo de memória no `update` e podem instalar o novo perfil com `install -Agent dev-mobile`.

## Testes

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
```

Os testes rodam em diretórios temporários, com um remoto Git local simulado, e cobrem instalação vazia e existente, memória estrutural, reinstalação idempotente, conflitos, preservação da memória, `update -Check`, recusa e aceite, confirmação separada de `-Force`, nomes inválidos, escapes e junções, formato dos perfis e prompts e ausência de credenciais e dados pessoais. O registro do teste manual no VS Code está em [docs/teste-manual.md](docs/teste-manual.md).

## Estrutura do repositório

```text
copilot-agents.ps1      instalador
VERSION                 versão semântica do catálogo
CHANGELOG.md            histórico de versões
templates/agents/       perfis (.agent.md)
templates/prompts/      comandos de chat (.prompt.md)
templates/memoria/      modelos de memória
tests/Run-Tests.ps1     testes automatizados
docs/teste-manual.md    registro do teste manual
```

## Referências

- [Configuração de agentes personalizados — GitHub Docs](https://docs.github.com/en/copilot/reference/custom-agents-configuration)
- [Referência de arquivos de agentes — VS Code](https://code.visualstudio.com/docs/agents/reference/custom-agent-file-reference)
- [Arquivos de prompt — VS Code](https://code.visualstudio.com/docs/agent-customization/prompt-files)
