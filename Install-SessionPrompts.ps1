#Requires -Version 7.0
# Ver la nota de encoding de Run-SessionPrompts.ps1: este archivo tambien se mantiene en ASCII puro.

<#
.SYNOPSIS
    Instala (o actualiza) Run-SessionPrompts.ps1 y sus plantillas en otro repositorio.

.DESCRIPTION
    Copia el runner, el README del andamiaje, las plantillas y -- la primera vez -- el
    series-estado.txt y el session-prompts.config.json de ejemplo, a la carpeta de series del
    repo destino (por defecto docs/session-prompts, o Docs/session-prompts si el repo ya usa esa).

    Al final, y salvo que se pase -SkipClaudeMd, lanza UNA sesion de Claude Code en el repo
    destino para que deje el andamiaje descubrible en su CLAUDE.md y corrija lo que haya quedado
    de versiones viejas del script. El prompt de esa sesion es
    templates/prompt-instalacion-claude-md.md, y se puede editar.

    Deja un archivo .session-prompts-version con la version instalada y el hash del runner (del
    contenido, con los finales de linea normalizados: el checkout del repo destino puede cambiar
    CRLF por LF sin que nadie haya editado nada).
    Con eso, una actualizacion posterior puede distinguir tres situaciones:
      - el runner del destino es identico al que instalamos  -> se pisa sin preguntar,
      - esta MODIFICADO a mano                               -> avisa y no pisa (salvo -Force),
      - no hay marca de version (instalacion vieja, copiada
        y pegada a mano)                                     -> avisa y no pisa (salvo -Force).

    Lo que NUNCA se pisa: las series (las carpetas con los prompts), el series-estado.txt, el
    session-prompts.config.json, y un README.md propio del repo que no haya puesto este
    instalador. Ahi vive el trabajo del repo destino.

.PARAMETER FromRelease
    Baja un release publicado en GitHub y instala desde ahi, en vez de instalar desde la carpeta
    donde esta este archivo. 'latest' para el ultimo, o un tag ('v1.2.3') para uno concreto.

    NO hace falta pasarlo para el caso normal: si este archivo esta SOLO -- sin el resto del
    producto al lado, que es como queda cuando lo bajas por su cuenta -- baja el ultimo release
    igual. El parametro esta para pedir un tag distinto del ultimo, o para forzar la descarga
    teniendo el producto al lado.

.PARAMETER ReleaseZip
    Instala desde un .zip del release ya bajado, sin tocar la red. Es lo que usa -FromRelease por
    debajo, y sirve para una maquina sin salida a internet.

.PARAMETER Repo
    Raiz del proyecto destino. Default: el directorio actual. Si es un repo git, la raiz la dice
    git y da igual desde que subcarpeta se lo invoque. Si NO lo es, la raiz es la carpeta tal
    cual, y el instalador la muestra y pide confirmacion antes de escribir nada.

.PARAMETER SeriesRoot
    Carpeta de series del destino. Default: la que ya exista (docs/session-prompts o
    Docs/session-prompts), o docs/session-prompts si no hay ninguna.

.PARAMETER WorkDir
    Solo fuera de un repo git: carpeta donde van a quedar paradas las sesiones. Se escribe en el
    session-prompts.config.json del destino, y de ahi la lee el runner en cada corrida. Adentro
    de un repo no hace falta -- ahi es la raiz del repo, la dice git.

    PASARLO ES LA CONFIRMACION: con este parametro el instalador no pregunta nada.

.PARAMETER SkipClaudeMd
    No lanza la sesion de Claude Code que documenta el andamiaje en el CLAUDE.md del destino.
    (Con -WhatIf tampoco se lanza.)

.PARAMETER Model
    Modelo de esa sesion: 'opus' (default), 'sonnet' o 'haiku'. Es la familia: la version la
    elige el claude instalado.

.PARAMETER Effort
    Effort de esa sesion: low, medium, high (default), xhigh, max.

.PARAMETER Force
    Pisa el runner aunque este modificado a mano o no tenga marca de version. Antes de
    pisarlo deja una copia al lado, con extension .bak.

.PARAMETER WhatIf
    Dice que haria y no toca nada.

.EXAMPLE
    # Instalar en el repo donde estas parado. Si este archivo esta solo, baja el ultimo release.
    pwsh -File .\Install-SessionPrompts.ps1

.EXAMPLE
    # Instalar en otro repo.
    .\Install-SessionPrompts.ps1 -Repo C:\ruta\a\MiProyecto

.EXAMPLE
    # Ver que haria una actualizacion, sin tocar nada.
    .\Install-SessionPrompts.ps1 -Repo C:\...\MiProyecto -WhatIf
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$FromRelease,
    [string]$ReleaseZip,
    [string]$Repo,
    [string]$SeriesRoot,

    # Solo fuera de un repo git. Pasarlo es la confirmacion: con esto no se pregunta nada.
    [string]$WorkDir,

    [switch]$Force,
    [switch]$SkipClaudeMd,

    [ValidateSet('opus', 'sonnet', 'haiku')]
    [string]$Model = 'opus',

    [ValidateSet('low', 'medium', 'high', 'xhigh', 'max')]
    [string]$Effort = 'high',

    # Se expone para poder apuntarlo a otra instalacion, o a un doble de prueba.
    [string]$ClaudeCommand = 'claude'
)

$ErrorActionPreference = 'Stop'

# El producto vive aca. La misma constante esta en el runner, para su chequeo de version.
$script:RepoGitHub = 'apanitsch/RunSessionPrompts'

# La version en la que el runner empezo a poner la consola en UTF-8. Un runner anterior lee la
# salida de este script en la ANSI de Windows, y no hay nada que hacer de este lado: se avisa.
$script:VersionQueFijaElEncoding = [version]'2.0.1'

