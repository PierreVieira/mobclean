---
title: Política de privacidad
updated: 2026-12-22
---

> **En resumen**
>
> - La app y el comando trabajan en tu Mac. Lo que encuentran se queda ahí: no recopilamos los nombres ni las rutas de tus proyectos y ramas, ni tu código.
> - La app envía a Google datos de uso, como cuántos análisis y limpiezas haces, e informes de fallos. Puedes desactivar ambos al abrirla por primera vez y en Ajustes. El comando no envía nada de eso.
> - Hablan con GitHub, con tu propio acceso, para saber qué pull requests se fusionaron y para buscar actualizaciones.
> - Si dejas que un agente de IA use mobclean, puede leer lo que mobclean encuentra y lo que hizo. Eso puede llegar a la empresa que opera el modelo del agente.
> - Este sitio cuenta las visitas sin usar cookies.
> - mobclean es de código abierto, así que puedes comprobar en el código lo que envía. La única parte cerrada es la biblioteca de Google Analytics, que la app mantiene lejos de tus archivos.

## Quiénes somos {#who}

mobclean es una herramienta gratuita y de código abierto hecha por **PI Software LTDA** (Quartel Enterprise, “nosotros”), que responde por los datos descritos aquí. Esta política cubre la app mobclean, el comando `mobclean` y el sitio mobclean.app. Sigue la Ley General de Protección de Datos de Brasil (Ley 13.709/2018, la LGPD).

## Lo que se queda en tu Mac {#mac}

