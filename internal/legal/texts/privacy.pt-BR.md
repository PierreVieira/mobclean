---
title: Política de privacidade
updated: 2026-12-18
---

> **Em resumo**
>
> - O app e o comando trabalham no seu Mac. Eles não nos enviam nada: nem dados de uso, nem relatórios de falha, nem a lista do que você tem.
> - Eles falam com o GitHub, com o seu próprio acesso, para saber quais pull requests foram mesclados e para procurar atualizações.
> - Este site conta as visitas sem usar cookies.
> - O mobclean tem código aberto, então você pode conferir tudo isso no código.

## Quem somos {#who}

O mobclean é uma ferramenta gratuita e de código aberto feita pela **PI Software LTDA** (Quartel Enterprise, “nós”), que responde pelos dados descritos aqui. Esta política vale para o app mobclean, o comando `mobclean` e o site mobclean.app. Ela segue a Lei Geral de Proteção de Dados (Lei 13.709/2018, a LGPD).

## O que fica no seu Mac {#mac}

Para achar o que pode sair, o mobclean lê as suas pastas de projetos, worktrees do git, emuladores, simuladores, caches de build e a lista de processos em execução. O resultado fica no seu Mac. O que ele salva também:

- **Histórico:** o que cada limpeza removeu, em `~/Library/Application Support/mobclean`.
- **Trabalho salvo:** as mudanças sem commit de um worktree removido, como um commit no seu próprio repositório, em `refs/mobclean`.
- **Ajustes** do app, como as suas pastas de projetos.
- **Token do GitHub**, só se você entrar pelo navegador: nas Chaves do seu Mac.

## O que passa pela internet {#network}

- **GitHub:** o mobclean consulta o estado dos pull requests dos seus repositórios, pelo GitHub CLI em que você já entrou ou pelo token que você deu a ele. O acesso do próprio app só pede para ler pull requests.
- **Seus remotos git:** antes de uma análise ele roda `git fetch`, como você faria, nos repositórios que você escolheu.
- **Atualizações:** o app baixa do GitHub a lista de versões e as versões novas. Você desliga a busca automática nos Ajustes.
- **Estes textos:** quando você abre esta política ou os termos no app ou no comando, ele pede a versão atual ao mobclean.app. Sem internet, mostra a última versão que baixou ou a que veio com ele.

O GitHub trata esses pedidos conforme a política dele, e cada servidor git conforme a sua. Nós não os vemos. O mobclean.app só vê o que qualquer site vê em um acesso, descrito a seguir.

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

Apagar o app e a pasta `~/Library/Application Support/mobclean` apaga o histórico. Nos ajustes do app você deixa de usar o acesso ao GitHub, e pode revogá-lo no GitHub quando quiser. O trabalho salvo em `refs/mobclean` está nos seus repositórios, e é você quem decide apagá-lo. Para apagar as escolhas do site, limpe os dados dele no navegador.

## Seus direitos {#rights}

Pela LGPD (art. 18), você pode perguntar se tratamos dados seus, acessá-los, corrigi-los, pedir que sejam apagados, se opor ao uso e reclamar à Autoridade Nacional de Proteção de Dados (ANPD). A não ser que você tenha nos escrito, não guardamos nada que diga quem você é, então pode ser que não consigamos achar dados seus.

## Mudanças e contato {#contact}

Quando esta política muda, atualizamos a data no topo. Todas as versões anteriores ficam no histórico público do site, no GitHub.

Dúvidas sobre esta política ou pedidos sobre os seus dados: [quare.software@gmail.com](mailto:quare.software@gmail.com). Para erros e ideias, [abra uma issue no GitHub](https://github.com/PierreVieira/mobclean/issues), que é pública: não coloque dados pessoais nela.