# --- La consola tiene que ser UTF-8, y hay que fijarlo YA -------------------
# Este script lanza UNA sesion de Claude Code (la del CLAUDE.md del destino), y todo lo que esa
# sesion escribe vuelve por el stdout de un proceso NATIVO, que PowerShell decodifica con
# [Console]::OutputEncoding. Con la ANSI de Windows, cada acento del informe final llega como
# mojibake: nada falla, pero lo primero que ve el que instala es un texto roto.
#
# No es cosmetico de un solo lado: si la salida se manda a un archivo, el mojibake queda escrito.
# (Los bytes son recuperables -- una tabla ANSI es una biyeccion byte<->caracter -- pero nadie
# tendria que tener que recuperarlos.)
#
# Va ACA ARRIBA, antes de la primera linea de salida: MEDIDO en pwsh 7.6.5 con -File, el host se
# queda con el encoding que tenia cuando escribio por primera vez, asi que fijarlo mas abajo
# arregla la LECTURA de lo que dice la sesion y deja la ESCRITURA en la codificacion vieja. Es la
# misma nota que esta en el encabezado del runner, y por el mismo motivo.
#
# Lo hace tambien el runner, y no alcanza con uno solo: MEDIDO, con el runner en la ANSI y el
# instalador en UTF-8 -- que es el camino de -Update, donde el runner corre a este script como
# proceso hijo y lee su salida por un pipe -- la sesion sale rota igual. Manda el proceso pegado a
# la consola; este bloque cubre el caso de correr el instalador a mano.
$encodingPrevio = $null
if ([Console]::OutputEncoding.CodePage -ne 65001) {
    try {
        $encodingPrevio = [Console]::OutputEncoding
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    } catch {
        # Que no se pueda no es motivo para no instalar: lo que se degrada es el dibujo de una
        # salida que nadie parsea. Los archivos que copia este script no pasan por aca.
        $encodingPrevio = $null
    }
}