Para encontrar lo que puede irse, mobclean lee tus carpetas de proyectos, worktrees de git, emuladores, simuladores, cachés de compilación y la lista de procesos en ejecución. El resultado se queda en tu Mac, y lo que guarda también. Las excepciones son los [datos de uso e informes de fallos](/privacy#usage) de la app, que puedes desactivar, y lo que lee un [agente de IA al que dejes usar mobclean](/privacy#agents).

mobclean guarda:

- **Historial:** lo que quitó cada limpieza, lo que se recuperó y lo que pidieron los agentes de IA, en `~/Library/Application Support/mobclean`.
- **Trabajo guardado:** los cambios sin commit de un worktree que quitó, como un commit en tu propio repositorio, en `refs/mobclean`.
- **Ajustes** de la app, como tus carpetas de proyectos.
- **Agentes de IA:** los que conectaste, y copias de sus ajustes, que pueden tener claves.
- **Token de GitHub**, solo si inicias sesión con el navegador: en el llavero de tu Mac.

## Lo que pasa por internet {#network}

- **GitHub:** mobclean consulta el estado de los pull requests de tus repositorios, con el GitHub CLI en el que ya iniciaste sesión o con el token que le diste. El acceso de la propia app solo pide leer pull requests.
- **Tus remotos de git:** antes de un análisis ejecuta `git fetch`, como harías tú, en los repositorios que elegiste.
- **Actualizaciones:** la app descarga de GitHub la lista de versiones y las versiones nuevas. Puedes desactivar la búsqueda automática en Ajustes.
- **Datos de uso e informes de fallos:** la app los envía a Google, como dice la sección [Datos de uso de la app](/privacy#usage).
- **Estos textos:** cuando abres esta política o los términos en la app o en el comando, pide la versión actual a mobclean.app. Sin conexión, muestra la última versión que descargó o la que trae.

GitHub trata esas solicitudes según su propia política, y cada servidor de git según la suya. Nosotros no las vemos. mobclean.app solo ve lo que cualquier sitio ve en una visita, descrito en [Este sitio](/privacy#site).

## Datos de uso de la app {#usage}

Para saber qué usa la gente y qué mejorar, la app cuenta lo que se hace en ella, con Google Analytics (Firebase). Cuando se cierra por un error, también informa de lo que falló. Ambos vienen activados y solo empiezan cuando terminas las primeras pantallas, donde puedes desactivarlos. El comando `mobclean` y `mobclean mcp` no lo hacen.

- **Lo que se cuenta:** cuándo se abre la app y cuándo terminas las primeras pantallas; los análisis, limpiezas y restauraciones, con cuántos elementos, cuánto tardó un análisis, un rango de tamaño y si funcionaron; qué tipos de agentes conectas y desconectas; y las solicitudes de agentes que se rechazaron o caducaron. Algunas elecciones van incluidas, como la frecuencia de los análisis y la forma de acceder a GitHub.
- **Informes de fallos:** al abrirse de nuevo, la app envía lo que falló con Firebase Crashlytics: en qué punto del código de mobclean se detuvo, el mensaje técnico del error, un número aleatorio de esta instalación, la memoria y el espacio en disco del Mac y la carpeta donde está la app. Si esa carpeta está dentro de tu carpeta personal, su ruta tiene tu nombre de usuario. Los mensajes de mobclean no tienen nombres ni rutas tuyos, pero uno que venga de macOS podría, en un caso raro, citar un archivo. Si desactivas el envío, los fallos posteriores se borran y no se envían. Un informe que ya esperaba conexión a internet aún puede enviarse.
- **Lo que no recopilamos:** tus archivos y código, los nombres y rutas de lo que mobclean encuentra, como proyectos, ramas y dispositivos, los tamaños exactos de los elementos y tu cuenta de GitHub.
- **Lo que añaden las bibliotecas de Google:** la versión de la app y de macOS, el modelo del Mac, el idioma, el lugar aproximado, calculado a partir de la dirección IP, y un número aleatorio de esta instalación, que distingue un Mac de otro, pero no dice quién eres.
- **Lejos de tus archivos:** la biblioteca de Google Analytics no es de código abierto. Se ejecuta en un programa aparte dentro de la app, en el sandbox de macOS, que no puede leer tus archivos ni el historial de mobclean. Solo recibe lo que la app le entrega.
- **En la propia app:** la biblioteca de los informes de fallos se ejecuta en ella, el único lugar que ve cuándo falla. Es de código abierto.
- **Cómo desactivarlos:** con el interruptor de la primera pantalla o en Ajustes > General, cuando quieras. Nada más cambia en la app.

Lo usamos solo para estadísticas y para corregir la app, no para publicidad, y no lo vendemos. La base es el interés legítimo (LGPD, art. 7, IX), y puedes oponerte desactivándolo. Google puede tratar estos datos fuera de Brasil, sobre todo en Estados Unidos, con las garantías del artículo 33 de la LGPD, y guarda los datos de cada evento 14 meses como máximo. Después, los informes de uso guardan solo totales. Los informes de fallos se guardan 90 días.

## Agentes de IA que conectas {#agents}

Los agentes de IA, como Claude Code, pueden usar mobclean mediante un servidor que se ejecuta en tu Mac, `mobclean mcp`. mobclean no conecta ninguno por su cuenta: lo haces tú, en Ajustes > Agentes, en la app, o en los ajustes del propio agente. El servidor no abre ningún puerto de red y no nos envía nada. La app cuenta los agentes conectados y sus solicitudes, como parte de los [datos de uso](/privacy#usage).

- **Lo que un agente puede leer:** el resultado de los análisis que hace, con nombres, rutas, ramas, pull requests, tamaños y motivos, y todo el historial, con lo que pidieron otros agentes. mobclean no te pregunta cada vez.
- **Adónde puede llegar:** a la empresa que opera el modelo del agente, según su política de privacidad. Nosotros no lo vemos ni lo controlamos. Lo mismo vale para un agente que ejecuta el comando `mobclean` por su cuenta.
- **Ajustes que la app edita:** cuando conectas, actualizas o desconectas un agente en la app, cambia solo las líneas de mobclean en los ajustes de ese agente, y te muestra las líneas antes de añadirlas. Los archivos son `~/.claude.json` (Claude Code), `~/.codex/config.toml` (Codex), `~/.gemini/config/mcp_config.json` (Antigravity) y `~/Library/Application Support/Claude/claude_desktop_config.json` (Claude Desktop). La app lee uno cuando pides conectar su agente y, mientras está conectado, cuando abres Ajustes > Agentes. Para saber qué agentes hay en tu Mac, solo comprueba si existen sus archivos, carpetas o apps.
- **Copias de esos ajustes:** antes de cambiar uno de esos archivos, la app guarda una copia en `agent-settings-copies`, en la carpeta de mobclean. La copia puede tener claves que estaban en el archivo, así que solo tu usuario del Mac puede leerla. La app conserva las 5 más nuevas de cada agente, incluso después de desconectarlo.
- **Lista de agentes:** los agentes que conectaste, tus carpetas de proyectos y los prefijos de los nombres de tus dispositivos, en `agents.json`, en la misma carpeta.
- **Solicitudes:** cuando un agente pide quitar algo o recuperarlo, el historial guarda qué agente fue, por cuántos elementos se te preguntó y cuántos aprobaste, y lo que se quitó sin preguntar. Si rechazas la solicitud o no respondes a tiempo, también queda ahí, con los nombres, rutas y tamaños de los elementos.
- **Quitar sin preguntar:** viene desactivado. Si lo activas, los agentes conectados pueden quitar elementos seguros sin preguntarte cada vez. Los elementos por revisar, y recuperar algo, siempre te esperan. La elección está solo en los ajustes de la app, y ninguna herramienta que mobclean da a un agente puede cambiarla. No limita a un agente que puede ejecutar comandos en tu Mac.

## Este sitio {#site}

- **Visitas:** usamos Google Analytics (Firebase) para contar visitas y clics, como una descarga o un comando copiado. Funciona con el consentimiento denegado: no guarda cookies y no te reconoce cuando vuelves. Google recibe la página, el navegador, el tipo de dispositivo y el país aproximado. No lo usamos para publicidad.
- **Velocidad:** Cloudflare, que aloja el sitio, mide las visitas y la velocidad de las páginas, con un script propio y sin cookies. Recibe la página, de dónde vienes, el navegador, los tiempos de carga y el país aproximado.
- **Tus elecciones:** el idioma y el tema que eliges se guardan solo en tu navegador.
- **Datos de conexión:** Cloudflare también trata datos como la dirección IP para entregar las páginas y protegerlas de ataques.

La base para contar visitas, medir la velocidad de las páginas y mantener seguro el sitio es el interés legítimo (LGPD, art. 7, IX). Google y Cloudflare pueden tratar estos datos fuera de Brasil, sobre todo en Estados Unidos, con las garantías del artículo 33 de la LGPD. No vendemos datos.

## Si nos escribes {#email}

Recibimos tu dirección y tu mensaje por Gmail, un servicio de Google, y los usamos solo para responderte y dar seguimiento a lo que pediste. Los guardamos mientras los necesitemos para eso. Si lo pides, los borramos.

La base es el interés legítimo (LGPD, art. 7, IX) y, en las solicitudes sobre tus datos, nuestra obligación legal de responder (art. 7, II). Google puede guardar estos datos fuera de Brasil, con las garantías del artículo 33 de la LGPD.

## Cómo borrarlo {#erase}

Antes, desconecta tus agentes en Ajustes > Agentes, para que la app quite sus líneas de los ajustes de ellos. Si configuraste alguno a mano, quita las líneas tú. Después, borrar la app y las carpetas `~/Library/Application Support/mobclean`, `~/Library/Containers/io.github.pierrevieira.mobclean.usage`, `~/Library/Caches/com.crashlytics.data/io.github.pierrevieira.mobclean` y `~/Library/Application Support/io.github.pierrevieira.mobclean` borra el historial, la lista de agentes, las copias de sus ajustes y los datos de uso e informes de fallos guardados en tu Mac. Para borrar solo una parte:

- **Historial:** borra `history.jsonl` en esa carpeta. Las solicitudes de los agentes se van con él, y mobclean ya no puede restaurar ni recrear lo que quitó antes.
- **Copias de los ajustes de los agentes:** borra `agent-settings-copies` en esa carpeta, después de desconectar tus agentes. Desconectar uno no borra sus copias, y guarda una más.
- **Datos de uso e informes de fallos:** desactívalos en Ajustes > General. La app borra entonces lo que no había enviado y olvida los números aleatorios de esta instalación. Para borrar también sus carpetas, cierra la app y borra `~/Library/Containers/io.github.pierrevieira.mobclean.usage`, `~/Library/Caches/com.crashlytics.data/io.github.pierrevieira.mobclean` y `~/Library/Application Support/io.github.pierrevieira.mobclean`.
- **Quitar sin preguntar:** desactívalo en Ajustes > Agentes. Para borrar todos los ajustes de la app, ciérrala y ejecuta `defaults delete io.github.pierrevieira.mobclean` en Terminal.
- **Lo que un agente ya leyó:** mobclean no puede borrarlo. Pídelo a la empresa que opera el modelo del agente.

En los ajustes de la app puedes dejar de usar el acceso a GitHub, y puedes revocarlo en GitHub cuando quieras. El trabajo guardado en `refs/mobclean` está en tus repositorios y tú decides si borrarlo. Para borrar las elecciones del sitio, borra sus datos en el navegador.

## Tus derechos {#rights}

Según la LGPD (art. 18), puedes preguntar si tratamos datos tuyos, verlos, corregirlos, pedir que se borren, oponerte a su uso y reclamar ante la Autoridad Nacional de Protección de Datos de Brasil (ANPD). Salvo que nos hayas escrito, no preguntamos quién eres, así que es posible que no podamos encontrar datos tuyos. Eso incluye los datos de uso e informes de fallos ya enviados: llevan el número aleatorio de una instalación, no tu nombre. La excepción es un informe de fallos con el nombre de usuario de tu Mac, cuando la app está dentro de tu carpeta personal. Desactivarlos detiene el envío, y lo enviado desaparece tras los plazos indicados arriba.

## Cambios y contacto {#contact}

Cuando esta política cambia, actualizamos la fecha de arriba. Todas las versiones anteriores quedan en el historial público del sitio, en GitHub.

Dudas sobre esta política o solicitudes sobre tus datos: [quare.software@gmail.com](mailto:quare.software@gmail.com). Para errores e ideas, [abre una issue en GitHub](https://github.com/PierreVieira/mobclean/issues), que es pública: no pongas datos personales en ella.
