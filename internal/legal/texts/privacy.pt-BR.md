---
title: Política de privacidade
updated: 2026-12-22
---

> **Em resumo**
>
> - O app e o comando trabalham no seu Mac. O que eles encontram fica nele: não coletamos os nomes nem os caminhos dos seus projetos e branches, nem o seu código.
> - O app envia ao Google dados de uso, como quantas análises e limpezas você faz, e relatórios de falha. Você pode desligar os dois ao abrir o app pela primeira vez e nos Ajustes. O comando não envia nada disso.
> - Eles falam com o GitHub, com o seu próprio acesso, para saber quais pull requests foram mesclados e para procurar atualizações.
> - Se você deixar um agente de IA usar o mobclean, ele pode ler o que o mobclean encontra e o que ele fez. Isso pode ir para a empresa que opera o modelo do agente.
> - Este site conta as visitas sem usar cookies.
> - O mobclean tem código aberto, então você pode conferir no código o que ele envia. A única parte fechada é a biblioteca do Google Analytics, que o app mantém longe dos seus arquivos.

## Quem somos {#who}

O mobclean é uma ferramenta gratuita e de código aberto feita pela **PI Software LTDA** (Quartel Enterprise, “nós”), que responde pelos dados descritos aqui. Esta política vale para o app mobclean, o comando `mobclean` e o site mobclean.app. Ela segue a Lei Geral de Proteção de Dados (Lei 13.709/2018, a LGPD).

## O que fica no seu Mac {#mac}