# Desde aca hasta el final: la consola es del usuario, y hay que devolversela como estaba salga
# esto por donde salga. 'exit' desenrolla el try, asi que el finally corre igual (medido).
try {

# --- Instalar desde un release en vez de desde esta carpeta ----------------
# La idea es que ESTE archivo solo alcance: lo bajas suelto, lo corres, y el se encarga de traer
# el resto. Lo que hace es bajar el .zip del tag, descomprimirlo, y REEJECUTAR el instalador que
# viene adentro -- no el de aca. Asi la instalacion la hace siempre la version que se esta
# instalando, y este archivo puede quedar viejo sin que importe.
#
# Se dispara solo cuando hace falta: si el producto esta al lado (un clon, o el release ya
# descomprimido) se instala desde ahi, sin tocar la red. Si no esta, no hay de donde instalar,
# asi que se baja -- por eso el caso normal no necesita ningun parametro.
$productoAlLado = Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Run-SessionPrompts.ps1')

# Un pedido HTTP que fallo, fallo por que? Que el servidor haya contestado 404 o 403 no es lo
# mismo que no haber llegado a ningun servidor, y es lo unico que decide si reintentar con 'gh'
# sirve para algo: con respuesta, 'gh' usa la credencial del usuario y puede contestar lo que la
# API anonima no; sin respuesta no hay red, y 'gh' va a fallar igual -- pero tardando, porque no
# tiene con que acotarse (21 segundos contra una red que traga los paquetes, medido). La misma
# funcion, con la explicacion larga, esta en el runner.
function Test-HuboRespuestaHttp($errorRecord) {
    return ($null -ne $errorRecord.Exception.Response)
}

if ($FromRelease -or $ReleaseZip -or -not $productoAlLado) {
    # Cinturon contra un lazo infinito: si el zip bajado no trajera el producto, el instalador
    # de adentro volveria a bajar, y asi para siempre.
    if ($env:SESSION_PROMPTS_INSTALANDO -eq '1') {
        Write-Host "El release que baje no trae Run-SessionPrompts.ps1 al lado del instalador." -ForegroundColor Red
        exit 1
    }

    if (-not $productoAlLado -and -not $FromRelease -and -not $ReleaseZip) {
        Write-Host "No tengo el producto al lado de este archivo, asi que lo bajo del ultimo release." -ForegroundColor DarkGray
    }

    $zip = $ReleaseZip

    # Los dos a la vez son dos origenes distintos y solo se usa uno. Elegir en silencio deja a
    # quien lo corrio creyendo que instalo el release que nombro.
    if ($ReleaseZip -and $FromRelease) {
        Write-Host "-ReleaseZip y -FromRelease son dos origenes: uso el zip ($ReleaseZip) e ignoro -FromRelease $FromRelease." -ForegroundColor Yellow
    }

    # Mismo override que el runner: un zip ya bajado, para una maquina sin salida a internet
    # (y para poder probar todo esto sin red).
    if (-not $zip -and -not [string]::IsNullOrWhiteSpace($env:SESSION_PROMPTS_RELEASE_ZIP)) {
        $zip = $env:SESSION_PROMPTS_RELEASE_ZIP
        if ($FromRelease) {
            Write-Host "Uso el zip de SESSION_PROMPTS_RELEASE_ZIP ($zip) e ignoro -FromRelease $FromRelease." -ForegroundColor Yellow
        }
    }

    if (-not $zip) {
        $tag = if ($FromRelease -eq 'latest') { $null } else { [string]$FromRelease }

        if (-not $tag) {
            # Override para probar, o para apuntar a un mirror interno. URL o ruta a un JSON.
            $fuente = $env:SESSION_PROMPTS_RELEASES_URL
            if ([string]::IsNullOrWhiteSpace($fuente)) { $fuente = "https://api.github.com/repos/$script:RepoGitHub/releases/latest" }

            $huboRespuesta = $false
            try {
                if ($fuente -notmatch '^https?://') {
                    $json = Get-Content -LiteralPath $fuente -Raw -Encoding UTF8 | ConvertFrom-Json
                } else {
                    $json = Invoke-RestMethod -Uri $fuente -TimeoutSec 10 -Headers @{ 'User-Agent' = 'Install-SessionPrompts' }
                }
                $huboRespuesta = $true
                $tag = [string]$json.tag_name
            } catch {
                $huboRespuesta = Test-HuboRespuestaHttp $_
            }

            # Si no se pudo por HTTP, 'gh' usa la credencial del usuario (sirve si el repo
            # vuelve a ser privado, o para pasar el limite de la API anonima).
            #
            # SOLO cuando el origen es el de siempre: si alguien apunto a un mirror o a un
            # archivo, caer a GitHub instalaria un release DISTINTO del que pidio, y en
            # silencio.
            if (-not $tag -and $huboRespuesta -and $fuente -match '^https?://api\.github\.com') {
                $gh = Get-Command gh -ErrorAction SilentlyContinue
                if ($gh) {
                    $salida = & $gh.Source api "repos/$script:RepoGitHub/releases/latest" 2>$null
                    if ($LASTEXITCODE -eq 0 -and $salida) {
                        try { $tag = [string]((($salida | ForEach-Object { "$_" }) -join '') | ConvertFrom-Json).tag_name } catch { }
                    }
                }
            }

            if (-not $tag) {
                Write-Host "No pude averiguar cual es el ultimo release de $script:RepoGitHub." -ForegroundColor Red
                Write-Host "Puede que todavia no haya ninguno publicado, o que no haya conexion." -ForegroundColor DarkGray
                Write-Host "Salidas: -FromRelease v1.2.3 (un tag concreto)  |  -ReleaseZip <ruta> (un zip ya bajado)" -ForegroundColor DarkGray
                exit 1
            }
        }

        Write-Host "Bajando el release $tag de $script:RepoGitHub..." -ForegroundColor Cyan
        $zip = Join-Path ([System.IO.Path]::GetTempPath()) "run-session-prompts-$tag.zip"
        $bajado = $false
        $huboRespuesta = $false
        try {
            Invoke-WebRequest -Uri "https://github.com/$script:RepoGitHub/archive/refs/tags/$tag.zip" -OutFile $zip -TimeoutSec 120 -Headers @{ 'User-Agent' = 'Install-SessionPrompts' }
            $huboRespuesta = $true
            $bajado = Test-Path -LiteralPath $zip
        } catch {
            $huboRespuesta = Test-HuboRespuestaHttp $_
        }

        # Mismo criterio que arriba: sin red, 'gh' no tiene nada que agregar.
        if (-not $bajado -and $huboRespuesta) {
            $gh = Get-Command gh -ErrorAction SilentlyContinue
            if ($gh) {
                & $gh.Source release download $tag --repo $script:RepoGitHub --archive=zip --output $zip --clobber 2>$null | Out-Null
                $bajado = ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $zip))
            }
        }

        if (-not $bajado) {
            Write-Host "No pude bajar el release $tag." -ForegroundColor Red
            Write-Host "Mira https://github.com/$script:RepoGitHub/releases" -ForegroundColor DarkGray
            exit 1
        }
    }

    if (-not (Test-Path -LiteralPath $zip)) {
        Write-Host "No existe el zip: $zip" -ForegroundColor Red
        exit 1
    }

    $carpeta = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-release-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    Expand-Archive -LiteralPath $zip -DestinationPath $carpeta -Force

    $inst = @(Get-ChildItem -LiteralPath $carpeta -Filter 'Install-SessionPrompts.ps1' -Recurse -Depth 2 | Select-Object -First 1)
    if ($inst.Count -eq 0) {
        Write-Host "El zip no trae Install-SessionPrompts.ps1: $zip" -ForegroundColor Red
        exit 1
    }

    # Se reejecuta el instalador del release con los mismos argumentos MENOS los que trajeron
    # hasta aca (si no, se llamaria a si mismo para siempre).
    $paraPasar = @()
    foreach ($clave in $PSBoundParameters.Keys) {
        if ($clave -in @('FromRelease', 'ReleaseZip')) { continue }
        $valor = $PSBoundParameters[$clave]
        if ($valor -is [switch]) { if ($valor.IsPresent) { $paraPasar += "-$clave" } }
        else { $paraPasar += @("-$clave", [string]$valor) }
    }

    Write-Host "Instalando desde $($inst[0].DirectoryName)" -ForegroundColor DarkGray
    Write-Host ""
    $env:SESSION_PROMPTS_INSTALANDO = '1'
    try {
        & pwsh -NoProfile -File $inst[0].FullName @paraPasar
        $code = $LASTEXITCODE
    } finally {
        Remove-Item Env:\SESSION_PROMPTS_INSTALANDO -ErrorAction SilentlyContinue
    }
    exit $code
}

# Un -ClaudeCommand vacio es "no me lo pasaron", igual que en el runner: sin esto, Get-Command
# revienta con un error de binding de PowerShell DESPUES de haber instalado todo.
if ([string]::IsNullOrWhiteSpace($ClaudeCommand)) { $ClaudeCommand = 'claude' }

$origen = $PSScriptRoot
$runnerOrigen = Join-Path $origen 'Run-SessionPrompts.ps1'

# A esta altura el runner tiene que estar: si no estaba, arriba se bajo el release y este
# archivo ya no es el que sigue.
if (-not (Test-Path -LiteralPath $runnerOrigen)) {
    Write-Host "No encuentro Run-SessionPrompts.ps1 al lado de este instalador." -ForegroundColor Red
    exit 1
}

