# Changelog

Formato [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/), versionado
[semver](https://semver.org/lang/es/). Qué cuenta como major, minor y patch para este script está en
el [README](README.md#versionado-y-releases).

## [No publicado]

### Cambiado

- **Los mensajes de inicio y de cierre de cada sesión dicen por cuál va la corrida:**
  «== Sesion 2 de 9: 02-modelo.md […] ==» y «Cerrada sesion 2 de 9: 02-modelo.md (00:33:57).».
  Cuentan las sesiones de esa corrida, así que con `-StartFrom` el total es el de las que quedaban
  por correr.

### Corregido

- **Un Enter de más ya no contesta la pregunta siguiente.** Quedaba en el buffer del teclado y el
  menú que venía después lo tomaba como respuesta: al elegir «Seguir con» la versión instalada, la
  corrida cortaba con «No elegiste ninguna serie» sin dar tiempo a elegir, y en los menús de modelo y
  effort entraba el default. Ahora cada pregunta del runner descarta antes las teclas pendientes, con
  una pausa de 200 ms para alcanzar el segundo golpe de un Enter doble.

## [5.0.0] — 2026-12-22

### Cambiado

- **El runner ya no fija la versión del modelo.** `opus` y `sonnet` viajan tal cual a
  `claude --model`, y los resuelve el CLI a la última versión que conoce. Antes una tabla los
  traducía a un id completo, así que cada modelo nuevo obligaba a publicar una versión del runner. Lo
  mismo vale para la sesión del `CLAUDE.md` del instalador.

  Con esto, una serie que ya corría puede pasar a otro modelo al actualizar Claude Code. Por el
  criterio de este repo, eso es **major**. Los prompts y la configuración existentes sirven sin
  cambios.

  Según la documentación de Claude Code, los alias apuntan a Opus 5.6 y Sonnet 5.6 desde la 2.1.354:
  con un CLI anterior siguen en la 5.5.
- **El plan y los menús nombran la familia** («Opus», no «Opus 5.5»). La versión exacta se conoce
  recién cuando arranca la sesión.
- Los criterios de modelo y effort de la referencia del repo destino se escriben por familia.

### Agregado

- **`haiku`**, como el escalón más bajo: `haiku` < `sonnet` < `opus`. Vale en `-Model`, en la clave
  `model` del config, en la marca `modelo-sugerido` y en el `-Model` del instalador. Un runner
  anterior corta con un error si encuentra esa marca.
- **`-Unattended` imprime la versión exacta** con la que corre cada sesión, leída del evento `init`.
- **`tools/Measure-AliasModelo.ps1`**, la medición de los alias contra el CLI real, con la API falsa y
  sin gastar cuota.

### Notas

- Las mediciones del límite de 5 horas y del modo auto se repitieron contra la 2.1.351, con las mismas
  respuestas.

## [4.0.0] — 2026-11-29

### Cambiado

- **`sonnet` ahora es Sonnet 5.5 (`claude-sonnet-5-5`).** Desde la 2.1.284 es el Sonnet por defecto
  del CLI, y el runner seguía fijando `claude-sonnet-5`. Es el alias que usan `-Model`, la clave
  `model` del config, la marca `modelo-sugerido` y la sesión del `CLAUDE.md` del instalador, así
  que una serie que ya corría con `sonnet` pasa a correr con otro modelo. Por el criterio de este
  repo, eso es **major**.

  El criterio de modelo y effort de la referencia del repo destino ya no compara a Opus 5.5 contra
  Sonnet 5: la tabla sigue igual, con todo en `opus` y el trabajo graduado con el effort.

### Agregado

- **`-Unattended` frena la serie si la sesión no quedó en modo `auto`**, aunque devuelva `ok`.
  Desde la 2.1.323, cuando el modo auto no está disponible —apagado con `disableAutoMode`, o un
  modelo o una cuenta que no lo admiten—, `--permission-mode auto` no falla: la sesión arranca en
  `default` (Manual), sale con exit code 0 y deja un resultado que parece bueno, aunque no haya
  podido usar ninguna herramienta que pida permiso. El runner ahora lee el modo efectivo en el
  `permissionMode` del evento `init`, lo mira antes que el resultado, y corta diciendo en qué modo
  quedó. Un `init` sin ese campo también corta.
- **`tools/Measure-ModoAuto.ps1`**, la medición de ese comportamiento contra el CLI real, con la
  API falsa y sin gastar cuota. Devuelve error si alguna respuesta cambia.

### Notas

- La medición del límite de 5 horas se repitió contra la 2.1.332 y dio las mismas diez respuestas
  que contra la 2.1.229.
- Verificado por mutación: sin el chequeo de modo, los dos casos nuevos se ponen en rojo.

## [3.0.0] — 2026-09-24

### Cambiado

- **`opus` ahora es Opus 5.5 (`claude-opus-5-5`).** Es el alias que usan `-Model`, la clave `model`
  del config, la marca `modelo-sugerido` y la sesión del `CLAUDE.md` del instalador, así que es
  también el default de la corrida. El effort se sigue pasando siempre explícito, y eso importa
  acá: Opus 5.5 tiene `medium` como default propio, en vez de `high`, y un runner que lo omitiera
  habría bajado un nivel en silencio.

  Por el criterio de este repo, un default distinto es **major**.

- **Los criterios de modelo y effort se reescribieron para Opus 5.5, suponiendo una suscripción.**
  Todo va con `opus` y el trabajo se gradúa con el effort, un escalón más abajo que antes: `low`
  para repetir, `low`–`medium` para escribir, `medium`–`high` para juzgar, y `xhigh` sólo cuando
  `high` no alcanzó. Con poco effort Opus 5.5 resuelve más tareas que Sonnet 5, y en una suscripción
  una sesión que falla cuesta más que la cuota que ahorró. `sonnet` sigue siendo un valor válido, y
  la tabla se presenta como punto de partida, no como regla. La plantilla de prompt pasa a traer
  `opus` y `medium`.

## [2.2.0] — 2026-09-15

### Agregado

- **El andamiaje corre fuera de un repo git.** Hasta acá, una serie en una carpeta que no fuera un
  repo cortaba con `no esta dentro de un repo git`, y el instalador ni siquiera empezaba. Ahora la
  misma estructura funciona igual sin git; lo único que lo necesita de verdad es `-Worktree`.

  Lo que git resolvía solo era **dónde quedan paradas las sesiones**. No es un detalle: de esa
  carpeta dependen que el `CLAUDE.md` se cargue solo y que las rutas que citan los prompts
  resuelvan. Adentro de un repo sigue siendo la raíz del repo. Afuera sale, en orden, del nuevo
  parámetro `-WorkDir`, de la nueva clave `workDir` del `session-prompts.config.json`, o de una
  deducción a partir de dónde vive la raíz de series —con el andamiaje en `<X>\docs\session-prompts`
  es `<X>`, exactamente lo que devolvería `--show-toplevel`—.

  **Deducida se imprime, y al instalar se confirma.** Fuera de un repo, el instalador muestra dónde
  va a quedar el andamiaje y dónde van a correr las sesiones, y espera un `si` **antes de escribir
  el primer archivo**; si se contesta otra cosa, el destino queda intacto. Lo confirmado se escribe
  en el `workDir` del config del destino, que es donde el runner lo lee en cada corrida — no en la
  marca de versión, para que siga siendo una decisión del proyecto y se pueda cambiar sin
  reinstalar.

  Tres caminos no preguntan, y ninguno es una excepción a eso: `-WorkDir` explícito (pasarlo **es**
  la confirmación, y es la salida para uso no interactivo), una instalación que ya existe —el caso
  de `-Update`, donde la carpeta se confirmó la primera vez y además el instalador corre con su
  salida por un pipe—, y `-WhatIf`, que no toca nada.

- **La instalación central también encuentra las series fuera de un repo.** Un runner que vive
  afuera del proyecto buscaba `docs/session-prompts` desde la raíz que decía git, así que sin repo
  no encontraba nada. Ahora, cuando no hay repo, sube por el árbol de directorios probando las
  mismas cuatro rutas.

### Cambiado

- **`-Worktree` fuera de un repo corta con el motivo**, en vez de correr la serie sin el aislamiento
  que se pidió. Vale igual si viene de la clave `worktree` de la configuración, y el mensaje dice de
  cuál de las dos salió.
- **Al cerrar una serie fuera de un repo ya no se sugiere el `git commit`** de `series-estado.txt`.
  Imprimir un comando que no anda es la versión al revés del mismo problema que ese mensaje vino a
  resolver: ahí no quedó ninguna diferencia que explicar.

### Notas

- Verificado por mutación: elegir la carpeta en silencio, deducirla un nivel más arriba, dejar pasar
  `-Worktree`, seguir sugiriendo el `git commit` e instalar sin confirmar ponen en rojo los casos que
  corresponden.
- Nada cambia para una instalación que sí está en un repo: ahí no se deduce, no se avisa y el
  instalador sigue sin preguntar nada. Hay un caso de cada cosa que lo verifica.

## [2.1.2] — 2026-09-08

### Corregido

- **Todo comando que el runner imprime para copiar va entero.** Cuando una sesión pedía frenar, la
  línea era `Para retomar ahi: -StartFrom 3` — un fragmento, justo en el corte que no viste venir,
  que es el peor momento para acordarse de cómo se llamaba el parámetro de la ruta. Los dos cortes
  que el runner **planea de antemano** (la sesión marcada `automatico: no`) ya imprimían el comando
  completo; estaba al revés.

  Ahora los cinco cortes imprimen la línea entera: la sesión que pide frenar, la que no deja
  resultado, la que sale con exit code distinto de cero, y los dos de `automatico: no`.

  El comando lleva **los flags de modo de esa corrida** —`-Unattended`, `-ResumeWhen5HoursLimit`,
  `-MaxBudgetUsd`, `-Worktree` y sus opciones, `-ClaudeCommand`—. Sin ellos, la línea que se copia
  correría distinto de la que se cortó y nadie lo diría. Lo que **no** lleva es lo que, si falta, se
  pregunta al arrancar —modelo, effort, modo de permisos—: ahí no hay diferencia callada, hay una
  pregunta. Y la ruta de la serie va **absoluta**: adentro del loop el directorio de trabajo es otro,
  así que una ruta relativa se copiaba y no encontraba nada.

  Dos casos particulares. El corte por `automatico: no` imprime la línea **sin** `-Unattended`: esa
  sesión es justamente la que no puede correr sola. Y el corte por el límite de uso de 5 horas
  **sin** `-ResumeWhen5HoursLimit` imprime la línea **con** el flag: el comando que sirve ahí no es
  el que se acaba de cortar, es el que no se hubiera cortado.

### Agregado

- **La referencia del repo destino explica el tope de una llamada.** `templates/README.md` decía que
  lo que la sesión tenga que esperar lo espera adentro del turno, pero no decía que ninguna llamada
  puede pasar los diez minutos — y un comando que se pasa no devuelve tarde: lo matan a mitad de
  camino. El turno no tiene ese tope y puede encadenar llamadas, así que una verificación larga sí
  entra en la sesión; lo que no entra es en una sola llamada.

  Con las dos salidas, en orden: partirla en llamadas que entren —sólo si las partes verifican lo
  mismo que el todo, que no es el caso de una verificación cuyo resultado depende del orden o de un
  estado compartido—, y si no, marcar la sesión `automatico: no`. Con el porqué, que es lo que
  hacía falta para que no parezca una excusa: una sesión con alguien del otro lado no se muere
  cuando el modelo deja de llamar herramientas, así que puede esperar un proceso largo.

## [2.1.1] — 2026-09-07

### Corregido

- **El contrato de `-Unattended` ahora le dice a la sesión que su turno es toda la sesión.** Faltaba,
  y el agujero se vio en una corrida real: la sesión mandó la suite de integración al fondo, programó
  un despertador para volver en diez minutos, y cerró el turno con `result: "ok"` y un `reason` que
  decía *"en progreso, no listo para cerrar todavía"*. El turno terminaba ahí —el CLI le pide el
  resultado y cierra, y el proceso de fondo se muere con la sesión—, pero eso la sesión no lo sabía:
  el contrato le decía **cuándo** va cada valor y no le decía **dónde estaba parada**. La serie
  siguió sobre un working tree a medias, sin commit.

  El párrafo nuevo dice las cuatro cosas que hacían falta: que no hay un después, que lo que quede
  corriendo en segundo plano se muere con la sesión, que no programe despertadores ni se guarde
  trabajo para una segunda vuelta, y que un turno que no alcanza es `stop`.

  El runner **no** puede detectar esto por su cuenta, y no lo intenta: el `reason` se imprime y
  nunca se parsea —lo escribe un agente que estuvo leyendo el repo—, así que lo único que se puede
  hacer es que la sesión sepa dónde está. Viaja por `--append-system-prompt`, o sea que llega solo:
  **no hay que tocar ningún prompt** ni subir la marca `runner-requerido`.

- **Las tres versiones 2.0.x vuelven a linkear a su release desde el changelog.** El bloque de
  referencias al pie no se actualizaba desde la 1.7.0, así que los encabezados `[2.0.0]`, `[2.0.1]`
  y `[2.0.2]` se renderizaban como texto pelado.

## [2.1.0] — 2026-08-31

### Agregado

- **`-ResumeWhen5HoursLimit`: cuando una sesión se corta por el límite de uso de 5 horas, el runner
  espera a que venza y reanuda esa misma sesión.** Opt-in, y sólo válido junto con `-Unattended`:
  fuera de ese modo hay un humano del otro lado, que es quien decide si vale la pena esperar cinco
  horas. **Una sola espera por sesión**; si la sesión reanudada vuelve a chocar, la serie frena.

  El límite de 5 horas se reconoce por el evento `rate_limit_event` del stream, exigiendo
  `status: "rejected"` **y** `rateLimitType: "five_hour"`. No alcanza con el exit code ni con el
  evento de cierre: ahí el `terminal_reason` dice `api_error` y el `api_error_status` dice `429`,
  que es lo mismo que dicen el límite semanal, el de Opus y una sobrecarga del servidor — y ninguno
  de esos se destraba esperando. Se despierta en `resetsAt` **más cinco minutos**, porque el corte
  del lado del servidor no es exacto al segundo. Un vencimiento a más de seis horas no se espera:
  corta diciéndolo, en vez de dejar la serie dormida hasta mañana.

  La sesión reanudada recibe un prompt corto de continuación y **el mismo contrato**: sin volver a
  pasarle el `--json-schema` y el `--append-system-prompt` no dejaría resultado estructurado, y el
  semáforo la leería como una sesión colgada. La confirmación de `-Unattended` avisa las dos cosas
  que esto cuesta: que la máquina se queda esperando, y que `-MaxBudgetUsd` es un techo **por
  invocación**, así que una sesión que espera y reanuda puede gastar el doble.

- **Un límite de uso que corta una sesión se dice con todas las letras, sea cual sea.** Antes una
  sesión cortada por el límite semanal salía como un `exit 1` pelado, que manda a buscar un bug que
  no existe. Ahora se imprime cuál fue el límite —de 5 horas, semanal, semanal de Opus, de
  excedente— y cuándo vence. Pasa con `-ResumeWhen5HoursLimit` y sin él.

- **Un arnés propio para medir el CLI real, en `tools/`.** Una API falsa de Anthropic en loopback
  (`Start-FakeAnthropicApi.ps1`) y la medición que la maneja (`Measure-Limite5Horas.ps1`). Nada de
  lo que `-ResumeWhen5HoursLimit` asume estaba documentado, y esperar a quedarse sin cuota no es un
  método: el arnés reproduce el escenario completo —chocar contra el límite y reanudar— **sin gastar
  cuota**, y devuelve error si alguna de las respuestas medidas cambia. Sirve de alarma cuando sale
  una versión nueva del CLI. De las credenciales no anota nada: de `Authorization` guarda sólo si
  vino y con qué esquema.

- **Cuando una sesión de `-Unattended` sale con error y la serie se corta, el
  `claude --resume <id>` se repite en el mensaje del corte.** El id ya se imprimía al lanzar la
  sesión, pero entre ese renglón y el del error queda toda la salida de la sesión en el medio: para
  retomarla había que ir a buscarlo scrolleando. Los otros dos cortes de `-Unattended` —la sesión
  que pide frenar y la que no deja resultado— ya lo repetían.

- **Cuando el runner sí modifica `series-estado.txt`, imprime el `git commit` de esa única
  línea.** La marca se escribe *después* de que corrió la última sesión —o sea después del último
  commit de la serie—, así que no hay nada que se la lleve puesta y el cambio queda en el working
  tree. Eso no cambia —**el runner sigue sin commitear en el repo destino**, esa decisión es de
  quien lo mantiene—, pero ahora se dice, y el comando queda listo para copiar, acotado a ese
  archivo (nunca un `git commit -a`). Si no modificó nada, no aparece.

### Corregido

- **Cerrar una serie ya no deja un `series-estado.txt` modificado sólo en el espaciado.** Eran
  dos cosas juntas. La línea se escribía con **tres espacios fijos** antes del `# cerrada
  AAAA-MM-DD`, en vez de la columna que usa el resto del archivo; y se reescribía **aunque ya
  dijera exactamente eso**. La combinación pegaba justo en el caso normal: la última sesión de la
  serie la cierra ella misma, alineada, y comitea — y el runner, que corre después, volvía a
  escribir la misma línea corriendo el comentario. Quedaba una diferencia sin contenido, en cada
  serie que cerraba.

  Ahora la columna se copia del archivo, tomando la **más frecuente** y no la mayor (un nombre de
  serie largo empuja su propio `#` a la derecha sin ser por eso la convención); si el nombre no
  entra antes de esa columna el comentario se corre, nunca se recorta ni se pisa el nombre; y si
  la línea ya decía exactamente lo que se iba a escribir, **el archivo no se toca**.

## [2.0.2] — 2026-08-29

### Agregado

- **Actualizando desde una versión anterior a la 2.0.1, el instalador avisa que los acentos pueden
  salir rotos y que es sólo estético.** Ese caso no se puede arreglar —el que decodifica la salida
  del instalador es el runner que lanzó la actualización, y uno anterior a la 2.0.1 lee en la ANSI
  de Windows—, pero sí se puede saber: la versión de la que se viene está en la marca
  `.session-prompts-version` del destino. El aviso aparece sólo cuando las tres cosas pasan juntas
  (la consola no estaba en UTF-8, la salida está redirigida, y la versión previa es anterior a la
  2.0.1), va justo antes de la sesión que puede salir con acentos rotos, y es una línea.

## [2.0.1] — 2026-08-28

### Corregido

- **Los acentos de lo que escribe una sesión ya no se dibujan como mojibake en una consola que no
  esté en UTF-8.** Hasta acá, `[Console]::OutputEncoding` se fijaba **sólo** con `-Unattended` —el
  modo donde el resultado se parsea y un `reason` roto pasa en silencio—, así que una corrida
  normal, y sobre todo el informe de la sesión del `CLAUDE.md` que lanza el instalador, salían
  `ejecuci├³n` en una consola en cp437 o cp850. **Nada se corrompía**: los bytes que emite
  `claude.exe` son UTF-8 correcto y una tabla ANSI es una biyección byte↔carácter, así que lo
  único degradado era el dibujo — pero si la corrida se manda a un archivo, el mojibake queda
  escrito ahí.

  El arreglo va en **los dos** ejecutables, y hacía falta que fuera en los dos: **medido**, con el
  runner en la ANSI y el instalador en UTF-8 —que es exactamente el camino de `-Update`, donde el
  runner corre al instalador como proceso hijo y le lee la salida por un pipe— el texto sale roto
  igual, porque manda el proceso pegado a la consola.

  | runner | instalador | lo que se ve |
  | --- | --- | --- |
  | ANSI | ANSI | roto |
  | ANSI | UTF-8 | **roto igual** |
  | UTF-8 | ANSI | bien |
  | UTF-8 | UTF-8 | bien |

  Lo que **no** cambia: en `-Unattended` no poder fijar la codificación sigue siendo fatal y la
  corrida no arranca. En una corrida normal se intenta igual y, si el host no deja, sigue: ahí lo
  que está en juego es cómo se ve, no lo que se lee.

- **La consola vuelve como estaba** — los dos scripts la restauran al terminar, salgan por donde
  salgan. Antes el runner sólo la restauraba si llegaba al final del loop de sesiones, así que un
  `-Update` (que sale antes) la dejaba cambiada.

## [2.0.0] — 2026-08-28

**Sobre el número**: nada de esto rompe nada. Las series que ya existen corren igual, `-Unattended` es
opt-in, y las marcas nuevas sólo pesan adentro de ese modo — por la definición de major de este
repo, esto sería un minor. El major es una señal deliberada: el runner deja de ser sólo un
encadenador de sesiones interactivas.

### Agregado

- **Al terminar una corrida interactiva de más de una sesión, el runner avisa que existe
  `-Unattended`.** Va al final y una sola vez —por sesión sería hostigar, y en una corrida que
  falló sería lo último que querés leer—, y nombra lo que el modo cuesta (te quedás sin Remote
  Control mientras corre) y no sólo lo que ahorra. **Sin comando para copiar**: la serie que
  acaba de terminar no se vuelve a correr, así que lo único útil ahí es que el modo existe.

- **`-Unattended`: la serie corre sola, sin Remote Control y sin `/exit`.** Hasta acá, pasar de una
  sesión a la siguiente exigía que un humano cerrara la actual — cómodo desde el celular, pero
  imposible de dejar corriendo. Con `-Unattended` cada sesión se lanza con `claude -p` y **devuelve**
  si la serie puede seguir. Es **opt-in**, se confirma escribiendo `si`, y sin el parámetro no
  cambia nada del comportamiento de siempre.
  - **El contrato**: `{ "result": "ok" | "stop", "reason": "…" }`, pedido por
    `--append-system-prompt` y validado por `--json-schema`. Va por el system prompt y no por el
    README del repo destino a propósito: así llega siempre, sin depender de que el agente lea un
    archivo ni de que el autor del prompt se acuerde.
  - **La serie sigue sólo si se cumple todo**: exit code 0, resultado presente y parseable, y
    `result` en `ok`. Todo lo demás frena, **incluida la ausencia de resultado**. Medido: en
    headless el exit code vale 0 aunque el agente no haya podido hacer nada — el exit code
    responde "¿la corrida produjo un resultado?", no "¿el resultado es el que pedías?".
  - **Dos diagnósticos distintos**: *la sesión pidió frenar* (el mecanismo funcionando) y *la
    sesión no dejó resultado* (una sesión que se colgó o se fue por las ramas). El `reason` se
    imprime siempre, también cuando dice `ok`.
  - **El modo de permisos no se elige**: es `auto`. `-PermissionMode` o `-FullAuto` junto con
    `-Unattended` cortan, y un `permissionMode`/`fullAuto` del archivo de configuración se pisa
    diciéndolo.
  - **La consola muestra el stream de eventos** (`--output-format stream-json`), herramienta por
    herramienta: el dibujo de la TUI no viaja porque lo hace la TUI, que en `-p` no existe.
  - **`[Console]::OutputEncoding` se fija en UTF-8**, y se fija **antes de la primera línea que el
    script imprime**. El resultado vuelve por el stdout de un proceso nativo, y con otra
    codificación un `reason` con acentos se corrompe **en silencio**: el JSON parsea igual. Es la
    misma clase de falla que el escapado de argumentos, del otro lado del canal. El lugar importa,
    y está medido: el host de PowerShell se queda con el encoding que tenía cuando escribió por
    primera vez, así que fijarlo al lado del loop arregla la lectura y deja la **escritura** en la
    codificación vieja.
  - **Cada sesión se lanza con su `--session-id`**, y el runner lo imprime: las sesiones headless
    se guardan igual que las interactivas y se abren después con `claude --resume <id>`.

- **Dos marcas nuevas en el encabezado de los prompts**, las dos validadas siempre (una marca mal
  escrita corta, con o sin `-Unattended`) y exigidas sólo en ese modo:
  - `<!-- runner-requerido: 2.0 -->` — **obligatoria** para correr sin supervisión. Un repo con las
    plantillas de una versión anterior no tiene documentado el contrato del resultado, así que sus
    prompts no pueden cumplirlo aunque quieran.
  - `<!-- automatico: no | motivo -->` — **opcional**: esta sesión necesita un humano. La serie
    corre hasta la anterior y frena ahí, limpio, diciendo con qué `-StartFrom` seguir. Se detecta
    al arrancar: antes de la primera sesión ya sabés dónde va a parar.

- **`-MaxBudgetUsd`**: techo de gasto por sesión (`--max-budget-usd`), sólo con `-Unattended`. Sin
  nadie mirando, una sesión trabada puede correr sin límite. El valor viaja con punto decimal
  aunque la máquina use coma.

- **`-PermissionMode` elige el modo de permisos de la corrida, y `-Auto` es su atajo para el modo
  "Auto" de Claude Code Desktop.** El runner tenía dos escalones cableados —`--permission-mode
  acceptEdits` por defecto, `--dangerously-skip-permissions` con `-FullAuto`— y el CLI acepta
  seis modos: `acceptEdits`, `auto`, `bypassPermissions`, `manual`, `dontAsk`, `plan`. `auto`
  **no** es `acceptEdits`: es el modo donde el modelo decide cuándo pedir permiso, y no había
  forma de correr una serie así sin editar el script, que es justo lo que este producto no
  quiere. Ahora se pasan los seis tal cual, sin que el runner los interprete.
  - **El default no cambia**: sin parámetro sigue siendo `acceptEdits`.
  - También se fija por repo con la clave `permissionMode` en `session-prompts.config.json`.
  - **Pedir dos cosas a la vez corta.** `-FullAuto` junto con `-Auto` o con `-PermissionMode`, o
    las claves `fullAuto` y `permissionMode` juntas en el archivo, son una contradicción y no
    una precedencia silenciosa. `-Auto` con `-PermissionMode auto` sí se acepta: dicen lo mismo.
  - **El modo queda impreso** en el encabezado del plan, al lado del modelo y el effort.

- **El README arranca con un ejemplo de uso**, antes de la instalación: el pedido con el que se le
  encarga la serie a Claude, la lista de sesiones que devuelve, y la corrida en consola. La consola
  va como imagen (`docs/ejemplo-corrida.svg`) porque GitHub no renderiza colores en un bloque de
  código, y los colores son parte de lo que se muestra. La genera
  `docs/gen-ejemplo-corrida.ps1` desde una lista de líneas: **nada verifica que ese texto siga
  coincidiendo con lo que el runner imprime**, así que cambiar una cadena del script obliga a
  actualizar la lista y volver a correrlo.

### Corregido

- **Un prompt que no esté guardado en UTF-8 ahora corta la corrida, en vez de perder los acentos**
  en silencio. El runner lee los `.md` con `-Encoding UTF8` explícito; si el archivo está en la
  ANSI de Windows (cp1252, cp437), los bytes de los acentos no forman UTF-8 válido y .NET los
  reemplaza por `U+FFFD`: la sesión recibía `ejecuci<?>n` y **nada fallaba**. Medido: UTF-8 con y
  sin BOM, ASCII puro y UTF-16 **con** BOM se leen bien; cp1252 y cp437 pierden un carácter por
  acento. La detección no adivina — intenta decodificar en UTF-8 estricto, así que un archivo sin
  acentos nunca molesta —, y el UTF-16 sin BOM se detecta aparte por sus bytes NUL, porque pasaría
  la validación y se leería como basura. El error nombra cada archivo y da el comando para
  convertirlo. Se chequea **antes que nada**, incluso antes de las marcas.

- **Las marcas de los prompts no se leían en un repo cuyos `.md` estuvieran en CRLF**, y no se
  leían **en silencio**. El patrón terminaba en `[ \t]*$`, y `$` en modo multilínea matchea antes
  del `\n`: con fin de línea CRLF queda un `\r` en el medio que `[ \t]*` no come. Alcanza con que el
  repo destino no traiga `.gitattributes` —el caso normal, con el default de Git para Windows—
  para que **ninguna** marca aplicara: ni `modelo-sugerido`, ni `effort-sugerido`, ni las dos
  nuevas. Venía así desde que existen las marcas sugeridas. Hay un caso que escribe los prompts
  en CRLF explícito y verifica las cuatro.

- **La hora del log de `-Unattended` usaba el separador horario de la configuración regional.**
  En un formato de fecha custom, `:` no es un literal, y con otra configuración la hora salía con
  otro carácter. Ahora se formatea con `InvariantCulture`.

- **Un número que no está en el menú de series ya no se toma como una ruta.** Elegir la `[7]` cuando
  el menú tiene tres series no daba error: el texto caía en la rama de "ruta pegada a mano",
  `$PromptsPath` quedaba en `7`, el script seguía preguntando desde qué prompt empezar, el modelo y
  el effort, y recién después cortaba con `No existe la carpeta: 7`. Ahora corta ahí mismo,
  diciendo el rango válido (`El menu va de 1 a 3`). Los menús de modelo y de effort ya se
  comportaban así.
- **Un número de inicio posterior al último prompt corta antes de preguntar el modelo y el
  effort, y dice hasta dónde llega la serie.** Empezar desde el `9` una serie que termina en el
  `05` no deja nada para correr, pero eso se descubría tres preguntas después, y el error era
  `No hay prompts .md para ejecutar en <carpeta> (StartFrom = 9)` — el mismo texto que sale
  cuando la carpeta no tiene ningún prompt numerado, que se arregla de otra forma. Ahora corta
  apenas se contesta, con `No hay nada para correr desde el 9` y la línea que dice qué tiene la
  serie (`tiene 5 prompts y el ultimo es el 5: 05-cierre.md`). Que la carpeta no exista, o que no
  tenga prompts, también se avisa ahí: antes esperaba hasta después de los menús.
  - **Sin cambios en lo que se corre.** Un número de inicio que cae en un hueco sigue arrancando
    en el siguiente que exista: `-StartFrom 3` en una serie `01`, `02`, `05` corre el `05`.

- **Sin conexión, el chequeo de versión ya no reintenta con `gh`.** El chequeo diario le pide el
  último release a la API de GitHub con cinco segundos de paciencia, y si eso falla reintenta con
  `gh`, que va con la credencial del usuario. Ese reintento está para dos casos en los que el
  servidor **contestó** —repo privado, donde la API anónima devuelve 404, y límite de la API
  anónima, que devuelve 403—, pero se disparaba también cuando no había red, donde `gh` no puede
  saber nada que la API anónima no sepa. Y `gh` no tiene con qué acotarse: no hay flag de timeout.
  Medido contra una red que traga los paquetes, `gh api` tarda **21 segundos** (el timeout de SYN
  de Windows), así que el chequeo de cortesía pasaba de 5 segundos a **26**, en silencio, antes de
  mostrar el menú. Ahora el reintento se hace sólo si hubo respuesta HTTP.
  - **Sin red ninguna no cambia nada**: cuando el DNS falla al toque, el chequeo entero tarda 0,2
    segundos, antes y ahora. Lo que se arregla es la red *presente pero bloqueada* — un firewall
    corporativo, un portal cautivo, un proxy que traga los paquetes.
  - **El mismo criterio en las otras tres bajadas**: la del `.zip` del release en `-Update`, y las
    dos del instalador (averiguar el tag y bajar el `.zip`). En todas, `gh` queda reservado para
    cuando el servidor contestó.
  - **Sin cambios en lo que la corrida depende**: no poder chequear nunca fue un error y sigue sin
    serlo. La serie corre igual.

## [1.7.0] — 2026-08-19

### Cambiado

- **El `session-prompts.config.json` se valida entero antes de arrancar.** Hasta ahora el runner
  leía las claves que le interesaban y todo lo demás se ignoraba: un `"modelo"` donde va `"model"`,
  o un `"worktree": "true"` con el booleano entre comillas, no cambiaba nada visible — el script
  simplemente preguntaba el modelo, o corría sin aislar— y se descubría con media serie corrida
  donde no era. Ahora una clave desconocida o un valor del tipo equivocado **cortan**, nombrando
  todos los problemas juntos, sugiriendo la clave parecida (`'modelo'. Quisiste decir 'model'?`) y
  diciendo qué se esperaba (`true o false, sin comillas`). Es el mismo criterio que ya tenían las
  marcas `modelo-sugerido` y las líneas de `series-estado.txt`.
  - Las claves que empiezan con `_` siguen siendo comentarios y no se miran: es lo que le permite al
    archivo de ejemplo documentarse a sí mismo.
  - `null` sigue queriendo decir "no la fijo", en cualquier clave.
  - **Al actualizar:** si el `session-prompts.config.json` de un repo tiene una clave que el runner
    no reconoce, la próxima corrida corta y la nombra. Se arregla borrándola, corrigiéndola, o
    poniéndole un `_` adelante si era un comentario.
- **`-BaseBranch`, `-BranchPrefix` y `-WorktreeRoot` pasados sin `-Worktree` avisan que no se
  aplican**, en vez de no hacer nada. La corrida sigue igual: es exactamente lo que se pidió, pero
  quien los pasó creía que la serie iba a salir de esa rama.
- **`Install-SessionPrompts.ps1` con `-ReleaseZip` y `-FromRelease` a la vez dice cuál usa** y cuál
  ignora, con su valor. Son dos orígenes distintos y sólo se usa uno; elegir en silencio deja a quien
  lo corrió creyendo que instaló el release que nombró.

### Corregido

- **El menú de modelo y el de effort ya no abortan la corrida.** Sin `-Model` / `-Effort` y sin esas
  claves en `session-prompts.config.json` —que es como viene la plantilla, con las dos en `null`—, el
  script cortaba antes de mostrar el menú con `The variable cannot be validated because the value  is
  not a valid value for the Model variable`. PowerShell revalida el `ValidateSet` del parámetro en
  **cada** asignación a esa variable, y el script le asignaba el `''` que devuelve la resolución
  cuando no hay ni parámetro ni configuración. Ahora el valor se resuelve en una variable aparte y a
  `$Model` / `$Effort` sólo se le asigna un valor ya válido. Estaba desde la 1.0.0: todo repo que no
  fijara modelo y effort en su configuración no podía correr una serie a mano.
- Por el mismo motivo, **un modelo o un effort desconocido en la configuración ahora sí imprime su
  error** (`Modelo desconocido en la configuracion: 'gpt'`) en vez de morir con el mensaje de
  validación de PowerShell, que no dice de dónde salió el valor.
- **Cuando no hay ninguna serie que correr, el script corta ahí.** Si el menú no tiene nada que
  ofrecer —todas terminadas, o ninguna serie todavía— pregunta por una carpeta a mano; un Enter en
  esa pregunta dejaba la carpeta vacía y el script **seguía**: preguntaba modelo, preguntaba effort,
  y recién entonces moría con `No existe la carpeta: `, sin carpeta. Ahora dice
  `No elegiste ninguna carpeta` y termina.
- **`-StartFrom` negativo corta con un error** en vez de correr la serie entera desde el primer
  prompt. El menú sólo acepta dígitos, pero por parámetro entraba cualquier cosa: empezar en `-3` no
  es lo mismo que empezar en el primero, y hacerlo igual, sin decir nada, es justo lo que este
  script no hace.
- **`Install-SessionPrompts.ps1 -ClaudeCommand ''` ya no revienta al final.** El vacío ahora se
  toma como "no me lo pasaron" —el default `claude`—, igual que en el runner. Antes instalaba todo
  bien y después cortaba con un `Cannot validate argument on parameter 'Name'` de PowerShell,
  saliendo con código 1 sobre una instalación que en realidad había salido bien.

## [1.6.0] — 2026-08-19

### Cambiado

- **Una línea mal escrita en `series-estado.txt` ahora corta con un error**, diciendo en qué línea
  está y cuál es, en vez de ignorarse. Era el último lugar del script que degradaba en silencio: una
  serie mal anotada aparece como pendiente estando terminada —o al revés— y eso no se nota mirando
  el menú. Es el mismo criterio que ya tenían las marcas `modelo-sugerido` y `effort-sugerido`.
- Con eso, **un nombre de serie con espacios se detecta** en vez de leerse truncado:
  `terminada - mi serie` se tomaba como la serie `mi`, y nadie se enteraba.
- La validación corre al arrancar, no al abrir el menú: con `-PromptsPath` el menú no se abre, pero
  el archivo igual se reescribe al cerrar la serie.

### Corregido

- **Un checkout normal del repo destino ya no hace pasar el andamiaje por "modificado a mano".** El
  instalador reconoce lo que instaló comparando un hash contra el que dejó anotado en
  `.session-prompts-version`, y ese hash era de los **bytes**. Si el repo destino tiene
  `core.autocrlf=true` y no tiene `.gitattributes` —el default de Git for Windows— git reescribe los
  finales de línea al hacer checkout: el contenido es idéntico, el runner ni se entera (no lee el
  README), pero los bytes cambian. Verificado end to end: instalar, commitear y clonar alcanzaba
  para que la actualización siguiente cortara con `el runner del destino esta MODIFICADO` y
  `exit 2`, y para que el README dejara de actualizarse por `el destino ya tiene uno propio` —
  o sea, **en silencio**. Ahora el hash es del contenido con los finales de línea normalizados
  (y sin BOM), así que un cambio de checkout no cuenta como edición y una edición de verdad se
  sigue detectando igual.
- Las marcas que escribieron las versiones anteriores —hash de los bytes— se siguen aceptando, y la
  marca queda reescrita en el formato nuevo, que ahora dice `"hashDe": "contenido"`.

### Nota

- El formato no cambió. Los `series-estado.txt` que ya existen se leen sin una sola queja:
  verificado pasando dos archivos reales, de 2 y de 56 series, por el runner nuevo.

## [1.5.0] — 2026-08-18

### Cambiado

- **Bajar el release es el comportamiento por defecto cuando el instalador está solo.** Si
  `Install-SessionPrompts.ps1` no tiene el producto al lado —que es como queda cuando lo bajás por
  tu cuenta— no tiene de dónde instalar, así que baja el último release sin que se lo pidan, y lo
  dice. Con el producto al lado (un clon, o el release ya descomprimido) sigue instalando desde ahí,
  sin tocar la red. `-FromRelease` queda para pedir un tag distinto del último, o para forzar la
  descarga teniendo el producto al lado.
- El comando de instalación del README quedó en lo mínimo: sin `-FromRelease latest` y sin `-Repo`,
  que ya salía del directorio donde estés parado (o de cualquier subcarpeta del repo).

### Corregido

- El instalador caía a `gh` para averiguar el último release **aunque le hubieran apuntado a otro
  origen** con `SESSION_PROMPTS_RELEASES_URL`: terminaba instalando un release distinto del pedido,
  en silencio. Ahora ese fallback sólo corre cuando el origen es la API de GitHub, como ya hacía el
  runner. Lo encontró un test que empezó a fallar cuando se publicó el primer release de verdad.

## [1.4.1] — 2026-08-18

### Cambiado

- El [README](README.md) arranca con **cómo instalar**: el repo es público, así que la primera cosa
  que ve alguien que llega tiene que ser el comando que lo pone a andar. El contexto de de dónde
  salió el producto bajó a su propia sección.
- Los documentos ya no hablan de una etapa privada: la descarga es anónima. El fallback a `gh` que
  tienen el runner y el instalador queda por si el repo vuelve a ser privado, o para pasar el
  límite de la API anónima.
- Cuando no se puede averiguar cuál es el último release, el instalador ahora dice que **puede que
  todavía no haya ninguno publicado** —además de la posibilidad de que no haya conexión— y ofrece
  las dos salidas: `-FromRelease <tag>` y `-ReleaseZip <ruta>`.

## [1.4.0] — 2026-08-18

Hasta acá, instalar y actualizar necesitaba tener el clon del producto en la máquina. Ahora no.

### Agregado

- **`Install-SessionPrompts.ps1 -FromRelease [tag]`**: baja el release publicado en GitHub (el
  último, o el tag que se le pase), lo descomprime y **se re-ejecuta desde adentro** — la
  instalación la hace siempre la versión que se está instalando, así que el archivo que bajaste
  puede quedar viejo sin que importe. Alcanza con ese archivo suelto: no hace falta clonar nada.
  Con `-ReleaseZip <ruta>` instala desde un `.zip` ya bajado, sin tocar la red.
- **`Run-SessionPrompts.ps1 -Update`**: desde el repo donde ya está instalado, baja el release y lo
  instala con el instalador que viene adentro. Con `-SkipClaudeMd` no corre la sesión que pone al
  día el `CLAUDE.md`; con `-Force` pisa un runner que el instalador no reconozca como suyo.
- **Chequeo de versión al arrancar**: una vez por día, antes de cualquier menú, el runner mira si
  hay una versión nueva publicada y la **ofrece**. Nunca actualiza solo. El chequeo tiene cinco
  segundos de paciencia, se anota en el perfil de la máquina (no en el repo, que está commiteado),
  y si falla —sin conexión, sin releases todavía— la corrida sigue igual. Se apaga con
  `-SkipUpdateCheck` o con `"checkForUpdates": false`.
- Mientras el repo del producto sea privado, la API anónima de GitHub contesta 404 y tanto el
  runner como el instalador caen a `gh`, que usa la credencial del usuario. Cuando sea público,
  funciona sin `gh`.

### Nota

- Un bug que encontró el test de la actualización: la salida del instalador se colaba en el **valor
  de retorno** de la función que lo invoca (en PowerShell, lo que un comando nativo escribe adentro
  de una función va al stream de salida), y un array no vacío es verdadero — así que un instalador
  que se negaba a pisar el runner se reportaba como «Actualizado». Ahora esa salida va a la consola
  con `Out-Host` y el resultado se lee del exit code. Verificado por mutación.

## [1.3.0] — 2026-08-18

Instalar los archivos no alcanzaba: si el `CLAUDE.md` del repo no nombra el andamiaje, ningún agente
lo encuentra; y si el repo venía de una copia vieja, lo que ahí dice puede ser falso hoy.

### Agregado

- **La instalación deja un `README.md` en la carpeta de series**, escrito para los agentes que
  trabajen en ese repo: qué es el andamiaje, cómo se corre, cómo se arma una serie, y —lo que no
  estaba en ningún lado— **los criterios para elegir modelo y effort de cada sesión**, con una tabla
  de qué usar según la sesión *escriba*, *repita*, *juzgue* o *juzgue algo difícil*, y las dos
  advertencias que importan (que el effort alto no arregla un prompt vago, y que una sesión que
  tiene que adivinar el criterio en realidad juzga).
- **La instalación lanza una sesión de Claude Code en el repo destino** que deja el andamiaje
  descubrible en su `CLAUDE.md` y **corrige las afirmaciones viejas** de versiones anteriores del
  script (`powershell` en vez de `pwsh`, "escapa las comillas siempre", "corta en 30000 caracteres",
  un id de modelo viejo, "cada serie corre en un worktree", "editá el script para cambiar la rama
  base"). Corre con `-p`, deja los cambios sin commitear, y usa las mismas reglas de transporte que
  el runner. Se saltea con `-SkipClaudeMd`; el modelo y el effort se eligen con `-Model` y `-Effort`.
  El prompt vive en `templates/prompt-instalacion-claude-md.md` y se puede editar.

### Corregido

- El instalador guardaba en `.session-prompts-version` el hash de un `README.md` **propio del repo**
  aunque no lo hubiera puesto él. La siguiente actualización lo tomaba por suyo y lo pisaba sin
  avisar ni dejar copia. Ahora sólo registra el hash de lo que instaló. (Lo encontró el test que
  verifica que un README ajeno no se pisa.)
- El instalador reporta la carpeta de series con **el nombre que tiene en disco** (`Docs` o `docs`),
  y no el de la variante con la que la encontró: en Windows las dos existen para `Test-Path`, y esas
  rutas terminan escritas en el `CLAUDE.md` del destino.
- La sesión de instalación cierra stdin, así `claude -p` no se queda tres segundos esperando datos
  que nunca van a llegar.

## [1.2.1] — 2026-08-18

Salió de pasar los **439 prompts reales** que existían cuando esto se unificó por el runner, contra
el `.exe` de prueba. **436 llegaron byte a byte.** Los otros tres no los corrió el runner: pesan
35201, 40023 y 45712 caracteres, o sea que están por encima del techo de Windows (32767 para toda
la línea de comandos) y hay que partirlos. Eso no tiene arreglo posible del lado del script.

### Corregido

- **El corte por tamaño ahora mide la línea de comandos completa** —ruta del ejecutable, flags,
  nombre de la sesión y prompt ya escapado— contra el techo real de Windows, en vez de comparar el
  largo crudo del prompt contra un 30000 fijo. Ese número se equivocaba **en las dos direcciones**,
  y las dos aparecieron midiendo:
  - rechazaba un prompt real de 31697 caracteres, que entra perfectamente (medido: con texto plano entra un prompt de 32500 y falla uno de 32600);
  - habría aceptado un prompt bastante más corto pero lleno de comillas, que no entra: cada `"`
    viaja como `\"`, así que 22000 caracteres de `"a"` ocupan casi el doble.

### Cambiado

- `maxPromptChars` pasó a ser un **tope propio del repo** (opcional, para quien quiera prompts
  cortos por política) en vez del límite del sistema, que ahora el runner calcula solo. La
  plantilla de configuración viene con la clave en `null`.

### Nota

- Verificado por mutación: volver a cortar por el largo crudo del prompt pone en rojo el caso del
  prompt grande que sí entra y el del prompt lleno de comillas.

## [1.2.0] — 2026-08-18

Salió de probar el transporte del prompt con payloads hostiles: comillas dobles pares e impares,
backticks, acentos agudos y comillas tipográficas, `<caso>\'</caso>`, XML, HTML, JSON con sus
escapes internos, combinaciones, metacaracteres de shell, `%VARIABLES%`, multilínea, unicode y
emoji. **En el camino normal (`claude.exe` bajo `pwsh`) los 21 payloads ya llegaban intactos.** Los
otros dos caminos no.

### Cambiado

- **El modo de pasaje de argumentos ahora se fija, no se adivina.** El runner pone
  `$PSNativeCommandArgumentPassing = 'Standard'` para su propio ámbito, en vez de detectar que
  alguien lo dejó en `Legacy` y compensarlo escapando a mano. Medido: además de ser más simple,
  arregla el único payload que el escapado manual todavía deformaba (un `\` al final del prompt
  llegaba duplicado). El escapado a mano quedó sólo para PowerShell 7.0–7.2, donde esa variable
  todavía no existe.

### Corregido

- **Un `claude` que resuelve a un shim `.cmd`/`.bat` ya no corrompe la corrida en silencio.** Medido
  por ese camino: un prompt **multilínea llega truncado en su primera línea** sin aviso —y todos los
  prompts son multilínea—, `%PATH%` lo expande cmd, y un `<` o un `>` (cualquier prompt con XML o
  HTML) hace fallar la invocación. Ahora el runner busca el `.exe` equivalente (mismo nombre en el
  `PATH`, o al lado del shim) y lo usa; si no hay ninguno, **no arranca** y explica qué hacer. Pasa
  con instalaciones por npm, que dejan un `claude.cmd` en el `PATH`.

### Agregado

- Los 21 payloads hostiles como caso de la suite, más uno que verifica que el nombre de la serie y
  del archivo del prompt —que viajan a `--rc` y `--name`— sobrevivan a caracteres como `&`, `^`,
  `%VAR%`, comillas simples, backticks y `!`.
- Casos para los dos caminos nuevos del shim: con `.exe` al lado (lo usa) y sin `.exe` (no arranca).

### Nota

- Los tests nuevos están verificados por mutación: no fijar el modo pone en rojo el caso de
  `Legacy`; aceptar el shim tal cual pone en rojo los dos casos de shim; escapar siempre pone en
  rojo los payloads y el `.exe` nativo.

## [1.1.1] — 2026-08-18

Sin cambios de comportamiento: lo que cambia es cuánto de esto está *verificado*.

### Agregado

- **Cuatro casos que cubren el problema de las comillas de punta a punta**, corriendo el runner
  contra un `.exe` nativo compilado para la prueba, que anota cada argumento tal como se lo entregó
  el sistema operativo: el prompt cruza intacto hacia un `.exe`, hacia un shim `.cmd`, y en modo
  `Legacy`; y Windows PowerShell 5.1 no puede correr el runner. Hasta acá la suite sólo probaba
  esto contra un doble en PowerShell, que se invoca **dentro del mismo proceso** y por lo tanto
  nunca cruza una línea de comandos de Windows: probaba la decisión, no el transporte.
- Los casos que no se pueden correr en una máquina ahora se **omiten con el motivo impreso**, en
  vez de fallar o saltearse en silencio.

### Corregido

- La tabla de mediciones del encabezado del runner decía «comillas PERDIDAS» donde lo que pasa es
  que el argumento se **parte en varios**: los pedazos de atrás llegan como argumentos sueltos. Y
  la fila del shim `.cmd`, que venía inferida de la documentación en una de las copias de origen y
  medida en otra, ahora está medida acá y cubierta por un test.

## [1.1.0] — 2026-08-18

### Agregado

- **Effort sugerido por sesión**, con la marca `<!-- effort-sugerido: xhigh -->` en el `.md` del
  prompt. Vale la misma regla que ya tenía el modelo, con el effort de la corrida (`high` por
  defecto, `-Effort` para cambiarlo) haciendo de **tope**: la sesión que pide menos o lo mismo
  arranca sola; la que pide más para y pregunta, antes de la primera sesión. Los valores son los
  cinco de `claude --effort`: `low`, `medium`, `high`, `xhigh`, `max`.
- `--effort` pasó a ser **por sesión**, como `--model`. El plan impreso y el `-DryRun` muestran los
  dos.

### Cambiado

- Una marca `modelo-sugerido` o `effort-sugerido` con un valor que no existe **corta con un error**
  en vez de ignorarse. Antes, `<!-- modelo-sugerido: haiku -->` se ignoraba en silencio y la sesión
  corría con el modelo base sin que nadie se enterara.
- El encabezado del plan dice «Tope de la corrida» en vez de «Modelo base», que es lo que de verdad
  es.

## [1.0.0] — 2026-08-18

Primera versión con control de cambios. Es la **suma** de las ocho copias que vivían, divergiendo,
en la carpeta `docs/session-prompts/` de otros tantos repositorios. Qué aportó cada una está en
[`docs/analisis-de-versiones.md`](docs/analisis-de-versiones.md).

### Agregado

- **Runner unificado** (`Run-SessionPrompts.ps1`) con todo lo que tenía cualquiera de las ocho:
  - menú de series, menú de modelo y menú de effort, todos por número;
  - `series-estado.txt`: el menú muestra sólo las series pendientes, en el orden de ejecución
    propuesta, y una corrida completa marca la serie terminada con la fecha;
  - marca `<!-- modelo-sugerido: … -->` por prompt, con la regla de bajar solo y preguntar para
    subir, resuelta **antes** de la primera sesión;
  - escapado de argumentos nativos condicionado a los dos casos donde hace falta
    (`$PSNativeCommandArgumentPassing = Legacy`, o `claude` como shim `.cmd`/`.bat`), con el motivo
    impreso en el log;
  - aislamiento opcional por git worktree (`-Worktree`), con reutilización al reanudar y guarda
    contra crear el worktree adentro del checkout principal;
  - `Ctrl+C` corta toda la corrida, no sólo la sesión en curso;
  - corte por tamaño del prompt antes de lanzar, para que nunca se trunque en silencio;
  - las sesiones corren paradas en la raíz del repo (o del worktree), no en la carpeta de series;
  - exclusión de las carpetas que empiezan con `_`, que son andamiaje y no series.
- **Portabilidad**, que es lo que ninguna de las ocho tenía:
  - `-SeriesRoot`, y descubrimiento automático de la carpeta de series cuando el runner vive fuera
    del repo;
  - `session-prompts.config.json`: los valores que diferían entre repos (rama base, prefijo de rama,
    worktree sí/no, modelo, effort) se escriben una vez por repo en vez de editar el script;
  - `-ClaudeCommand`, `-DryRun` y `-Version`.
- **`Install-SessionPrompts.ps1`**: instala y actualiza el runner y las plantillas en otro repo, sin
  pisar nunca las series ni la configuración, y negándose a pisar un runner modificado a mano salvo
  con `-Force`.
- **Plantillas genéricas** de serie (`README.md`, `ESTADO.md`) y de prompt de sesión.
- **Suite de tests** sin dependencias (`tests/Run-Tests.ps1`): repo git de juguete y un doble de
  `claude` que registra lo que recibió.

### Notas de migración

Un repo que ya tenga su copia del script sigue funcionando igual: la copia unificada acepta todos los
parámetros que aceptaba cualquiera de las ocho, con los mismos defaults. Las dos diferencias a mirar
antes de actualizar:

- **`-Worktree` es opcional y viene apagado.** Una de las copias lo hacía siempre, y con la rama
  base escrita en el código. Para reproducir ese comportamiento: `"worktree": true` y
  `"baseBranch": "<la rama>"` en el `session-prompts.config.json` del repo.
- **Las carpetas que empiezan con `_` ya no son series**, en todos los repos. Si alguno tenía una
  serie ejecutable con nombre así, hay que renombrarla.

> Las versiones anteriores a la 1.4.1 no tienen tag: existieron el mismo dia, mientras el producto
> se armaba, y no hay a que volver. El unico tag que hace falta es el de la version publicada, que
> es la que buscan `-FromRelease latest` y `-Update`.

[4.0.0]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v4.0.0
[3.0.0]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v3.0.0
[2.2.0]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v2.2.0
[2.1.2]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v2.1.2
[2.1.1]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v2.1.1
[2.1.0]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v2.1.0
[2.0.2]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v2.0.2
[2.0.1]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v2.0.1
[2.0.0]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v2.0.0
[1.7.0]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v1.7.0
[1.6.0]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v1.6.0
[1.5.0]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v1.5.0
[1.4.1]: https://github.com/apanitsch/RunSessionPrompts/releases/tag/v1.4.1