Para achar o que pode sair, o mobclean lê as suas pastas de projetos, worktrees do git, emuladores, simuladores, caches de build e a lista de processos em execução. O resultado fica no seu Mac, e o que ele salva também. As exceções são os [dados de uso e relatórios de falha](/privacy#usage) do app, que você pode desligar, e o que lê um [agente de IA que você deixar usar o mobclean](/privacy#agents).

O mobclean salva:

- **Histórico:** o que cada limpeza removeu, o que foi trazido de volta e o que os agentes de IA pediram, em `~/Library/Application Support/mobclean`.
- **Trabalho salvo:** as mudanças sem commit de um worktree removido, como um commit no seu próprio repositório, em `refs/mobclean`.
- **Ajustes** do app, como as suas pastas de projetos.
- **Agentes de IA:** os que você conectou, e cópias dos ajustes deles, que podem ter chaves.
- **Token do GitHub**, só se você entrar pelo navegador: nas Chaves do seu Mac.

## O que passa pela internet {#network}

- **GitHub:** o mobclean consulta o estado dos pull requests dos seus repositórios, pelo GitHub CLI em que você já entrou ou pelo token que você deu a ele. O acesso do próprio app só pede para ler pull requests.
- **Seus remotos git:** antes de uma análise ele roda `git fetch`, como você faria, nos repositórios que você escolheu.
- **Atualizações:** o app baixa do GitHub a lista de versões e as versões novas. Você desliga a busca automática nos Ajustes.
- **Dados de uso e relatórios de falha:** o app os envia ao Google, como diz a seção [Dados de uso do app](/privacy#usage).
- **Estes textos:** quando você abre esta política ou os termos no app ou no comando, ele pede a versão atual ao mobclean.app. Sem internet, mostra a última versão que baixou ou a que veio com ele.

O GitHub trata esses pedidos conforme a política dele, e cada servidor git conforme a sua. Nós não os vemos. O mobclean.app só vê o que qualquer site vê em um acesso, descrito em [Este site](/privacy#site).

## Dados de uso do app {#usage}

Para saber o que as pessoas usam e o que melhorar, o app conta o que é feito nele, pelo Google Analytics (Firebase). Quando ele fecha por causa de um erro, também relata o que falhou. Os dois vêm ligados e só começam depois que você termina as primeiras telas, onde dá para desligá-los. O comando `mobclean` e o `mobclean mcp` não fazem isso.

- **O que é contado:** quando o app abre e quando você termina as primeiras telas; as análises, limpezas e restaurações, com quantos itens, quanto tempo uma análise levou, uma faixa de tamanho e se deram certo; quais tipos de agentes você conecta e desconecta; e os pedidos de agentes que foram negados ou expiraram. Algumas escolhas vão junto, como a frequência das análises e o jeito de acessar o GitHub.
- **Relatórios de falha:** na abertura seguinte, o app envia o que falhou pelo Firebase Crashlytics: em que ponto do código do mobclean ele parou, a mensagem técnica do erro, um número aleatório desta instalação, a memória e o espaço em disco do Mac e a pasta em que o app está. Se essa pasta fica dentro da sua pasta pessoal, o caminho dela tem o seu nome de usuário. As mensagens do próprio mobclean não têm nomes nem caminhos seus, mas uma que venha do macOS pode, em um caso raro, citar um arquivo. Se você desligar o compartilhamento, as falhas a partir daí são apagadas, e não enviadas. Um relatório que já estava esperando a internet ainda pode ir.
- **O que não coletamos:** seus arquivos e código, os nomes e caminhos do que o mobclean encontra, como projetos, branches e dispositivos, os tamanhos exatos dos itens e a sua conta do GitHub.
- **O que as bibliotecas do Google acrescentam:** a versão do app e do macOS, o modelo do Mac, o idioma, o lugar aproximado, calculado pelo endereço IP, e um número aleatório desta instalação, que distingue um Mac de outro, mas não diz quem você é.
- **Longe dos seus arquivos:** a biblioteca do Google Analytics não tem código aberto. Ela roda em um programa separado dentro do app, no sandbox do macOS, que não consegue ler os seus arquivos nem o histórico do mobclean. Ela só recebe o que o app entrega.
- **No próprio app:** a biblioteca dos relatórios de falha roda nele, o único lugar que vê quando ele falha. Ela tem código aberto.
- **Como desligar:** no botão da primeira tela ou em Ajustes > Geral, quando quiser. Nada mais muda no app.

Usamos isso só para estatísticas e para corrigir o app, não para publicidade, e não vendemos. A base é o legítimo interesse (LGPD, art. 7º, IX), e você pode se opor desligando. O Google pode tratar esses dados fora do Brasil, principalmente nos Estados Unidos, com as garantias do artigo 33 da LGPD, e guarda os dados de cada evento por no máximo 14 meses. Depois disso, os relatórios de uso guardam só totais. Os relatórios de falha ficam guardados por 90 dias.

## Agentes de IA que você conecta {#agents}

Agentes de IA, como o Claude Code, podem usar o mobclean por um servidor que roda no seu Mac, o `mobclean mcp`. O mobclean não conecta nenhum por conta própria: quem faz isso é você, em Ajustes > Agentes, no app, ou nos ajustes do próprio agente. O servidor não abre nenhuma porta de rede e não nos envia nada. O app conta os agentes conectados e os pedidos deles, como parte dos [dados de uso](/privacy#usage).

- **O que um agente pode ler:** o resultado das análises que ele faz, com nomes, caminhos, branches, pull requests, tamanhos e motivos, e o histórico inteiro, com o que outros agentes pediram. O mobclean não pergunta a você a cada vez.
- **Para onde isso pode ir:** para a empresa que opera o modelo do agente, conforme a política de privacidade dela. Nós não vemos nem controlamos isso. O mesmo vale para um agente que roda o comando `mobclean` por conta própria.
- **Ajustes que o app edita:** quando você conecta, atualiza ou desconecta um agente no app, ele muda só as linhas do mobclean nos ajustes desse agente, e mostra as linhas antes de colocá-las. Os arquivos são `~/.claude.json` (Claude Code), `~/.codex/config.toml` (Codex), `~/.gemini/config/mcp_config.json` (Antigravity) e `~/Library/Application Support/Claude/claude_desktop_config.json` (Claude Desktop). O app lê um deles quando você pede para conectar o agente e, enquanto ele está conectado, quando você abre Ajustes > Agentes. Para saber quais agentes estão no seu Mac, ele só confere se os arquivos, pastas ou apps deles existem.
- **Cópias desses ajustes:** antes de mudar um desses arquivos, o app salva uma cópia em `agent-settings-copies`, na pasta do mobclean. A cópia pode ter chaves que estavam no arquivo, então só o seu usuário no Mac pode lê-la. O app guarda as 5 mais novas de cada agente, mesmo depois que você o desconecta.
- **Lista de agentes:** os agentes que você conectou, as suas pastas de projetos e os prefixos dos nomes dos seus dispositivos, em `agents.json`, na mesma pasta.
- **Pedidos:** quando um agente pede para remover algo ou trazer de volta, o histórico guarda qual agente foi, sobre quantos itens você foi perguntado e quantos aprovou, e o que saiu sem perguntar. Se você negar o pedido ou não responder a tempo, ele também fica lá, com os nomes, caminhos e tamanhos dos itens.
- **Remover sem perguntar:** vem desligado. Se você ligar, os agentes conectados podem remover itens seguros sem perguntar a cada vez. Itens para revisar, e trazer algo de volta, sempre esperam por você. A escolha fica só nos ajustes do app, e nenhuma ferramenta que o mobclean dá a um agente pode mudá-la. Ela não limita um agente que pode rodar comandos no seu Mac.

## Este site {#site}

- **Visitas:** usamos o Google Analytics (Firebase) para contar visitas e cliques, como um download ou um comando copiado. Ele roda com o consentimento negado: não salva cookies e não reconhece você quando volta. O Google recebe a página, o navegador, o tipo de aparelho e o país aproximado. Não usamos isso para publicidade.
- **Velocidade:** a Cloudflare, que hospeda o site, mede as visitas e a velocidade das páginas, com um script próprio e sem cookies. Ela recebe a página, de onde você veio, o navegador, os tempos de carregamento e o país aproximado.
- **Suas escolhas:** o idioma e o tema que você escolhe ficam salvos só no seu navegador.
- **Dados de conexão:** a Cloudflare também trata dados como o endereço IP para entregar as páginas e protegê-las de ataques.

A base para contar visitas, medir a velocidade das páginas e manter o site seguro é o legítimo interesse (LGPD, art. 7º, IX). O Google e a Cloudflare podem tratar esses dados fora do Brasil, principalmente nos Estados Unidos, com as garantias do artigo 33 da LGPD. Não vendemos dados.

## Se você nos escrever {#email}

Recebemos o seu endereço e a sua mensagem pelo Gmail, um serviço do Google, e os usamos só para responder e acompanhar o que você pediu. Guardamos enquanto precisarmos deles para isso. Se você pedir, apagamos.

A base é o legítimo interesse (LGPD, art. 7º, IX) e, nos pedidos sobre os seus dados, a nossa obrigação legal de responder (art. 7º, II). O Google pode guardar esses dados fora do Brasil, com as garantias do artigo 33 da LGPD.

## Como apagar {#erase}

Antes, desconecte os seus agentes em Ajustes > Agentes, para o app tirar as linhas dele dos ajustes deles. Se você configurou algum à mão, tire as linhas você mesmo. Depois, apagar o app e as pastas `~/Library/Application Support/mobclean`, `~/Library/Containers/io.github.pierrevieira.mobclean.usage`, `~/Library/Caches/com.crashlytics.data/io.github.pierrevieira.mobclean` e `~/Library/Application Support/io.github.pierrevieira.mobclean` apaga o histórico, a lista de agentes, as cópias dos ajustes deles e os dados de uso e relatórios de falha guardados no seu Mac. Para apagar só uma parte:

- **Histórico:** apague `history.jsonl` nessa pasta. Os pedidos dos agentes vão junto, e o mobclean não consegue mais restaurar nem recriar o que removeu antes.
- **Cópias dos ajustes dos agentes:** apague `agent-settings-copies` nessa pasta, depois de desconectar os seus agentes. Desconectar um deles não apaga as cópias dele, e salva mais uma.
- **Dados de uso e relatórios de falha:** desligue em Ajustes > Geral. O app então apaga o que ainda não tinha enviado e esquece os números aleatórios desta instalação. Para apagar também as pastas deles, encerre o app e apague `~/Library/Containers/io.github.pierrevieira.mobclean.usage`, `~/Library/Caches/com.crashlytics.data/io.github.pierrevieira.mobclean` e `~/Library/Application Support/io.github.pierrevieira.mobclean`.
- **Remover sem perguntar:** desligue em Ajustes > Agentes. Para apagar todos os ajustes do app, encerre-o e rode `defaults delete io.github.pierrevieira.mobclean` no Terminal.
- **O que um agente já leu:** o mobclean não consegue apagar. Peça à empresa que opera o modelo do agente.

Nos ajustes do app você deixa de usar o acesso ao GitHub, e pode revogá-lo no GitHub quando quiser. O trabalho salvo em `refs/mobclean` está nos seus repositórios, e é você quem decide apagá-lo. Para apagar as escolhas do site, limpe os dados dele no navegador.

## Seus direitos {#rights}

Pela LGPD (art. 18), você pode perguntar se tratamos dados seus, acessá-los, corrigi-los, pedir que sejam apagados, se opor ao uso e reclamar à Autoridade Nacional de Proteção de Dados (ANPD). A não ser que você tenha nos escrito, não perguntamos quem você é, então pode ser que não consigamos achar dados seus. Isso vale para os dados de uso e relatórios de falha já enviados: eles levam o número aleatório de uma instalação, e não o seu nome. A exceção é um relatório de falha com o nome de usuário do seu Mac, quando o app está dentro da sua pasta pessoal. Desligar interrompe o envio, e o que foi enviado some depois dos prazos ditos acima.

## Mudanças e contato {#contact}

Quando esta política muda, atualizamos a data no topo. Todas as versões anteriores ficam no histórico público do site, no GitHub.

Dúvidas sobre esta política ou pedidos sobre os seus dados: [quare.software@gmail.com](mailto:quare.software@gmail.com). Para erros e ideias, [abra uma issue no GitHub](https://github.com/PierreVieira/mobclean/issues), que é pública: não coloque dados pessoais nela.