# Version del runner, leida del propio script (una sola fuente de verdad).
$versionOrigen = 'desconocida'
$m = [regex]::Match((Get-Content -LiteralPath $runnerOrigen -Raw -Encoding UTF8),
                    "(?m)^\s*\`$script:RunnerVersion\s*=\s*'([^']+)'")
if ($m.Success) { $versionOrigen = $m.Groups[1].Value }

# --- Destino ---------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($Repo)) { $Repo = (Get-Location).Path }
if (-not (Test-Path -LiteralPath $Repo)) {
    Write-Host "No existe el proyecto destino: $Repo" -ForegroundColor Red
    exit 1
}

function Get-RutaNorm([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return $p }
    return ([System.IO.Path]::GetFullPath($p)).TrimEnd('\')
}

# Adentro de un repo git la raiz la dice git, y da igual desde que subcarpeta se lo haya invocado.
# Afuera no hay quien la diga: se toma la carpeta tal cual vino, y por eso mas abajo se confirma.
#
# El caso de -SeriesRoot explicito es el que llega desde '-Update' del runner, que pasa la carpeta
# de series en los DOS parametros. Tomar ese -Repo al pie de la letra dejaria la raiz adentro de
# 'docs\session-prompts', que es justo lo que la raiz no es. Se deduce de la raiz de series con la
# misma regla que usa el runner.
$repoRoot = git -C $Repo rev-parse --show-toplevel 2>$null
$esRepoGit = ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($repoRoot))

if ($esRepoGit) {
    $repoRoot = Get-RutaNorm $repoRoot.Trim()
} elseif (-not [string]::IsNullOrWhiteSpace($SeriesRoot)) {
    $raiz  = Get-RutaNorm $SeriesRoot
    $padre = Split-Path -Parent $raiz
    if (-not [string]::IsNullOrWhiteSpace($padre) -and
        (Split-Path -Leaf $raiz) -match '^session[-_]prompts$' -and
        (Split-Path -Leaf $padre) -eq 'docs') {
        $repoRoot = Get-RutaNorm (Split-Path -Parent $padre)
    } else {
        $repoRoot = $raiz
    }
} else {
    $repoRoot = Get-RutaNorm $Repo
}

if ([string]::IsNullOrWhiteSpace($SeriesRoot)) {
    # Respetamos la convencion que el repo destino ya tenga (algunos usan Docs/ con mayuscula).
    $SeriesRoot = $null
    foreach ($rel in @('docs/session-prompts', 'Docs/session-prompts',
                       'docs/session_prompts', 'Docs/session_prompts')) {
        $candidata = Join-Path $repoRoot $rel
        if (Test-Path -LiteralPath $candidata) { $SeriesRoot = $candidata; break }
    }
    if (-not $SeriesRoot) { $SeriesRoot = Join-Path $repoRoot 'docs/session-prompts' }
}

# Windows no distingue mayusculas, asi que Test-Path acierta con 'docs' aunque en disco diga
# 'Docs'. Para los mensajes -- y sobre todo para las rutas que van al prompt del CLAUDE.md del
# destino, que despues quedan escritas ahi -- queremos el nombre tal cual esta en disco.
function Get-RutaReal([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $path }
    $item = Get-Item -LiteralPath $path
    $padre = Split-Path -Parent $item.FullName
    if ([string]::IsNullOrEmpty($padre)) { return $item.FullName }

    $real = @(Get-ChildItem -LiteralPath $padre -Force -ErrorAction SilentlyContinue |
              Where-Object { $_.Name -ieq $item.Name } | Select-Object -First 1)
    if ($real.Count -gt 0) { return (Join-Path (Get-RutaReal $padre) $real[0].Name) }
    return $item.FullName
}

$SeriesRoot = Get-RutaReal $SeriesRoot

$esInstalacionNueva = -not (Test-Path -LiteralPath (Join-Path $SeriesRoot 'Run-SessionPrompts.ps1'))

Write-Host "Origen : $origen (version $versionOrigen)" -ForegroundColor DarkGray
Write-Host "Destino: $SeriesRoot" -ForegroundColor DarkGray
Write-Host ""

# --- Fuera de un repo git: se dice cual es el proyecto, y se confirma ------
# Adentro de un repo esto no corre y el instalador sigue sin preguntar nada, como siempre. Afuera
# no hay git que diga cual es la raiz del proyecto, asi que el instalador la deduce -- y una
# carpeta deducida en silencio se lleva puesta la corrida entera: las sesiones quedarian paradas
# donde no es, sin CLAUDE.md y con las rutas de los prompts sin resolver. Se muestra y se espera.
#
# La pregunta va ANTES de escribir el primer archivo: si se contesta que no, el destino queda
# exactamente como estaba.
#
# Tres caminos no preguntan, y ninguno es una excepcion a eso:
#   - -WorkDir explicito: pasarlo ES la confirmacion, y es la salida para uso no interactivo;
#   - una instalacion que ya existe (el caso de '-Update'): la carpeta se confirmo la primera vez
#     y vive en el config del destino. Volver a preguntar en cada actualizacion seria preguntar
#     algo ya contestado -- y ahi ademas el instalador corre con su salida por un pipe;
#   - -WhatIf: no toca nada, asi que dice lo que haria y sigue.
$workDirDestino = $null

