<!-- Metadatos de la versión, español. El workflow de release lee "What's new" para el appcast de
Sparkle; el resto es para la página de la versión, el README y una tienda, si la hay. -->

# Name

mobclean

# Subtitle

Libera el disco que los agentes de IA llenan en tu Mac

# Keywords

limpieza de disco, git worktree, Xcode, DerivedData, simulador, emulador Android, Gradle, agentes de IA

# Description

Los agentes de IA para código trabajan en un git worktree por tarea. En un proyecto móvil, cada
tarea también deja su propio build, a veces un emulador Android o un simulador iOS, y el
DerivedData de Xcode. Unas decenas de tareas después, el disco está lleno.

mobclean elimina lo que es seguro eliminar, con pruebas, y te muestra el resto:

- Decide por el pull request: un worktree se va cuando su PR se fusionó, también con squash.
- Sigue cada tarea hasta sus emuladores y simuladores.
- Limpia lo que dejan las herramientas móviles: DerivedData de proyectos que ya no existen,
  runtimes de simulador y DeviceSupport antiguos, versiones antiguas de Android Studio, versiones
  de Gradle que ningún proyecto usa.
- Encuentra las ramas que dejan las tareas terminadas, y borra solo las que elijas.
- Nunca elimina lo que está en uso, y guarda el trabajo sin commit antes de que un worktree se vaya.

La app vive en la barra de menús y trae el comando mobclean para la Terminal.

# What's new in 1.0.0

- La app mobclean: analiza y limpia desde la barra de menús, y ve cada elemento y su motivo en su ventana.
- El comando mobclean viene con la app, siempre en la misma versión.
- Ramas terminadas: las locales cuyo PR se fusionó, o que nadie toca desde hace meses, aparte de los tamaños. Tú eliges cuáles borrar, nunca en GitHub, y cada una se puede restaurar.
- Un historial de lo que se eliminó, para recuperar trabajo guardado y ramas borradas, y recrear emuladores y simuladores eliminados.
- Firmada y notarizada por Apple, y actualizada desde la propia app.
