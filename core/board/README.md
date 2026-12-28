# Quadro local do Relentless

O painel acompanha as issues de um ou mais projetos no navegador. A partir da versão 2.4.0, ele vem com o plugin do Claude Code e do Codex. O servidor roda no seu computador. Basta atualizar o plugin e abrir uma nova sessão, sem executar o bootstrap.

## Abrir no projeto

- **Claude Code** — digite `/relentless:board` na sessão do projeto.
- **Codex** — peça “Abra o painel local deste projeto com a skill board do Relentless”.
- **Terminal** — defina [`RELENTLESS_ROOT` para a instalação atual](../../README.md#getting-started) e rode o comando abaixo na pasta do projeto.

```sh
"$RELENTLESS_ROOT/core/scripts/board.sh"
```

O comando detecta o repositório pelo remote `origin` do Git (HTTPS ou SSH de github.com), verifica os pré-requisitos e abre o navegador. O painel exige Python 3.9+ e um navegador moderno. Para ver projetos reais, instale o [GitHub CLI](https://cli.github.com/) com suporte a `gh api --paginate --slurp`. Confira a conta com `gh auth status` e use `gh auth login` se necessário. A conta precisa de acesso de leitura às issues.

Sem `origin` compatível, informe o projeto com `--repo OWNER/REPO`. Repita a opção para alimentar o seletor. O painel abre no projeto selecionado na última visita se ele estiver na lista. Caso contrário, abre no primeiro repositório.

```sh
"$RELENTLESS_ROOT/core/scripts/board.sh" --repo OWNER/PROJETO --repo OWNER/OUTRO
```

Para experimentar sem GitHub, use `/relentless:board --demo` ou o comando abaixo. A simulação só usa dados em memória e funciona sem Git, GitHub CLI ou Cloud.

```sh
"$RELENTLESS_ROOT/core/scripts/board.sh" --demo
```

### Porta e encerramento

A porta padrão é [4782](http://127.0.0.1:4782/). Se ela estiver ocupada, o sistema escolhe outra porta livre. Use o endereço impresso no terminal. Para exigir uma porta específica, passe `--port 4783`. O comando falha se a porta indicada já estiver ocupada. Use `--port 0` para escolher uma porta livre desde o início.

Com `--no-browser`, abra o endereço exibido no mesmo computador. Para encerrar, pressione Ctrl+C no terminal do servidor ou interrompa a tarefa do painel na sessão do agente. Fechar a aba mantém o servidor disponível. A instalação do plugin não inicia processos por conta própria.

## Comentar e decidir no projeto local

Na pasta do projeto, abra o painel normalmente. **GitHub conectado** mostra a conta do `gh`. O painel habilita a escrita apenas para o repositório que corresponde ao `origin`. Os demais continuam em modo de leitura. Use `--read-only` para desabilitar todas as publicações. Se trocar de conta ou mudar o remote, reinicie o painel.

1. Clique em **Comentar** numa issue, escreva a mensagem e use **Publicar comentário**. A conversa aparece no GitHub e preserva todas as etiquetas, inclusive uma decisão pendente.
2. Em **Decisões**, abra uma issue com `human:pending` e `state:blocked` ou `state:review`. Escolha uma opção ou escreva a resposta. Quando não houver pedido estruturado, confira a descrição e os comentários e use o campo **Minha decisão**.
3. Revise o texto, a conta e a issue antes de **Confirmar decisão**. O painel verifica novamente o projeto, a conta e a pendência. A prévia vale uma vez por até cinco minutos. Depois de verificar a resposta no GitHub, o painel troca `human:pending` por `human:decided` e volta a issue para **A fazer**. Ela continua aberta. A confirmação não atesta QA, aceita ADR, aprova PR nem dispara um agente.
4. Se a resposta foi salva mas a atualização das etiquetas falhou, reabra a issue. **Revisar decisão registrada** permite conferir o texto e concluir com **Atualizar labels**, sem publicar a mesma resposta outra vez.

O GitHub controla quem pode comentar. Se existir `.relentless/config.json`, apenas a conta indicada em `decider.github` com permissão para editar etiquetas pode decidir. Uma configuração inválida impede decisões. Sem esse arquivo, o proprietário ou um administrador do repositório pode decidir. Uma pendência aberta por bot exige o fluxo separado do Cloud.

### Avisos na conversa

Com os hooks do plugin ativos e confiáveis, a primeira sessão principal do mesmo repositório que enviar um prompt ou concluir uma ferramenta Bash recebe o aviso. O agente recebe o link do comentário para conferir o contexto e as etiquetas antes de agir. O aviso não acorda uma sessão parada nem autoriza trabalho por conta própria. A entrega depende do suporte do cliente aos hooks e do mesmo diretório temporário local.

Em versões do Codex que não carregam hooks do plugin, o bootstrap inclui os avisos nos hooks de projeto gerenciados quando `layers.worktrees` ou `layers.review` está ativa. O projeto e os hooks precisam ser confiáveis no Codex. A escrita pelo painel funciona mesmo sem esses avisos.

O painel registra apenas o identificador derivado do repositório, o número da issue, o tipo de ação e o ID do comentário. Os registros ficam em uma pasta privada no diretório temporário do usuário e expiram em 24 horas. Uma falha no aviso não desfaz uma publicação.

## Comentários e decisões no Relentless Cloud

Para usar o modo Cloud em **um** projeto pessoal em vez da escrita local, selecione o repositório e fixe os IDs numéricos do proprietário e do bot que publica os pedidos. Verifique os dois IDs no GitHub antes de iniciar. O proprietário deve estar autenticado no `gh` e autorizado em `HUMAN_DECIDER_LOGINS` no Cloud.

```sh
"$RELENTLESS_ROOT/core/scripts/board.sh" \
  --repo OWNER/PLUGIN --repo OWNER/DOGFOOD \
  --cloud-decisions OWNER/DOGFOOD \
  --decider-id ID_DO_PROPRIETARIO --request-bot-id ID_DO_BOT
```

**Para conversar**, abra a issue e clique em **Comentar** no cabeçalho. O atalho leva ao campo **Adicionar comentário**, abaixo da conversa. **Publicar comentário** envia a mensagem pelo `gh` com a identificação de comentário. O texto aceita Markdown e até 4.000 caracteres. A ação mantém as labels e o estágio da issue, mesmo durante uma decisão pendente.

**Para decidir**, use a seção **Decisão pendente**.

1. Selecione o projeto do Cloud e abra **Decisões**. O painel verifica o pedido do bot em issues abertas com `human:pending` em `state:blocked` ou `state:review`. Escolha uma opção sugerida ou **Escrever minha decisão**. O texto livre admite 3.700 caracteres para caber com os marcadores de autoria no limite do Cloud. Clique em **Revisar decisão** para ler a prévia.
2. Confira a issue, a conta e a resposta. **Cancelar** mantém a pendência e o rascunho. **Confirmar decisão** registra a resposta pela conta do `gh`. O servidor verifica a mensagem, o autor e a solicitação antes de adicionar `human:decided`. Cada confirmação vale por cinco minutos e só pode ser usada uma vez.
3. O evento de label solicita a retomada. O Cloud remove `human:pending` ao retomar e controla as próximas etapas. A confirmação do GitHub não garante que a execução começou ou que a causa do bloqueio foi resolvida. O painel não muda `state:*`, aprovações, PRs ou políticas de merge.

O Cloud lê a mensagem mais recente do decisor. O painel pausa novos comentários nessa issue entre o registro da decisão e a retirada de `human:pending` pelo Cloud. Evite comentar pela mesma conta em outro cliente nesse intervalo. Se a resposta ficar salva sem a label, reabra a issue e confira a decisão já registrada. **Solicitar retomada** envia só a label. O painel recusa pedidos sem autoria verificada, alterações detectadas durante a confirmação e decisões que já tenham `human:decided`.

## O que testar

1. Em **Simulação**, clique em **Simular fluxo**. O servidor move uma issue a cada seis segundos por até seis etapas, sem chamar modelos. As abas visíveis atualizam a cada dois segundos. Abas em segundo plano consultam o estado ao voltar.
2. Abra a **#109** e escolha uma ordenação. A resposta fica nos comentários e a issue volta ao fluxo simulado. A escolha ilustra a liberação da issue e não configura a ordenação da interface. A simulação nunca responde a uma decisão sozinha.
3. Crie uma issue. Abra o cartão, faça um comentário e use **Mover para**. O painel permanece aberto e o **Histórico de etapas** mostra a mudança mais recente no topo, com responsável e horário local. Em outra janela, confira a mesma mudança. Uma ação sobre uma versão antiga do quadro recebe HTTP 409 e o cliente atualiza os dados.
4. Filtre por milestone ou tipo, use `/` para buscar e clique na estrela de uma issue para acompanhá-la. Em telas menores, abra a navegação pelo botão no canto superior esquerdo.
5. Escolha o repositório na barra superior. A interface entra no modo **GitHub**, limpa os filtros e lembra a seleção neste navegador. A simulação continua separada. Quando só há issues concluídas, elas aparecem em lista.
6. No modo **GitHub**, abra **Filtros → Só divergências**. O contador indica quantas issues do repositório têm divergências de estado. O filtro pode ser combinado com busca, milestone e tipo. Abra uma issue com o triângulo âmbar para ver a causa do aviso, as labels de estado e a coluna do quadro. O campo **Status no GitHub** mostra se a issue está aberta ou fechada e inclui o motivo de fechamento quando conhecido. A simulação não exibe esse filtro nem esses avisos.

## Limites e dados

- A simulação vive na memória do processo. Reiniciar a simulação restaura os exemplos em todas as abas conectadas. Favoritos ficam no armazenamento local do navegador, separados por fonte e projeto.
- O servidor limita a leitura aos repositórios indicados ao iniciar. Cada um tem seu próprio cache. A troca de repositório em uma aba não muda a seleção nas outras abas abertas.
- Descrições e comentários aceitam Markdown, incluindo listas de tarefas, tabelas, links e blocos de código. A interface limpa o HTML antes de exibi-lo e substitui imagens por links para evitar requisições externas automáticas. Os módulos locais em `vendor/` são o [Marked 18.4.4](https://github.com/markedjs/marked) sob licença MIT e o [DOMPurify 3.5.2](https://github.com/cure53/DOMPurify) sob Apache-2.0, com as respectivas licenças no mesmo diretório.
- O navegador consulta o servidor local. Enquanto há uma aba ativa no modo GitHub, o servidor compartilha uma leitura paginada entre as abas, com intervalo mínimo de 20 segundos entre consultas automáticas. Atualizar manualmente força uma consulta quando a fonte está saudável. Se o GitHub falhar, o painel indica a falha, preserva a última leitura e aumenta o intervalo até 320 segundos.
- A consulta inclui issues abertas e fechadas e exclui pull requests. Uma issue fechada aparece em Concluído. Uma aberta sem um único estado válido aparece em Sem estado. A atividade real usa a atualização de cada issue e as alterações observadas durante a sessão. A consulta completa prioriza simplicidade em projetos pequenos.
- O quadro sinaliza issues abertas com `state:done`, issues fechadas sem `state:done` e issues com mais de uma label `state:*`. Fechamentos marcados como `not_planned` ou `duplicate` dispensam `state:done`. Todas as issues fechadas permanecem em Concluído. Se qualquer uma delas ainda tiver `human:pending`, o quadro mostra um aviso específico de que a pendência foi preservada, inclusive quando `human:decided` também está presente. A issue fechada fica fora da lista de Decisões e o painel não oferece retomada. O teste com a #180 reproduz a transição de aberta com `state:done` para fechada como `completed` com a mesma label. Ela permanece em Concluído e o aviso desaparece na atualização seguinte.
- O histórico individual usa os eventos de etiquetas `state:*`, fechamento e reabertura que o GitHub disponibiliza para a issue. A primeira etapa exibida é a primeira observada. A consulta ocorre ao abrir os detalhes e quando o quadro detecta alterações na issue aberta. Na simulação, as issues de exemplo já começam com um histórico ilustrativo e cada mudança posterior é registrada em memória.
- O tempo em cada etapa é o intervalo corrido entre a entrada e a mudança seguinte. O cabeçalho mostra o tempo desde a última entrada na etapa atual. O contador usa o relógio do navegador e continua após a conclusão. Comentários não reiniciam a contagem. Quando a issue retorna a uma etapa, **Tempo total por etapa** soma as passagens, incluindo a atual. Sem registro de entrada, o painel omite o contador.
- O processo só escuta em `127.0.0.1`. O navegador não recebe credenciais do GitHub. O token local e as verificações de origem protegem a comunicação pelo navegador. Outros processos na mesma máquina podem alcançar o servidor. Use em uma máquina confiável, sem túneis públicos, e mantenha a mesma conta do `gh` durante a sessão.
- Movimentos manuais ficam restritos à simulação. A decisão local confirmada devolve a issue para A fazer. No repositório habilitado com `--cloud-decisions`, o painel pode publicar comentários, registrar decisões confirmadas e adicionar `human:decided`. Os testes de escrita usam substitutos locais do GitHub.

## Testar

Na raiz do código-fonte do plugin, execute os comandos abaixo.

```sh
python3 -B -m unittest discover -s core/board -p 'test_*.py' -v
node --check core/board/app.js
node --check core/board/markdown.mjs
node --test core/board/test_stage_time.mjs
```

Os testes usam HTTP local e respostas simuladas do GitHub. Node é opcional para rodar o painel. Os comandos acima usam Node 22 para validar o JavaScript e testar o cálculo das durações.
