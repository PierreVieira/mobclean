<!-- Metadados da versão, português do Brasil. O workflow de release lê "What's new" para o
appcast do Sparkle; o resto é para a página da versão, o README e uma loja, se houver. -->

# Name

mobclean

# Subtitle

Libere o disco que agentes de IA enchem no seu Mac

# Keywords

limpeza de disco, git worktree, Xcode, DerivedData, simulador, emulador Android, Gradle, agentes de IA

# Description

Agentes de IA para código trabalham num git worktree por tarefa. Num projeto mobile, cada tarefa
também deixa para trás seu próprio build, às vezes um emulador Android ou um simulador iOS, e o
DerivedData do Xcode. Algumas dezenas de tarefas depois, o disco está cheio.

O mobclean remove o que é comprovadamente seguro remover, e mostra o resto:

- Decide pelo pull request: um worktree sai quando o PR foi mergeado, inclusive com squash.
- Segue cada tarefa até os seus emuladores e simuladores.
- Limpa o que as ferramentas mobile deixam: DerivedData de projetos que não existem mais,
  runtimes de simulador e DeviceSupport antigos, versões antigas do Android Studio, versões do
  Gradle que nenhum projeto usa.
- Encontra os branches que as tarefas concluídas deixam, e apaga só os que você escolher.
- Nunca remove o que está em uso, e guarda o trabalho não commitado antes de um worktree sair.

O app fica na barra de menus e traz o comando mobclean para o Terminal.

# What's new in 1.0.0

- O app mobclean: escaneie e limpe pela barra de menus, e veja cada item e o motivo na janela.
- O comando mobclean vem com o app, sempre na mesma versão.
- Branches concluídos: os locais cujo PR foi mesclado, ou em que ninguém mexe há meses, listados à parte dos tamanhos. Você escolhe quais apagar, nunca no GitHub, e cada um pode ser restaurado.
- Um histórico do que foi removido, para trazer de volta trabalho salvo e branches apagados, e recriar emuladores e simuladores removidos.
- Assinado e notarizado pela Apple, e atualizado de dentro do app.
