---
title: Política de privacidad
updated: 2026-12-18
---

> **En resumen**
>
> - La app y el comando trabajan en tu Mac. No nos envían nada: ni datos de uso, ni informes de fallos, ni la lista de lo que tienes.
> - Hablan con GitHub, con tu propio acceso, para saber qué pull requests se fusionaron y para buscar actualizaciones.
> - Este sitio cuenta las visitas sin usar cookies.
> - mobclean es de código abierto, así que puedes comprobar todo esto en el código.

## Quiénes somos {#who}

mobclean es una herramienta gratuita y de código abierto hecha por **PI Software LTDA** (Quartel Enterprise, “nosotros”), que responde por los datos descritos aquí. Esta política cubre la app mobclean, el comando `mobclean` y el sitio mobclean.app. Sigue la Ley General de Protección de Datos de Brasil (Ley 13.709/2018, la LGPD).

## Lo que se queda en tu Mac {#mac}

Para encontrar lo que puede irse, mobclean lee tus carpetas de proyectos, worktrees de git, emuladores, simuladores, cachés de compilación y la lista de procesos en ejecución. El resultado se queda en tu Mac. Lo que guarda también:

- **Historial:** lo que quitó cada limpieza, en `~/Library/Application Support/mobclean`.
- **Trabajo guardado:** los cambios sin commit de un worktree que quitó, como un commit en tu propio repositorio, en `refs/mobclean`.
- **Ajustes** de la app, como tus carpetas de proyectos.
- **Token de GitHub**, solo si inicias sesión con el navegador: en el llavero de tu Mac.

## Lo que pasa por internet {#network}

- **GitHub:** mobclean consulta el estado de los pull requests de tus repositorios, con el GitHub CLI en el que ya iniciaste sesión o con el token que le diste. El acceso de la propia app solo pide leer pull requests.
- **Tus remotos de git:** antes de un análisis ejecuta `git fetch`, como harías tú, en los repositorios que elegiste.
- **Actualizaciones:** la app descarga de GitHub la lista de versiones y las versiones nuevas. Puedes desactivar la búsqueda automática en Ajustes.
- **Estos textos:** cuando abres esta política o los términos en la app o en el comando, pide la versión actual a mobclean.app. Sin conexión, muestra la última versión que descargó o la que trae.

GitHub trata esas solicitudes según su propia política, y cada servidor de git según la suya. Nosotros no las vemos. mobclean.app solo ve lo que cualquier sitio ve en una visita, descrito a continuación.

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

Borrar la app y la carpeta `~/Library/Application Support/mobclean` borra el historial. En los ajustes de la app puedes dejar de usar el acceso a GitHub, y puedes revocarlo en GitHub cuando quieras. El trabajo guardado en `refs/mobclean` está en tus repositorios y tú decides si borrarlo. Para borrar las elecciones del sitio, borra sus datos en el navegador.

## Tus derechos {#rights}

Según la LGPD (art. 18), puedes preguntar si tratamos datos tuyos, verlos, corregirlos, pedir que se borren, oponerte a su uso y reclamar ante la Autoridad Nacional de Protección de Datos de Brasil (ANPD). Salvo que nos hayas escrito, no guardamos nada que diga quién eres, así que es posible que no podamos encontrar datos tuyos.

## Cambios y contacto {#contact}

Cuando esta política cambia, actualizamos la fecha de arriba. Todas las versiones anteriores quedan en el historial público del sitio, en GitHub.

Dudas sobre esta política o solicitudes sobre tus datos: [quare.software@gmail.com](mailto:quare.software@gmail.com). Para errores e ideas, [abre una issue en GitHub](https://github.com/PierreVieira/mobclean/issues), que es pública: no pongas datos personales en ella.