if (-not $esRepoGit) {
    $workDirDestino = if (-not [string]::IsNullOrWhiteSpace($WorkDir)) { Get-RutaNorm $WorkDir } else { $repoRoot }

    Write-Host "El destino no esta dentro de un repo git." -ForegroundColor Yellow
    Write-Host "  El andamiaje va a quedar en : $SeriesRoot" -ForegroundColor Yellow
    Write-Host "  Las sesiones van a correr en: $workDirDestino" -ForegroundColor Yellow
    Write-Host ""

    if (-not (Test-Path -LiteralPath $workDirDestino -PathType Container)) {
        Write-Host "Esa carpeta no existe." -ForegroundColor Red
        exit 1
    }

    if ($esInstalacionNueva -and [string]::IsNullOrWhiteSpace($WorkDir) -and -not $WhatIfPreference) {
        $confirma = Read-Host "Escribi 'si' para instalar (cualquier otra cosa aborta; -WorkDir fija otra carpeta)"
        if ("$confirma".Trim().ToLowerInvariant() -ne 'si') {
            Write-Host "Abortado: no se escribio nada." -ForegroundColor Red
            exit 1
        }
        Write-Host ""
    }
}

# --- Se puede pisar el runner del destino? --------------------------------
$marcaPath = Join-Path $SeriesRoot '.session-prompts-version'
$runnerDestino = Join-Path $SeriesRoot 'Run-SessionPrompts.ps1'

# El hash con el que se reconoce un archivo como "el que instalamos nosotros" se calcula sobre el
# CONTENIDO con los finales de linea normalizados (CRLF y CR sueltos -> LF), no sobre los bytes
# crudos. El motivo esta medido: si el repo destino tiene core.autocrlf=true y no tiene un
# .gitattributes -- que es el default de Git for Windows -- git reescribe los finales de linea al
# hacer checkout. El archivo instalado queda identico en contenido, y al runner no le afecta (ni
# siquiera lee el README), pero el hash crudo cambia. Con hash crudo, en cualquier clon nuevo del
# repo destino la actualizacion se frenaba con "el runner esta MODIFICADO" (exit 2) y el README
# dejaba de actualizarse por "el destino ya tiene uno propio", sin que nadie hubiera tocado nada.
function Get-HashArchivo([string]$path) {
    $abs = (Get-Item -LiteralPath $path).FullName
    # ReadAllText detecta y descarta el BOM: un archivo reguardado con BOM tampoco es una edicion.
    $texto = [System.IO.File]::ReadAllText($abs)
    $texto = $texto -replace "`r`n", "`n" -replace "`r", "`n"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($texto))
        return ([System.BitConverter]::ToString($bytes) -replace '-', '')
    } finally { $sha.Dispose() }
}

# Un archivo del destino es "nuestro" si su hash coincide con el que quedo anotado en la marca.
# Las marcas escritas por 1.6.0 y anteriores guardan el hash de los BYTES, asi que ese tambien se
# acepta: si no, la primera corrida del instalador nuevo veria como modificado todo lo que instalo
# el viejo. La marca se reescribe con el hash de contenido, y a partir de ahi es uno solo.
function Test-EsElNuestro([string]$path, [string]$hashGuardado) {
    if ([string]::IsNullOrWhiteSpace($hashGuardado)) { return $false }
    if ($hashGuardado -eq (Get-HashArchivo $path)) { return $true }
    return $hashGuardado -eq (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
}

$puedePisar = $true
$motivo = 'instalacion nueva'

# La marca de la instalacion anterior, si la hay: dice que version quedo y con que hash, tanto
# del runner como del README.
$marcaPrevia = $null
if (Test-Path -LiteralPath $marcaPath) {
    try { $marcaPrevia = Get-Content -LiteralPath $marcaPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
}

if (-not $esInstalacionNueva) {
    if ($marcaPrevia) {
        $marca = $marcaPrevia

        if (Test-EsElNuestro $runnerDestino $marca.runnerHash) {
            $motivo = "instalado por este instalador, version $($marca.version), sin modificar"
            if ($marca.version -eq $versionOrigen) { $motivo += " (ya esta en $versionOrigen)" }
        } else {
            $puedePisar = $false
            $motivo = "el runner del destino esta MODIFICADO respecto de la version $($marca.version) que se instalo"
        }
    } else {
        $puedePisar = $false
        $motivo = "hay un runner sin marca de version (copiado a mano); puede tener cambios propios del repo"
    }
}

if (-not $puedePisar -and -not $Force) {
    Write-Host "NO piso el runner: $motivo." -ForegroundColor Yellow
    Write-Host "Compara y decidi vos:" -ForegroundColor Yellow
    Write-Host "  code --diff `"$runnerDestino`" `"$runnerOrigen`"" -ForegroundColor DarkGray
    Write-Host "Cuando lo hayas mirado, corre de nuevo con -Force (deja un .bak al lado)." -ForegroundColor Yellow
    exit 2
}

if (-not $puedePisar -and $Force) {
    $bak = "$runnerDestino.bak"
    if ($PSCmdlet.ShouldProcess($bak, "guardar copia del runner actual")) {
        Copy-Item -LiteralPath $runnerDestino -Destination $bak -Force
        Write-Host "Copia del runner anterior: $bak" -ForegroundColor DarkGray
    }
}

# --- Copiar ----------------------------------------------------------------
if (-not (Test-Path -LiteralPath $SeriesRoot)) {
    if ($PSCmdlet.ShouldProcess($SeriesRoot, "crear la carpeta de series")) {
        New-Item -ItemType Directory -Path $SeriesRoot -Force | Out-Null
    }
}

if ($PSCmdlet.ShouldProcess($runnerDestino, "instalar Run-SessionPrompts.ps1 $versionOrigen ($motivo)")) {
    Copy-Item -LiteralPath $runnerOrigen -Destination $runnerDestino -Force
    Write-Host "Run-SessionPrompts.ps1 -> $versionOrigen" -ForegroundColor Green
}

# --- El README del andamiaje ----------------------------------------------
# Es la referencia que van a leer los agentes del repo destino: que es esto, como se corre, y con
# que criterio se elige el modelo y el effort de cada sesion. Se instala como el runner, pero con
# una diferencia: si el destino ya tiene un README.md que NO puso este instalador, no se toca.
# Los repos que venian usando una copia vieja tienen ahi su indice de series y su contexto.
$readmeOrigen = Join-Path $origen 'templates\README.md'
$readmeDestino = Join-Path $SeriesRoot 'README.md'

# El hash que va a la marca. SOLO se completa si lo instalamos nosotros: si el destino tiene un
# README propio y no lo pisamos, guardar su hash lo convertiria en "nuestro" y la proxima corrida
# lo pisaria sin avisar ni dejar copia.
$readmeHashParaMarca = if ($marcaPrevia) { $marcaPrevia.readmeHash } else { $null }

if (Test-Path -LiteralPath $readmeOrigen) {
    $ponerReadme = $true
    $motivoReadme = 'nuevo'

    if (Test-Path -LiteralPath $readmeDestino) {
        if ($marcaPrevia -and (Test-EsElNuestro $readmeDestino $marcaPrevia.readmeHash)) {
            $motivoReadme = 'lo habia puesto este instalador, sin modificar'
        } elseif ($Force) {
            $motivoReadme = 'propio del repo, pisado por -Force'
            $bakReadme = "$readmeDestino.bak"
            if ($PSCmdlet.ShouldProcess($bakReadme, 'guardar copia del README actual')) {
                Copy-Item -LiteralPath $readmeDestino -Destination $bakReadme -Force
                Write-Host "Copia del README anterior: $bakReadme" -ForegroundColor DarkGray
            }
        } else {
            $ponerReadme = $false
            Write-Host "README.md: el destino ya tiene uno propio, no lo piso." -ForegroundColor Yellow
            Write-Host "  Los criterios de modelo y effort estan en $readmeOrigen" -ForegroundColor DarkGray
            Write-Host "  (-Force lo reemplaza, dejando un .bak al lado)." -ForegroundColor DarkGray
        }
    }

    if ($ponerReadme -and $PSCmdlet.ShouldProcess($readmeDestino, "instalar el README del andamiaje ($motivoReadme)")) {
        Copy-Item -LiteralPath $readmeOrigen -Destination $readmeDestino -Force
        Write-Host "README.md instalado ($motivoReadme)" -ForegroundColor Green
        $readmeHashParaMarca = Get-HashArchivo $readmeDestino
    }
}

# Plantillas: se actualizan siempre (son material de referencia, no trabajo del repo).
$plantillasOrigen = Join-Path $origen 'templates\_plantillas'
$plantillasDestino = Join-Path $SeriesRoot '_plantillas'
if (Test-Path -LiteralPath $plantillasOrigen) {
    if ($PSCmdlet.ShouldProcess($plantillasDestino, "actualizar las plantillas")) {
        New-Item -ItemType Directory -Path $plantillasDestino -Force | Out-Null
        # -Path, no -LiteralPath: el comodin tiene que expandirse.
        Copy-Item -Path (Join-Path $plantillasOrigen '*') -Destination $plantillasDestino -Recurse -Force
        Write-Host "_plantillas/ actualizadas" -ForegroundColor Green
    }
}

# Estos dos son del repo destino: se ponen si no estan, y no se pisan nunca.
foreach ($par in @(
    @{ Origen = 'templates\series-estado.txt';           Destino = 'series-estado.txt' },
    @{ Origen = 'templates\session-prompts.config.json'; Destino = 'session-prompts.config.json' }
)) {
    $src = Join-Path $origen $par.Origen
    $dst = Join-Path $SeriesRoot $par.Destino
    if ((Test-Path -LiteralPath $src) -and -not (Test-Path -LiteralPath $dst)) {
        if ($PSCmdlet.ShouldProcess($dst, "crear")) {
            Copy-Item -LiteralPath $src -Destination $dst
            Write-Host "$($par.Destino) creado (no se vuelve a pisar)" -ForegroundColor Green
        }
    }
}

# --- Fuera de un repo: la carpeta confirmada queda escrita -----------------
# Se escribe DONDE EL RUNNER LA LEE, que es el config del destino: si quedara solo en la marca de
# version, seria un dato del instalador y no una decision del proyecto, y nadie podria cambiarla
# sin reinstalar.
#
# Se escribe por TEXTO y no reserializando el JSON: el archivo trae cada clave documentada en una
# clave hermana que empieza con '_', y un ConvertTo-Json las reordenaria y perderia el formato.
# Antes de guardar, el resultado se parsea: si no queda JSON valido, no se toca nada y se imprime
# la linea para ponerla a mano.
function Set-ClaveWorkDir([string]$path, [string]$valor) {
    $linea = '  "workDir": ' + (ConvertTo-Json $valor)

    try {
        $texto = [System.IO.File]::ReadAllText($path)
        $nl = if ($texto.Contains("`r`n")) { "`r`n" } else { "`n" }

        $m = [regex]::Match($texto, '(?m)^[ \t]*"workDir"[ \t]*:[ \t]*(?:null|"(?:[^"\\]|\\.)*")[ \t]*(,?)[ \t]*\r?$')
        if ($m.Success) {
            $nuevo = $texto.Substring(0, $m.Index) + $linea + $m.Groups[1].Value +
                     $texto.Substring($m.Index + $m.Length)
        } else {
            # El orden de las claves de un objeto JSON no significa nada, asi que va arriba de todo.
            $llave = $texto.IndexOf('{')
            $finLinea = if ($llave -ge 0) { $texto.IndexOf("`n", $llave) } else { -1 }
            if ($finLinea -lt 0) { throw 'no encuentro donde empieza el objeto' }
            $nuevo = $texto.Substring(0, $finLinea + 1) + $linea + ',' + $nl + $texto.Substring($finLinea + 1)
        }

        $null = $nuevo | ConvertFrom-Json
        [System.IO.File]::WriteAllText($path, $nuevo, (New-Object System.Text.UTF8Encoding($false)))
        return $true
    } catch {
        Write-Host "No pude escribir 'workDir' en $path ($($_.Exception.Message))." -ForegroundColor Yellow
        Write-Host "  Agregale esta linea adentro del objeto:" -ForegroundColor Yellow
        Write-Host "    $linea," -ForegroundColor DarkGray
        return $false
    }
}

if (-not $esRepoGit) {
    $configDestino = Join-Path $SeriesRoot 'session-prompts.config.json'
    $yaTiene = $false
    if (Test-Path -LiteralPath $configDestino) {
        try {
            $cfg = Get-Content -LiteralPath $configDestino -Raw -Encoding UTF8 | ConvertFrom-Json
            $yaTiene = -not [string]::IsNullOrWhiteSpace([string]$cfg.workDir)
        } catch { }
    }

    if ($yaTiene) {
        Write-Host "session-prompts.config.json ya fija 'workDir': $($cfg.workDir). No lo toco." -ForegroundColor DarkGray
    } elseif ($esInstalacionNueva -or -not [string]::IsNullOrWhiteSpace($WorkDir)) {
        # Solo lo que se confirmo: instalacion nueva (se pregunto arriba) o -WorkDir explicito.
        if ($PSCmdlet.ShouldProcess($configDestino, "fijar workDir = $workDirDestino")) {
            if (Set-ClaveWorkDir $configDestino $workDirDestino) {
                Write-Host "session-prompts.config.json: workDir = $workDirDestino" -ForegroundColor Green
            }
        }
    } else {
        # Actualizacion de una instalacion suelta anterior a esta version: nadie confirmo nada, asi
        # que no se escribe solo. El runner deduce la carpeta y la imprime en cada corrida.
        Write-Host "session-prompts.config.json no fija 'workDir': el runner la deduce y lo dice en cada corrida." -ForegroundColor Yellow
        Write-Host "  Para fijarla: poner 'workDir' en ese archivo, o reinstalar con -WorkDir." -ForegroundColor DarkGray
    }
}

# --- Marca de version ------------------------------------------------------
if ($PSCmdlet.ShouldProcess($marcaPath, "escribir la marca de version")) {
    $marca = [pscustomobject]@{
        version     = $versionOrigen
        # Hash del contenido con finales de linea normalizados (ver Get-HashArchivo), no de los
        # bytes: el checkout del repo destino puede cambiar los bytes sin cambiar nada.
        hashDe      = 'contenido'
        runnerHash  = Get-HashArchivo $runnerDestino
        readmeHash  = $readmeHashParaMarca
        instaladoEl = (Get-Date).ToString('yyyy-MM-dd')
        origen      = $origen
    }
    Set-Content -LiteralPath $marcaPath -Value ($marca | ConvertTo-Json) -Encoding UTF8
}

# --- La sesion que hace descubrible el andamiaje --------------------------
# Instalar los archivos no alcanza: si el CLAUDE.md del repo no lo nombra, ningun agente lo va a
# encontrar, y si el repo venia de una copia vieja puede tener afirmaciones que hoy son falsas
# (que se corre con 'powershell', que el script escapa las comillas siempre, que el corte es de
# 30000 caracteres). Esta sesion arregla las dos cosas.
# De que version se viene, para nombrarla. Sin marca no se puede saber: es una copia vieja,
# copiada y pegada, y llegar hasta aca quiere decir que se paso -Force.
function Get-VersionPrevia {
    if ($marcaPrevia -and $marcaPrevia.version) { return "la $($marcaPrevia.version)" }
    return "una copia sin marca de version"
}

# Tres cosas tienen que pasar juntas para que haya algo que avisar:
#   - la consola no estaba en UTF-8 cuando arrancamos ($encodingPrevio quedo con la anterior),
#   - nuestra salida esta redirigida, o sea que la esta leyendo otro proceso -- el runner, con su
#     'pwsh @args | Out-Host'; corriendo esto a mano no hay quien la decodifique mal,
#   - y ese otro proceso es un runner anterior a la 2.0.1, que es la version que empezo a leer en
#     UTF-8. El que lanzo la actualizacion es el que estaba instalado en el destino, asi que su
#     version es la de la marca previa.
function Test-ConsolaHeredadaEnAnsi {
    if (-not $encodingPrevio) { return $false }
    if (-not [Console]::IsOutputRedirected) { return $false }
    if ($esInstalacionNueva) { return $false }

    if ($marcaPrevia -and $marcaPrevia.version) {
        $previa = $null
        if ([version]::TryParse(($marcaPrevia.version -replace '^v', ''), [ref]$previa)) {
            return $previa -lt $script:VersionQueFijaElEncoding
        }
    }
    return $true
}

function Invoke-SesionClaudeMd {
    $promptPath = Join-Path $origen 'templates\prompt-instalacion-claude-md.md'
    if (-not (Test-Path -LiteralPath $promptPath)) {
        Write-Host "No encuentro $promptPath; salteo el paso del CLAUDE.md." -ForegroundColor Yellow
        return
    }

    # Mismas reglas de transporte que el runner (ahi esta el porque, medido, y los tests):
    # el modo se FIJA, y un 'claude' que sea un shim .cmd/.bat trunca los prompts multilinea.
    if ($null -ne (Get-Variable -Name PSNativeCommandArgumentPassing -ErrorAction SilentlyContinue)) {
        $PSNativeCommandArgumentPassing = 'Standard'
    }

    $resuelto = Get-Command $ClaudeCommand -ErrorAction SilentlyContinue
    if (-not $resuelto) {
        Write-Host "No encontre '$ClaudeCommand': salteo el paso del CLAUDE.md." -ForegroundColor Yellow
        Write-Host "  Podes hacerlo despues con: pwsh -File `"$PSCommandPath`" -Repo `"$repoRoot`"" -ForegroundColor DarkGray
        return
    }
    $exe = $resuelto.Source
    if ($resuelto.CommandType -ne 'Application') { $exe = $ClaudeCommand }
    elseif ($exe -match '\.(cmd|bat)$') {
        $hermano = [System.IO.Path]::ChangeExtension($exe, '.exe')
        $otro = @(Get-Command $ClaudeCommand -All -ErrorAction SilentlyContinue |
                  Where-Object { $_.CommandType -eq 'Application' -and $_.Source -notmatch '\.(cmd|bat)$' } |
                  Select-Object -First 1)
        if ($otro.Count -gt 0) { $exe = $otro[0].Source }
        elseif (Test-Path -LiteralPath $hermano) { $exe = $hermano }
        else {
            Write-Host "'$ClaudeCommand' es un shim $([IO.Path]::GetExtension($exe)) y no hay un .exe equivalente:" -ForegroundColor Yellow
            Write-Host "  por ese camino el prompt llegaria truncado. Salteo el paso del CLAUDE.md." -ForegroundColor Yellow
            return
        }
    }

    $texto = Get-Content -LiteralPath $promptPath -Raw -Encoding UTF8
    # El comentario de encabezado es para quien edite la plantilla, no para la sesion.
    $texto = [regex]::Replace($texto, '(?s)^\s*<!--.*?-->\s*', '')

    $texto = $texto.
        Replace('{{RUTA_SERIES}}', $SeriesRoot).
        Replace('{{RUTA_README}}', $readmeDestino).
        Replace('{{RUTA_RUNNER}}', $runnerDestino).
        Replace('{{RUTA_REPO}}',   $repoRoot).
        Replace('{{VERSION}}',     $versionOrigen)

    Write-Host ""
    Write-Host "Lanzo una sesion de Claude Code para dejar esto documentado en el CLAUDE.md de $repoRoot" -ForegroundColor Cyan
    Write-Host "  (modelo $Model, effort $Effort; -SkipClaudeMd para saltearlo)" -ForegroundColor DarkGray

    # Lo unico que puede salir con los acentos rotos es lo que imprima ESTA sesion, y solo cuando
    # se llego hasta aca por el -Update de un runner anterior a la 2.0.1: ese runner lee nuestra
    # salida por un pipe y la decodifica en la ANSI de Windows. Los mensajes de este script no,
    # porque son ASCII puro. Nada que arreglar de este lado -- pero se puede avisar.
    if (Test-ConsolaHeredadaEnAnsi) {
        Write-Host ""
        Write-Host "Viniendo de $(Get-VersionPrevia), los acentos de lo que siga pueden salir rotos en esta consola." -ForegroundColor DarkGray
        Write-Host "Es solo estetico, y se arregla a partir de esta version." -ForegroundColor Green
    }

    Push-Location -LiteralPath $repoRoot
    try {
        $global:LASTEXITCODE = 0
        # -p: una sola pasada, sin sesion interactiva. acceptEdits para que pueda escribir el
        # CLAUDE.md sin preguntar por cada edicion.
        #
        # El '$null |' cierra stdin: sin eso, 'claude -p' se queda tres segundos esperando datos
        # por ahi y avisa ("no stdin data received in 3s"). Todo lo que necesita ya va en el
        # argumento.
        $null | & $exe -p --model $Model.ToLowerInvariant() --effort $Effort --permission-mode acceptEdits $texto
        $code = $LASTEXITCODE
    } finally { Pop-Location }

    Write-Host ""
    if ($code -ne 0) {
        Write-Host "La sesion salio con codigo $code. Los archivos quedaron instalados igual;" -ForegroundColor Yellow
        Write-Host "revisa a mano el CLAUDE.md de $repoRoot." -ForegroundColor Yellow
    } else {
        Write-Host "Listo. Los cambios del CLAUDE.md quedaron SIN COMMITEAR, para que los revises." -ForegroundColor Green
    }
}

if ($SkipClaudeMd) {
    Write-Host ""
    Write-Host "-SkipClaudeMd: no toco el CLAUDE.md del destino." -ForegroundColor DarkGray
} elseif ($WhatIfPreference) {
    Write-Host ""
    Write-Host "What if: lanzaria una sesion de Claude Code para documentar el andamiaje en el CLAUDE.md de $repoRoot." -ForegroundColor DarkGray
} else {
    Invoke-SesionClaudeMd
}

Write-Host ""
if ($esInstalacionNueva) {
    Write-Host "Listo. Para arrancar:" -ForegroundColor Cyan
    Write-Host "  1. Crea la carpeta de tu primera serie: $SeriesRoot\<mi-serie>\" -ForegroundColor DarkGray
    Write-Host "  2. Copia _plantillas\plantilla-session-prompt.md a <mi-serie>\01-....md y completala." -ForegroundColor DarkGray
    Write-Host "     (los criterios de modelo y effort estan en $readmeDestino)" -ForegroundColor DarkGray
    Write-Host "  3. pwsh -File `"$runnerDestino`"" -ForegroundColor DarkGray
} else {
    Write-Host "Actualizado a $versionOrigen. Revisa el CHANGELOG del runner por si cambio algo que uses." -ForegroundColor Cyan
}

}
finally {
    if ($encodingPrevio) { try { [Console]::OutputEncoding = $encodingPrevio } catch { } }
}
