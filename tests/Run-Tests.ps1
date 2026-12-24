#Requires -Version 7.0
<#
.SYNOPSIS
    Suite de tests de Run-SessionPrompts.ps1. Sin dependencias: PowerShell 7 y git, nada mas.

.DESCRIPTION
    Cada caso arma un repo git de juguete en una carpeta temporal, con su raiz de series y sus
    prompts, y corre el runner de verdad contra un DOBLE de 'claude' (un .ps1 que anota en un
    log lo que recibio: argumentos y directorio de trabajo). Asi se verifica lo que el runner
    promete -- orden, modelo por sesion, texto del prompt intacto, cwd, exit codes -- sin
    lanzar ninguna sesion real.

    pwsh -File .\tests\Run-Tests.ps1

.PARAMETER KeepTemp
    No borra las carpetas temporales al terminar (para inspeccionar un caso que fallo).
#>

[CmdletBinding()]
param([switch]$KeepTemp)

$ErrorActionPreference = 'Stop'

$script:Runner     = Join-Path (Split-Path -Parent $PSScriptRoot) 'Run-SessionPrompts.ps1'
$script:Instalador = Join-Path (Split-Path -Parent $PSScriptRoot) 'Install-SessionPrompts.ps1'

# La version desde la cual el runner lee en UTF-8, leida del instalador para no duplicarla.
$script:VersionQueFijaElEncoding = ([regex]::Match((Get-Content -LiteralPath $script:Instalador -Raw -Encoding UTF8),
    "(?m)^\s*\`$script:VersionQueFijaElEncoding\s*=\s*\[version\]'([^']+)'")).Groups[1].Value
$script:Pasados   = 0
$script:Omitidos  = 0
$script:Fallados  = 0
$script:Temporales = @()

# --- Mini framework -------------------------------------------------------

function Assert-True([bool]$condicion, [string]$mensaje) {
    if (-not $condicion) { throw $mensaje }
}

function Assert-Equal($esperado, $actual, [string]$mensaje) {
    if ("$esperado" -ne "$actual") {
        throw "$mensaje`n    esperado: <$esperado>`n    obtenido: <$actual>"
    }
}

function Assert-Match([string]$patron, [string]$texto, [string]$mensaje) {
    if ($texto -notmatch $patron) {
        throw "$mensaje`n    patron no encontrado: <$patron>`n    en:`n$texto"
    }
}

function Assert-NotMatch([string]$patron, [string]$texto, [string]$mensaje) {
    if ($texto -match $patron) {
        throw "$mensaje`n    patron que NO debia aparecer: <$patron>`n    en:`n$texto"
    }
}

# Un caso que no se puede correr en esta maquina se OMITE, con el motivo a la vista: un caso
# que se saltea en silencio es peor que no tenerlo.
class CasoOmitido : System.Exception {
    CasoOmitido([string]$m) : base($m) { }
}
function Skip-Case([string]$motivo) { throw [CasoOmitido]::new($motivo) }

function Test-Case([string]$nombre, [scriptblock]$cuerpo) {
    try {
        & $cuerpo
        $script:Pasados++
        Write-Host "  OK   $nombre" -ForegroundColor Green
    } catch [CasoOmitido] {
        $script:Omitidos++
        Write-Host "  OMITIDO $nombre" -ForegroundColor Yellow
        Write-Host "          $($_.Exception.Message)" -ForegroundColor DarkYellow
    } catch {
        $script:Fallados++
        Write-Host "  FALLA $nombre" -ForegroundColor Red
        Write-Host "        $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

# --- Fixture --------------------------------------------------------------

# Repo git de juguete con su raiz de series y el runner adentro, como en una instalacion real.
# Con -SinGit queda la MISMA estructura en una carpeta que no es un repo: es el fixture de todo lo
# que tiene que andar igual afuera de git. La carpeta cuelga del temp del sistema, que no esta
# adentro de ningun repo -- si lo estuviera, estos casos probarian lo contrario de lo que dicen.
function New-Fixture([switch]$SinGit) {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $script:Temporales += $dir

    if (-not $SinGit) {
        git -C $dir init -q --initial-branch=main 2>&1 | Out-Null
        git -C $dir config user.email "test@example.com"
        git -C $dir config user.name "Test"
    }

    $seriesRoot = Join-Path $dir 'docs\session-prompts'
    New-Item -ItemType Directory -Path $seriesRoot -Force | Out-Null
    Copy-Item -LiteralPath $script:Runner -Destination $seriesRoot

    Set-Content -LiteralPath (Join-Path $dir 'README.md') -Value 'repo de prueba' -Encoding UTF8
    if (-not $SinGit) {
        git -C $dir add -A 2>&1 | Out-Null
        git -C $dir commit -qm "inicial" 2>&1 | Out-Null
    }

    # Doble de 'claude': anota una linea JSON por invocacion con lo que recibio.
    $fake = Join-Path $dir 'fake-claude.ps1'
    Set-Content -LiteralPath $fake -Encoding UTF8 -Value @'
$log = $env:FAKE_CLAUDE_LOG
$registro = [pscustomobject]@{
    Cwd       = (Get-Location).Path
    Args      = @($args)
}
Add-Content -LiteralPath $log -Value ($registro | ConvertTo-Json -Compress -Depth 6) -Encoding UTF8

# Modo -Unattended: 'claude -p --output-format stream-json' emite NDJSON. El doble emite lo
# mismo, y lo que devuelve al final se elige con FAKE_CLAUDE_RESULT:
#   ok (default) | stop | sin-structured | sin-result | raro
if ($args -contains 'stream-json') {
    # Limite de uso. El doble emite el MISMO evento que el CLI real -- medido contra claude.exe
    # con la API falsa de tools\Start-FakeAnthropicApi.ps1 -- en las primeras N invocaciones, y
    # despues se porta normal. La invocacion en curso se cuenta por las lineas que el propio
    # doble ya dejo en el log, unas lineas mas arriba.
    if ($env:FAKE_CLAUDE_LIMIT) {
        $cuantas = if ($env:FAKE_CLAUDE_LIMIT_CALLS) { [int]$env:FAKE_CLAUDE_LIMIT_CALLS } else { 1 }
        $invocacion = @(Get-Content -LiteralPath $log -Encoding UTF8 | Where-Object { $_ }).Count
        if ($invocacion -le $cuantas) {
            $en = if ($env:FAKE_CLAUDE_LIMIT_RESET_IN) { [int]$env:FAKE_CLAUDE_LIMIT_RESET_IN } else { -600 }
            $vence = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $en
            Write-Output ('{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"' +
                          $env:FAKE_CLAUDE_LIMIT + '","resetsAt":' + $vence + '}}')
            Write-Output '{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","api_error_status":429}'
            exit 1
        }
    }

    $motivo = if ($env:FAKE_CLAUDE_REASON) { $env:FAKE_CLAUDE_REASON } else { 'la sesion hizo lo suyo' }

    # El 'init' dice el modo en el que quedo la sesion. Como el CLI real cuando el modo esta
    # disponible, repite el '--permission-mode' que se pidio; FAKE_CLAUDE_PERMISSION_MODE lo
    # pisa -- 'default' es lo que MIDE el CLI real con el modo auto apagado -- y 'sin-campo'
    # emite un 'init' que no lo trae.
    $iModo = [array]::IndexOf($args, '--permission-mode')
    $modoInit = if ($env:FAKE_CLAUDE_PERMISSION_MODE) { $env:FAKE_CLAUDE_PERMISSION_MODE }
                elseif ($iModo -ge 0) { $args[$iModo + 1] } else { 'default' }
    if ($modoInit -eq 'sin-campo') {
        Write-Output '{"type":"system","subtype":"init","session_id":"x"}'
    } else {
        # Y dice a que version resolvio el alias, como el CLI real. El numero es inventado a
        # proposito: el runner no tiene que conocer ninguno.
        $modeloInit = "claude-$($args[[array]::IndexOf($args, '--model') + 1])-99-9"
        Write-Output ('{"type":"system","subtype":"init","session_id":"x","model":"' + $modeloInit + '","permissionMode":"' + $modoInit + '"}')
    }
    Write-Output '{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"mmm"}]}}'
    Write-Output '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"git status --short"}}]}}'
    Write-Output '{"type":"assistant","message":{"content":[{"type":"text","text":"toque dos archivos"}]}}'

    $modo = if ($env:FAKE_CLAUDE_RESULT) { $env:FAKE_CLAUDE_RESULT } else { 'ok' }
    switch ($modo) {
        'sin-result'     { }
        'sin-structured' { Write-Output '{"type":"result","subtype":"success","is_error":false}' }
        default {
            $veredicto = if ($modo -eq 'raro') { 'quiza' } else { $modo }
            $cuerpo = [pscustomobject]@{
                type              = 'result'
                subtype           = 'success'
                is_error          = $false
                structured_output = [pscustomobject]@{ result = $veredicto; reason = $motivo }
            }
            Write-Output ($cuerpo | ConvertTo-Json -Compress -Depth 6)
        }
    }
}

if ($env:FAKE_CLAUDE_EXIT) { exit [int]$env:FAKE_CLAUDE_EXIT }
exit 0
'@

    return [pscustomobject]@{
        Repo       = $dir
        SeriesRoot = $seriesRoot
        Runner     = Join-Path $seriesRoot 'Run-SessionPrompts.ps1'
        FakeClaude = $fake
        Log        = Join-Path $dir 'fake-claude.log'
    }
}

function New-Serie($fixture, [string]$nombre, [hashtable]$prompts) {
    $dir = Join-Path $fixture.SeriesRoot $nombre
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    foreach ($archivo in $prompts.Keys) {
        Set-Content -LiteralPath (Join-Path $dir $archivo) -Value $prompts[$archivo] -Encoding UTF8
    }
    return $dir
}

# Los argumentos, listos para pegar en una linea de -Command. Los NOMBRES de parametro van sin
# comillas: entrecomillados, PowerShell los tomaria como valores posicionales y ligaria todo
# corrido.
function ConvertTo-ArgsCitados([string[]]$argumentos) {
    return $argumentos | ForEach-Object {
        if ($_ -match '^-[A-Za-z]') { $_ } else { "'" + ($_ -replace "'", "''") + "'" }
    }
}

# Corre un script en un pwsh hijo con la consola en Windows-1252, y devuelve lo que IMPRIMIO,
# leido de un archivo que ese mismo hijo escribe en UTF-8 explicito.
#
# Lo impreso NO se mide por el pipe del proceso hijo, a proposito: ese pipe lo decodifica la consola
# donde corre la suite, y ahi el resultado depende de como este ESA consola y no de lo que hace el
# script. MEDIDO, con el emisor mandando bytes UTF-8:
#
#   padre ANSI  + hijo ANSI  -> roto     padre ANSI  + hijo UTF-8 -> roto igual
#   padre UTF-8 + hijo ANSI  -> bien     padre UTF-8 + hijo UTF-8 -> bien
#
# O sea que por el pipe un hijo arreglado se ve roto, y uno roto se ve bien. El archivo saca esa
# variable del medio: adentro del hijo, con la codificacion escrita a mano.
function Invoke-EnConsolaAnsi([string]$script, [string[]]$argumentos, [string]$archivoSalida, [string]$stdin) {
    $citados = ConvertTo-ArgsCitados $argumentos
    $linea = "[Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(1252); " +
             "& '" + ($script -replace "'", "''") + "' " + ($citados -join ' ') +
             " *>&1 | Out-String -Width 20000 | " +
             "Set-Content -LiteralPath '" + ($archivoSalida -replace "'", "''") + "' -Encoding utf8"

    if ($null -ne $stdin) { $stdin | & pwsh -NoProfile -Command $linea | Out-Null }
    else                  { & pwsh -NoProfile -Command $linea | Out-Null }

    $texto = ''
    if (Test-Path -LiteralPath $archivoSalida) {
        $texto = Get-Content -LiteralPath $archivoSalida -Raw -Encoding UTF8
    }
    return [pscustomobject]@{ Salida = $texto; ExitCode = $LASTEXITCODE }
}

# Corre el runner en un pwsh hijo (asi el exit code y los Read-Host quedan aislados).
#
# -Prologo: codigo que corre en ESE pwsh antes del runner. Sirve para poner un doble de un cmdlet
# -- una funcion definida ahi le gana al cmdlet adentro del script --, que es como se prueba el
# chequeo de version sin salir a la red.
function Invoke-Runner($fixture, [string[]]$argumentos, [string]$stdin, [int]$fakeExit, [switch]$Legacy, [string]$Prologo,
                      [string]$fakeResult, [string]$fakeReason, [string]$fakePermissionMode,
                      [string]$fakeLimit, [int]$fakeLimitCalls, [int]$fakeLimitResetIn) {
    $env:FAKE_CLAUDE_LOG = $fixture.Log
    if ($fakeExit) { $env:FAKE_CLAUDE_EXIT = "$fakeExit" } else { Remove-Item Env:\FAKE_CLAUDE_EXIT -ErrorAction SilentlyContinue }

    # Lo que el doble va a devolver como resultado estructurado, para los casos de -Unattended.
    if ($fakeResult) { $env:FAKE_CLAUDE_RESULT = $fakeResult } else { Remove-Item Env:\FAKE_CLAUDE_RESULT -ErrorAction SilentlyContinue }
    if ($fakeReason) { $env:FAKE_CLAUDE_REASON = $fakeReason } else { Remove-Item Env:\FAKE_CLAUDE_REASON -ErrorAction SilentlyContinue }
    if ($fakePermissionMode) { $env:FAKE_CLAUDE_PERMISSION_MODE = $fakePermissionMode } else { Remove-Item Env:\FAKE_CLAUDE_PERMISSION_MODE -ErrorAction SilentlyContinue }

    # El limite de uso: que tipo, en cuantas invocaciones, y cuando vence (segundos desde ahora,
    # negativo = ya vencido, que es como se prueba el resume sin quedarse esperando).
    if ($fakeLimit) { $env:FAKE_CLAUDE_LIMIT = $fakeLimit } else { Remove-Item Env:\FAKE_CLAUDE_LIMIT -ErrorAction SilentlyContinue }
    if ($fakeLimitCalls) { $env:FAKE_CLAUDE_LIMIT_CALLS = "$fakeLimitCalls" } else { Remove-Item Env:\FAKE_CLAUDE_LIMIT_CALLS -ErrorAction SilentlyContinue }
    if ($fakeLimitResetIn) { $env:FAKE_CLAUDE_LIMIT_RESET_IN = "$fakeLimitResetIn" } else { Remove-Item Env:\FAKE_CLAUDE_LIMIT_RESET_IN -ErrorAction SilentlyContinue }

    # Ningun caso sale a la red salvo los que prueban el chequeo de version, que pasan
    # -SkipUpdateCheck explicitamente... al reves: se lo sacan.
    if (-not ($argumentos -contains '-ProbarChequeo')) {
        $argumentos = @('-SkipUpdateCheck') + $argumentos
    } else {
        $argumentos = @($argumentos | Where-Object { $_ -ne '-ProbarChequeo' })
    }

    if ($Legacy -or $Prologo) {
        # $PSNativeCommandArgumentPassing solo se puede fijar ANTES de invocar el runner, y con
        # -File no hay donde hacerlo: por eso este camino usa -Command. El -Prologo va en el
        # mismo lugar y por el mismo motivo.
        $citados = ConvertTo-ArgsCitados $argumentos
        $linea = ''
        if ($Legacy)  { $linea += "`$PSNativeCommandArgumentPassing = 'Legacy'; " }
        if ($Prologo) { $linea += "$Prologo; " }
        $linea += "& '" + ($fixture.Runner -replace "'", "''") + "' " + ($citados -join ' ')
        $todos = @('-NoProfile', '-Command', $linea)
    } else {
        $todos = @('-NoProfile', '-File', $fixture.Runner) + $argumentos
    }

    Push-Location -LiteralPath $fixture.Repo
    try {
        if ($null -ne $stdin) {
            $salida = $stdin | & pwsh @todos 2>&1
        } else {
            $salida = & pwsh @todos 2>&1
        }
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
        Remove-Item Env:\FAKE_CLAUDE_EXIT -ErrorAction SilentlyContinue
        Remove-Item Env:\FAKE_CLAUDE_RESULT -ErrorAction SilentlyContinue
        Remove-Item Env:\FAKE_CLAUDE_REASON -ErrorAction SilentlyContinue
        Remove-Item Env:\FAKE_CLAUDE_PERMISSION_MODE -ErrorAction SilentlyContinue
        Remove-Item Env:\FAKE_CLAUDE_LIMIT -ErrorAction SilentlyContinue
        Remove-Item Env:\FAKE_CLAUDE_LIMIT_CALLS -ErrorAction SilentlyContinue
        Remove-Item Env:\FAKE_CLAUDE_LIMIT_RESET_IN -ErrorAction SilentlyContinue
    }

    return [pscustomobject]@{
        Salida   = ($salida | ForEach-Object { "$_" }) -join "`n"
        ExitCode = $code
    }
}

# Lo que el doble de claude registro, una entrada por sesion.
function Get-Sesiones($fixture) {
    if (-not (Test-Path -LiteralPath $fixture.Log)) { return @() }
    return @(Get-Content -LiteralPath $fixture.Log -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
}

# El prompt es el ultimo argumento; los flags estan antes.
function Get-ArgValue($sesion, [string]$flag) {
    $a = @($sesion.Args)
    for ($i = 0; $i -lt $a.Count - 1; $i++) {
        if ($a[$i] -eq $flag) { return $a[$i + 1] }
    }
    return $null
}

function Get-PromptArg($sesion) {
    $a = @($sesion.Args)
    return $a[$a.Count - 1]
}

# El prompt tal cual, sin el salto de linea final que Set-Content le agrega al fixture.
function Get-PromptTexto($sesion) {
    return (Get-PromptArg $sesion).TrimEnd("`r", "`n")
}

# Repo git de juguete SIN nada instalado, para probar el instalador.
# Con -SinGit, la misma carpeta vacia sin repo: el destino de los casos de instalacion afuera.
function New-RepoVacio([switch]$SinGit) {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-inst-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $script:Temporales += $dir

    if (-not $SinGit) {
        git -C $dir init -q --initial-branch=main 2>&1 | Out-Null
        git -C $dir config user.email "test@example.com"
        git -C $dir config user.name "Test"
    }
    Set-Content -LiteralPath (Join-Path $dir 'README.md') -Value 'repo de prueba' -Encoding UTF8
    if (-not $SinGit) {
        git -C $dir add -A 2>&1 | Out-Null
        git -C $dir commit -qm "inicial" 2>&1 | Out-Null
    }
    return $dir
}

function Invoke-Instalador([string]$repo, [string[]]$argumentos, [string]$Prologo, [string]$stdin) {
    # Por defecto NO se lanza la sesion de Claude: los casos que la prueban pasan -ClaudeCommand
    # con el doble y sacan el -SkipClaudeMd.
    if (-not ($argumentos -contains '-ClaudeCommand')) { $argumentos = @('-SkipClaudeMd') + $argumentos }

    if ($Prologo) {
        # Mismo mecanismo que en Invoke-Runner: con -File no hay donde poner el doble del cmdlet.
        $citados = ConvertTo-ArgsCitados (@('-Repo', $repo) + $argumentos)
        $linea = "$Prologo; & '" + ($script:Instalador -replace "'", "''") + "' " + ($citados -join ' ')
        $todos = @('-NoProfile', '-Command', $linea)
    } else {
        $todos = @('-NoProfile', '-File', $script:Instalador, '-Repo', $repo) + $argumentos
    }
    if ($null -ne $stdin) { $salida = $stdin | & pwsh @todos 2>&1 }
    else                  { $salida = & pwsh @todos 2>&1 }
    return [pscustomobject]@{
        Salida   = ($salida | ForEach-Object { "$_" }) -join "`n"
        ExitCode = $LASTEXITCODE
    }
}

# --- El consumidor NATIVO de argumentos -----------------------------------
# El doble .ps1 de arriba alcanza para casi todo, pero NO para la pregunta que mas importa de
# este script: si el texto del prompt cruza intacto la linea de comandos de Windows. Un .ps1 se
# invoca DENTRO del mismo proceso, asi que ni siquiera hay linea de comandos que cruzar.
#
# Para eso hace falta un .exe de verdad, que lea sus argumentos como los lee claude.exe (o sea,
# con CommandLineToArgvW). Se compila uno minusculo, una sola vez por corrida de la suite.
#
# Lo compila Windows PowerShell 5.1: PowerShell 7 saco el soporte de -OutputType
# ConsoleApplication, y 5.1 viene con Windows, asi que no agrega ninguna dependencia nueva. Es el
# unico uso de 5.1 en todo el proyecto, y es para CONSTRUIR el doble, no para correr el runner
# (que 5.1 no puede correr, y hay un caso que lo verifica).
# El .exe imprime, en una linea JSON por invocacion, su directorio de trabajo y CADA argumento
# tal como se lo entrego el sistema operativo. Si el prompt llega partido en la comilla, se ve.
$script:FuenteEco = @'
$ErrorActionPreference = 'Stop'
$fuente = @"
using System;
using System.IO;
using System.Text;

class Eco {
    static string J(string s) {
        return s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", "\\r").Replace("\n", "\\n");
    }
    static int Main(string[] args) {
        string log = Environment.GetEnvironmentVariable("FAKE_CLAUDE_LOG");
        StringBuilder sb = new StringBuilder();
        sb.Append("{\"Cwd\":\"").Append(J(Environment.CurrentDirectory)).Append("\",\"Args\":[");
        for (int i = 0; i < args.Length; i++) {
            if (i > 0) sb.Append(",");
            sb.Append("\"").Append(J(args[i])).Append("\"");
        }
        sb.Append("]}");
        File.AppendAllText(log, sb.ToString() + Environment.NewLine, new UTF8Encoding(false));

        // Modo -Unattended: emite el stream NDJSON como 'claude -p --output-format stream-json',
        // en bytes UTF-8 escritos directo al stdout (sin pasar por Console.OutputEncoding, para
        // que lo que se mide sea la decodificacion DEL RUNNER y nada mas).
        string stream = Environment.GetEnvironmentVariable("FAKE_CLAUDE_STREAM");
        string streamJson = Environment.GetEnvironmentVariable("FAKE_CLAUDE_STREAM_JSON");
        if (!string.IsNullOrEmpty(stream) || !string.IsNullOrEmpty(streamJson)) {
            string razon = !string.IsNullOrEmpty(streamJson) ? streamJson : J(stream);
            Stream so = Console.OpenStandardOutput();
            UTF8Encoding u8 = new UTF8Encoding(false);
            string[] lineas = new string[] {
                "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"x\",\"permissionMode\":\"auto\"}",
                "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"Bash\",\"input\":{\"command\":\"echo hola\"}}]}}",
                "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"structured_output\":{\"result\":\"ok\",\"reason\":\"" + razon + "\"}}"
            };
            foreach (string l in lineas) {
                byte[] b = u8.GetBytes(l + "\n");
                so.Write(b, 0, b.Length);
            }
            so.Flush();
        }

        string codigo = Environment.GetEnvironmentVariable("FAKE_CLAUDE_EXIT");
        return string.IsNullOrEmpty(codigo) ? 0 : int.Parse(codigo);
    }
}
"@
Add-Type -TypeDefinition $fuente -OutputAssembly $args[0] -OutputType ConsoleApplication
'@

$script:EcoExe = $null
$script:EcoMotivo = $null

function Initialize-EcoExe {
    if ($script:EcoExe -or $script:EcoMotivo) { return }

    $ps51 = Get-Command powershell.exe -ErrorAction SilentlyContinue
    if (-not $ps51) {
        $script:EcoMotivo = "no encontre powershell.exe (Windows PowerShell 5.1), que es lo que compila el .exe de prueba"
        return
    }

    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-eco-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $script:Temporales += $dir

    $exe = Join-Path $dir 'eco-claude.exe'
    $compilador = Join-Path $dir 'compilar.ps1'
    Set-Content -LiteralPath $compilador -Encoding UTF8 -Value $script:FuenteEco

    & $ps51.Source -NoProfile -ExecutionPolicy Bypass -File $compilador $exe 2>&1 | Out-Null

    if (Test-Path -LiteralPath $exe) {
        $script:EcoExe = $exe
    } else {
        $script:EcoMotivo = "no pude compilar el .exe de prueba con Windows PowerShell 5.1"
    }
}

# Shim .cmd al estilo del que deja npm: reenvia %* a un ejecutable nativo. Es el otro camino que
# el runner tiene que reconocer, porque ahi PowerShell NO escapa por su cuenta.
function New-EcoShim($fixture) {
    # El .exe se copia AL LADO del shim y con el mismo nombre base: es la forma que tiene una
    # instalacion real (claude.cmd junto a claude.exe), y es lo que el runner busca para
    # esquivar el shim.
    $exeAlLado = Join-Path $fixture.Repo 'eco-claude.exe'
    Copy-Item -LiteralPath $script:EcoExe -Destination $exeAlLado -Force

    $shim = Join-Path $fixture.Repo 'eco-claude.cmd'
    Set-Content -LiteralPath $shim -Encoding ASCII -Value @(
        '@echo off',
        ('"' + $exeAlLado + '" %*')
    )
    return $shim
}

# --- El release de mentira -------------------------------------------------
# Para probar la instalacion y la actualizacion desde un release sin depender de GitHub: se arma
# un .zip con la misma forma que el zipball de un tag (una carpeta arriba con todo adentro), y
# un JSON con la forma de la respuesta de la API.
function New-ReleaseFalso([string]$version) {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-rel-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $adentro = Join-Path $dir "RunSessionPrompts-$version"
    New-Item -ItemType Directory -Path $adentro -Force | Out-Null
    $script:Temporales += $dir

    $productoRaiz = Split-Path -Parent $PSScriptRoot
    Copy-Item -LiteralPath (Join-Path $productoRaiz 'Run-SessionPrompts.ps1') -Destination $adentro
    Copy-Item -LiteralPath (Join-Path $productoRaiz 'Install-SessionPrompts.ps1') -Destination $adentro
    Copy-Item -LiteralPath (Join-Path $productoRaiz 'templates') -Destination $adentro -Recurse

    # La version que dice el runner del "release" tiene que ser la del tag.
    $runner = Join-Path $adentro 'Run-SessionPrompts.ps1'
    $texto = Get-Content -LiteralPath $runner -Raw -Encoding UTF8
    $texto = [regex]::Replace($texto, "(?m)^\s*\`$script:RunnerVersion\s*=\s*'[^']+'", "`$script:RunnerVersion = '$version'")
    Set-Content -LiteralPath $runner -Value $texto -Encoding UTF8 -NoNewline

    $zip = Join-Path $dir "release-$version.zip"
    Compress-Archive -Path $adentro -DestinationPath $zip -Force

    $json = Join-Path $dir 'releases-latest.json'
    Set-Content -LiteralPath $json -Value ("{`"tag_name`": `"v$version`"}") -Encoding UTF8

    return [pscustomobject]@{ Zip = $zip; Json = $json; Version = $version }
}

# Doble de 'gh': anota cada invocacion, y contesta el tag que le digan (o falla, si no le dicen
# ninguno). Va primero en el PATH del hijo, asi que los casos son deterministas: no importa si la
# maquina que corre la suite tiene 'gh' instalado.
function New-GhFalso([string]$dirBase, [string]$tag) {
    $dir = Join-Path $dirBase 'fake-gh'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null

    $lineas = @('Add-Content -LiteralPath $env:FAKE_GH_LOG -Value ($args -join " ") -Encoding UTF8')
    if ([string]::IsNullOrWhiteSpace($tag)) {
        $lineas += 'exit 1'
    } else {
        $lineas += ('Write-Output ''{ "tag_name": "' + $tag + '" }''')
        $lineas += 'exit 0'
    }
    Set-Content -LiteralPath (Join-Path $dir 'gh.ps1') -Value ($lineas -join "`r`n") -Encoding UTF8

    return [pscustomobject]@{ Dir = $dir; Log = (Join-Path $dirBase 'fake-gh.log') }
}

# Dobles de los dos cmdlets que salen a la red. El de "sin red" tira lo que tira una conexion que
# no llega a ningun lado; el de "404" tira lo que tira un servidor que CONTESTO que no. La
# diferencia entre los dos es lo unico que decide si el runner reintenta con 'gh'.
$script:SinRedStub = 'function Invoke-RestMethod { param($Uri, $TimeoutSec, $Headers) throw [System.Net.Http.HttpRequestException]::new("sin red") }; ' +
                     'function Invoke-WebRequest { param($Uri, $OutFile, $TimeoutSec, $Headers) throw [System.Net.Http.HttpRequestException]::new("sin red") }'

$script:Respuesta404Stub = 'function Invoke-RestMethod { param($Uri, $TimeoutSec, $Headers) throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("404", [System.Net.Http.HttpResponseMessage]::new(404)) }'

# Corre el runner con el chequeo de version ENCENDIDO pero sin tocar la red: el doble de gh
# primero en el PATH, un perfil nuevo para que el cache diario no saltee el chequeo, y el cmdlet
# HTTP reemplazado por el stub.
function Invoke-RunnerSinRed($fixture, [string[]]$argumentos, [string]$stub, $gh, [string]$stdin) {
    $perfil = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-perfil-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $perfil -Force | Out-Null
    $script:Temporales += $perfil

    $pathOriginal = $env:PATH
    $localAppDataOriginal = $env:LOCALAPPDATA
    $env:PATH = $gh.Dir + [System.IO.Path]::PathSeparator + $env:PATH
    $env:LOCALAPPDATA = $perfil
    $env:FAKE_GH_LOG = $gh.Log
    try {
        return Invoke-Runner $fixture (@('-ProbarChequeo') + $argumentos) $stdin -Prologo $stub
    } finally {
        $env:PATH = $pathOriginal
        $env:LOCALAPPDATA = $localAppDataOriginal
        Remove-Item Env:\FAKE_GH_LOG -ErrorAction SilentlyContinue
    }
}

# --- Casos ----------------------------------------------------------------

Write-Host "Run-SessionPrompts -- suite de tests" -ForegroundColor Cyan
Write-Host "Runner: $script:Runner`n" -ForegroundColor DarkGray

Test-Case "-Version imprime la version y sale 0" {
    $f = New-Fixture
    $r = Invoke-Runner $f @('-Version')
    Assert-Equal 0 $r.ExitCode "exit code"
    Assert-Match 'Run-SessionPrompts \d+\.\d+\.\d+' $r.Salida "no imprimio la version"
}

Test-Case "corre los prompts en orden numerico (10 despues de 2) y con el nombre de sesion" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-orden' @{
        '01-uno.md'   = 'prompt uno'
        '02-dos.md'   = 'prompt dos'
        '10-diez.md'  = 'prompt diez'
    }
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 3 $s.Count "cantidad de sesiones"
    Assert-Equal 'prompt uno'  (Get-PromptTexto $s[0]) "primera sesion"
    Assert-Equal 'prompt dos'  (Get-PromptTexto $s[1]) "segunda sesion"
    Assert-Equal 'prompt diez' (Get-PromptTexto $s[2]) "tercera sesion (10 va ultimo, no despues de 1)"
    Assert-Match '== Sesion 1 de 3: 01-uno\.md  \[' $r.Salida "inicio de la primera"
    Assert-Match '== Sesion 3 de 3: 10-diez\.md  \[' $r.Salida "inicio de la ultima"
    Assert-Match 'Cerrada sesion 1 de 3: 01-uno\.md \(\d\d:\d\d:\d\d\)\.' $r.Salida "cierre de la primera"
    Assert-Match 'Cerrada sesion 3 de 3: 10-diez\.md \(' $r.Salida "cierre de la ultima: cuenta sesiones, no usa el numero del prompt"
    Assert-Equal 'serie-orden/01-uno' (Get-ArgValue $s[0] '--name') "nombre de sesion"
    Assert-Equal 'serie-orden/01-uno' (Get-ArgValue $s[0] '--rc') "nombre de Remote Control"
}

Test-Case "las sesiones corren paradas en la raiz del repo, no en la carpeta de series" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-cwd' @{ '01-uno.md' = 'x' }
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    $esperado = (Get-Item -LiteralPath $f.Repo).FullName
    Assert-Equal $esperado (Get-Item -LiteralPath $s[0].Cwd).FullName "directorio de trabajo"
}

Test-Case "-StartFrom saltea los anteriores y, si llega al ultimo, marca la serie terminada" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-desde' @{
        '01-uno.md'  = 'uno'
        '02-dos.md'  = 'dos'
        '03-tres.md' = 'tres'
    }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') -Encoding UTF8 -Value @(
        '# estado',
        'pendiente 1 serie-desde'
    )

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '2', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 2 $s.Count "cantidad de sesiones"
    Assert-Equal 'dos' (Get-PromptTexto $s[0]) "arranca en el 02"
    Assert-Match '== Sesion 1 de 2: 02-dos\.md  \[' $r.Salida "el inicio cuenta las sesiones de esta corrida"
    Assert-Match 'Cerrada sesion 1 de 2: 02-dos\.md \(' $r.Salida "el cierre cuenta las sesiones de esta corrida"

    $estado = Get-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') -Raw -Encoding UTF8
    Assert-Match 'terminada - serie-desde' $estado "una corrida que llego al ultimo prompt marca terminada aunque haya empezado por el 02"
}

Test-Case "una corrida que no llega al ultimo prompt deja la serie pendiente" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-parcial' @{
        '01-uno.md' = 'uno'
        '02-dos.md' = 'dos'
    }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') -Encoding UTF8 -Value @('pendiente 1 serie-parcial')

    # Solo el 01: se logra borrando el 02 despues de armar el plan no se puede, asi que
    # corremos una serie de dos y cortamos con un exit code != 0 en la primera.
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude) $null 7
    Assert-Equal 7 $r.ExitCode "el exit code de la sesion se propaga"

    $s = Get-Sesiones $f
    Assert-Equal 1 $s.Count "corta en la primera que falla"

    $estado = Get-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') -Raw -Encoding UTF8
    Assert-Match 'pendiente 1 serie-parcial' $estado "la serie sigue pendiente"
}

Test-Case "el texto del prompt llega intacto: comillas, acentos y backslashes" {
    $f = New-Fixture
    $texto = 'El legacy loguea "Session ended" y la ruta es C:\temp\x. Acentos: sesion terminada, anio.'
    $serie = New-Serie $f 'serie-comillas' @{ '01-cita.md' = $texto }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    $recibido = (Get-PromptArg $s[0]).TrimEnd("`r", "`n")
    Assert-Equal $texto $recibido "el prompt tiene que llegar sin escapado extra"
    Assert-NotMatch '\\"' $recibido "no debe llegar con las comillas escapadas"
}

Test-Case "modelo-sugerido menor que el base baja el modelo de esa sesion, sin preguntar" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-modelo' @{
        '01-juzga.md'   = 'sin marca'
        '02-escribe.md' = "<!-- modelo-sugerido: sonnet -->`n`nescribe nomas"
    }
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 'opus'   (Get-ArgValue $s[0] '--model') "la sesion sin marca usa el modelo base"
    Assert-Equal 'sonnet' (Get-ArgValue $s[1] '--model') "la sesion con marca menor baja a Sonnet"
    Assert-Match 'baja desde Opus\)' $r.Salida "el plan tiene que decir por que bajo"
}

Test-Case "modelo-sugerido mayor que el base pregunta, y la respuesta por defecto usa el sugerido" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-sube' @{
        '01-juzga.md' = "<!-- modelo-sugerido: opus -->`n`njuzga"
    }
    # Enter en la pregunta del modelo (= usar el sugerido).
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'sonnet', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude) "`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'sugiere modelo Opus y la corrida esta en Sonnet\.' $r.Salida "tiene que avisar antes de arrancar"

    $s = Get-Sesiones $f
    Assert-Equal 'opus' (Get-ArgValue $s[0] '--model') "con Enter usa el sugerido"
}

Test-Case "haiku es el escalon mas bajo: baja solo desde sonnet, y desde haiku subir se pregunta" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-haiku' @{
        '01-tramite.md' = "<!-- modelo-sugerido: haiku -->`n`nrenombra"
        '02-escribe.md' = "<!-- modelo-sugerido: sonnet -->`n`nescribe"
    }
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'sonnet', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    $s = Get-Sesiones $f
    Assert-Equal 'haiku'  (Get-ArgValue $s[0] '--model') "la marca baja a haiku"
    Assert-Equal 'sonnet' (Get-ArgValue $s[1] '--model') "la otra queda en el tope"
    Assert-Match 'baja desde Sonnet\)' $r.Salida "sin preguntar, y diciendo por que"

    # Con la corrida en haiku, la que pide sonnet pregunta. '2' = correrla igual con el tope.
    Remove-Item -LiteralPath $f.Log
    $r2 = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'haiku', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude) "2`n"
    Assert-Equal 0 $r2.ExitCode "exit code (tope haiku). Salida:`n$($r2.Salida)"
    Assert-Match 'sugiere modelo Sonnet y la corrida esta en Haiku\.' $r2.Salida "tiene que preguntar"
    Assert-Equal 'haiku' (Get-ArgValue (Get-Sesiones $f)[1] '--model') "y respetar la respuesta"
}

Test-Case "ni el runner ni el instalador fijan la version de un modelo" {
    # El alias viaja tal cual y la version la resuelve el CLI. Un id completo en cualquiera de los
    # dos vuelve a atar cada modelo nuevo a una version del runner, que es lo que se saco.
    foreach ($archivo in @('Run-SessionPrompts.ps1', 'Install-SessionPrompts.ps1')) {
        $texto = Get-Content -LiteralPath (Join-Path (Split-Path $PSScriptRoot -Parent) $archivo) -Raw -Encoding UTF8
        Assert-NotMatch '(?i)(claude-)?(opus|sonnet|haiku)[- ]\d' $texto "$archivo no puede nombrar una version"
    }
}

Test-Case "los flags de permisos y effort van en todas las sesiones" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-flags' @{ '01-uno.md' = 'x' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'max', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    $s = Get-Sesiones $f
    Assert-Equal 'max' (Get-ArgValue $s[0] '--effort') "effort"
    Assert-Equal 'acceptEdits' (Get-ArgValue $s[0] '--permission-mode') "por defecto acceptEdits"

    Remove-Item -LiteralPath $f.Log
    $r2 = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-FullAuto', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r2.ExitCode "exit code (FullAuto). Salida:`n$($r2.Salida)"
    $s2 = Get-Sesiones $f
    Assert-True (@($s2[0].Args) -contains '--dangerously-skip-permissions') "-FullAuto tiene que pasar --dangerously-skip-permissions"
    Assert-True (-not (@($s2[0].Args) -contains '--permission-mode')) "-FullAuto no lleva --permission-mode"
}

Test-Case "-Auto es el atajo de -PermissionMode auto, y 'auto' no es 'acceptEdits'" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-auto' @{ '01-uno.md' = 'x'; '02-dos.md' = 'y' }
    $base = @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)

    $r = Invoke-Runner $f ($base + '-Auto')
    Assert-Equal 0 $r.ExitCode "exit code (-Auto). Salida:`n$($r.Salida)"
    $s = Get-Sesiones $f
    Assert-Equal 'auto' (Get-ArgValue $s[0] '--permission-mode') "-Auto tiene que pasar --permission-mode auto"
    Assert-Equal 'auto' (Get-ArgValue $s[1] '--permission-mode') "y en TODAS las sesiones de la corrida"

    # El mismo modo, escrito largo.
    Remove-Item -LiteralPath $f.Log
    $r2 = Invoke-Runner $f ($base + @('-PermissionMode', 'auto'))
    Assert-Equal 0 $r2.ExitCode "exit code (-PermissionMode auto). Salida:`n$($r2.Salida)"
    Assert-Equal 'auto' (Get-ArgValue (Get-Sesiones $f)[0] '--permission-mode') "-PermissionMode auto"

    # Y otro de los seis, para que el parametro no sea un booleano disfrazado.
    Remove-Item -LiteralPath $f.Log
    $r3 = Invoke-Runner $f ($base + @('-PermissionMode', 'plan'))
    Assert-Equal 0 $r3.ExitCode "exit code (-PermissionMode plan). Salida:`n$($r3.Salida)"
    Assert-Equal 'plan' (Get-ArgValue (Get-Sesiones $f)[0] '--permission-mode') "-PermissionMode plan"
}

Test-Case "un modo de permisos que no existe corta, venga del parametro o de la configuracion" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-modo-malo' @{ '01-uno.md' = 'x' }
    $base = @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)

    # Por parametro lo ataja el ValidateSet, antes de que el script corra.
    $r = Invoke-Runner $f ($base + @('-PermissionMode', 'autoo'))
    Assert-True ($r.ExitCode -ne 0) "un modo inexistente no puede pasar"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"

    # Por configuracion lo ataja el script, y tiene que decir cuales valen.
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "permissionMode": "autoo" }'
    $r2 = Invoke-Runner $f $base
    Assert-True ($r2.ExitCode -ne 0) "un modo inexistente en la configuracion tampoco"
    Assert-Match 'acceptEdits' $r2.Salida "el error tiene que listar los validos"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "pedir dos modos de permisos a la vez corta, y no elige uno en silencio" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-modos-en-conflicto' @{ '01-uno.md' = 'x' }
    $base = @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)

    $r = Invoke-Runner $f ($base + @('-FullAuto', '-Auto'))
    Assert-True ($r.ExitCode -ne 0) "-FullAuto con -Auto tiene que cortar"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"

    $r2 = Invoke-Runner $f ($base + @('-Auto', '-PermissionMode', 'plan'))
    Assert-True ($r2.ExitCode -ne 0) "-Auto con otro -PermissionMode tiene que cortar"

    # -Auto con -PermissionMode auto es lo MISMO, no un conflicto.
    $r3 = Invoke-Runner $f ($base + @('-Auto', '-PermissionMode', 'auto'))
    Assert-Equal 0 $r3.ExitCode "-Auto y -PermissionMode auto dicen lo mismo. Salida:`n$($r3.Salida)"
    Assert-Equal 'auto' (Get-ArgValue (Get-Sesiones $f)[0] '--permission-mode') "y el modo es auto"

    # Las dos claves juntas en el archivo tampoco tienen desempate.
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "fullAuto": true, "permissionMode": "auto" }'
    $r4 = Invoke-Runner $f $base
    Assert-True ($r4.ExitCode -ne 0) "fullAuto y permissionMode juntos en la configuracion tienen que cortar"
}

Test-Case "el modo de permisos sale de la configuracion, y un parametro explicito le gana" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-modo-config' @{ '01-uno.md' = 'x' }
    $base = @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "permissionMode": "auto" }'

    $r = Invoke-Runner $f $base
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Equal 'auto' (Get-ArgValue (Get-Sesiones $f)[0] '--permission-mode') "modo de la configuracion"

    Remove-Item -LiteralPath $f.Log
    $r2 = Invoke-Runner $f ($base + @('-PermissionMode', 'acceptEdits'))
    Assert-Equal 0 $r2.ExitCode "exit code. Salida:`n$($r2.Salida)"
    Assert-Equal 'acceptEdits' (Get-ArgValue (Get-Sesiones $f)[0] '--permission-mode') "el parametro le gana"

    # -FullAuto tambien le gana a un permissionMode del archivo.
    Remove-Item -LiteralPath $f.Log
    $r3 = Invoke-Runner $f ($base + '-FullAuto')
    Assert-Equal 0 $r3.ExitCode "exit code. Salida:`n$($r3.Salida)"
    $s3 = Get-Sesiones $f
    Assert-True (@($s3[0].Args) -contains '--dangerously-skip-permissions') "-FullAuto le gana al permissionMode del archivo"
    Assert-True (-not (@($s3[0].Args) -contains '--permission-mode')) "y no lleva --permission-mode"
}

Test-Case "-Auto le gana a un 'fullAuto': true de la configuracion" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-auto-vs-fullauto' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "fullAuto": true }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-Auto', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    $s = Get-Sesiones $f
    Assert-Equal 'auto' (Get-ArgValue $s[0] '--permission-mode') "-Auto anula el fullAuto del archivo"
    Assert-True (-not (@($s[0].Args) -contains '--dangerously-skip-permissions') ) "y no manda el flag peligroso"
}

Test-Case "el menu lista solo las series pendientes, en el orden propuesto, y saltea las que empiezan con _" {
    $f = New-Fixture
    New-Serie $f 'zeta-pendiente'   @{ '01-a.md' = 'a' } | Out-Null
    New-Serie $f 'alfa-pendiente'   @{ '01-a.md' = 'a' } | Out-Null
    New-Serie $f 'vieja-terminada'  @{ '01-a.md' = 'a' } | Out-Null
    New-Serie $f '_serie-de-ejemplo' @{ '01-a.md' = 'a' } | Out-Null

    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') -Encoding UTF8 -Value @(
        '# estado',
        'pendiente 1 zeta-pendiente',
        'pendiente 2 alfa-pendiente',
        'terminada - vieja-terminada'
    )

    # Elegimos la [1] del menu, Enter para empezar desde el primero.
    $r = Invoke-Runner $f @('-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude) "1`n`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    Assert-Match '\[1\] zeta-pendiente' $r.Salida "la [1] es la de orden 1, no la alfabeticamente primera"
    Assert-Match '\[2\] alfa-pendiente' $r.Salida "la [2] es la de orden 2"
    Assert-NotMatch 'vieja-terminada' $r.Salida "las terminadas no se listan"
    Assert-NotMatch '_serie-de-ejemplo' $r.Salida "las carpetas con _ no son series"
    Assert-Match '1 terminadas, ocultas' $r.Salida "avisa cuantas oculto"

    $s = Get-Sesiones $f
    Assert-Equal 'zeta-pendiente/01-a' (Get-ArgValue $s[0] '--name') "corrio la serie elegida"
}

Test-Case "un numero fuera del menu de series corta ahi mismo, no se toma como ruta" {
    $f = New-Fixture
    New-Serie $f 'unica' @{ '01-a.md' = 'a' } | Out-Null

    # La [7] no existe: el menu tiene una sola serie. Antes esto se tomaba como una ruta pegada
    # a mano, seguia preguntando desde-donde, modelo y effort, y recien al final decia que no
    # existe la carpeta "7".
    $r = Invoke-Runner $f @('-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude) "7`n`n"

    Assert-True ($r.ExitCode -ne 0) "tiene que cortar. Salida:`n$($r.Salida)"
    Assert-Match "Valor invalido: '7'" $r.Salida "el error tiene que nombrar lo que se tipeo"
    Assert-Match 'El menu va de 1 a 1' $r.Salida "y decir cual es el rango valido"
    Assert-NotMatch 'No existe la carpeta' $r.Salida "no se toma como ruta"
    Assert-NotMatch 'Empezar desde el numero' $r.Salida "no sigue preguntando lo que viene despues"
    Assert-Equal 0 (@(Get-Sesiones $f)).Count "no lanza ninguna sesion"
}

Test-Case "-Todas muestra tambien las terminadas" {
    $f = New-Fixture
    New-Serie $f 'vieja-terminada' @{ '01-a.md' = 'a' } | Out-Null
    New-Serie $f 'nueva' @{ '01-a.md' = 'a' } | Out-Null
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') -Encoding UTF8 -Value @(
        'terminada - vieja-terminada',
        'pendiente 1 nueva'
    )

    $r = Invoke-Runner $f @('-Todas', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude, '-DryRun') "1`n`n"
    Assert-Match 'vieja-terminada' $r.Salida "-Todas tiene que listar las terminadas"
}

Test-Case "-DryRun imprime el plan y no lanza ninguna sesion" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-seca' @{ '01-uno.md' = 'uno'; '02-dos.md' = 'dos' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude, '-DryRun')
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'no se lanza ninguna sesion' $r.Salida "tiene que decir que no lanza nada"
    Assert-Equal 0 (Get-Sesiones $f).Count "no puede haber corrido ninguna sesion"
}

# El techo de la linea de comandos es del sistema (32767 para todo: ejecutable, flags, nombre de
# sesion y prompt ya escapado), asi que los tamanios de estos casos se calculan a partir de la
# ruta del ejecutable de prueba en vez de ponerse a mano.
$script:TechoLinea = 32767 - 128

function Get-LargoDePromptQueEntra([string]$exe) {
    # Con holgura para los flags (~85) y el nombre de la sesion.
    return $script:TechoLinea - $exe.Length - 500
}

Test-Case "un prompt grande que SI entra en la linea de comandos se corre" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    $largo = Get-LargoDePromptQueEntra $script:EcoExe
    $texto = 'x' * $largo
    $serie = New-Serie $f 'serie-grande' @{ '01-grande.md' = $texto }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $script:EcoExe)
    Assert-Equal 0 $r.ExitCode "un prompt de $largo caracteres entra y tiene que correr. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal $texto (Get-PromptTexto $s[0]) "y tiene que llegar entero"
}

Test-Case "un prompt que NO entra corta con un error que dice cuanto ocupa" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    $largo = (Get-LargoDePromptQueEntra $script:EcoExe) + 1000
    $serie = New-Serie $f 'serie-pasada' @{ '01-pasada.md' = ('x' * $largo) }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $script:EcoExe)
    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match 'no entra en la linea de comandos de Windows' $r.Salida "con el motivo"
    Assert-Match 'el maximo utilizable es' $r.Salida "y con los numeros"
    Assert-Match 'Partilo en dos sesiones' $r.Salida "y con que hacer"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "el corte cuenta lo que el prompt ocupa ESCAPADO, no su largo crudo" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    # Largo crudo CHICO -- 22000 caracteres, menos que cualquier corte fijo razonable -- pero
    # con dos comillas cada tres caracteres. Cada '"' viaja como '\\"', asi que escapado ocupa
    # casi el doble y no entra. Un corte hecho sobre el largo crudo dejaria pasar esto, y la
    # sesion moriria con el error del sistema en vez de con un mensaje que diga que hacer.
    $largo = 22000
    $patron = '"a"'
    $texto = ($patron * [Math]::Ceiling($largo / $patron.Length)).Substring(0, $largo)
    $serie = New-Serie $f 'serie-comillona' @{ '01-comillona.md' = $texto }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $script:EcoExe)
    Assert-True ($r.ExitCode -ne 0) "el mismo largo crudo, pero lleno de comillas, ya no entra"
    Assert-Match 'no entra en la linea de comandos de Windows' $r.Salida "con el motivo"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "maxPromptChars de la configuracion sigue siendo un tope propio del repo" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-tope' @{ '01-mediano.md' = ('x' * 5000) }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "maxPromptChars": 1000 }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "tiene que respetar el tope del repo"
    Assert-Match 'maxPromptChars' $r.Salida "y decir de donde sale"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "la configuracion del repo fija modelo y effort sin preguntar nada" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-config' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value @'
{
  "model": "sonnet",
  "effort": "low",
  "fullAuto": true
}
'@

    # Sin -Model ni -Effort: si la config no se leyera, el script se quedaria esperando el menu.
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 'sonnet' (Get-ArgValue $s[0] '--model') "modelo de la configuracion"
    Assert-Equal 'low' (Get-ArgValue $s[0] '--effort') "effort de la configuracion"
    Assert-True (@($s[0].Args) -contains '--dangerously-skip-permissions') "fullAuto de la configuracion"
}

Test-Case "un parametro explicito le gana a la configuracion" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-config2' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "model": "sonnet", "effort": "low" }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    $s = Get-Sesiones $f
    Assert-Equal 'opus' (Get-ArgValue $s[0] '--model') "el parametro manda"
    Assert-Equal 'low' (Get-ArgValue $s[0] '--effort') "lo que no se paso sale de la configuracion"
}

Test-Case "sin -Model ni -Effort ni configuracion, los menus se muestran y Enter toma el default" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-menu' @{ '01-uno.md' = 'x' }

    # Enter en el menu de modelo y Enter en el de effort. Es el camino de la corrida a mano:
    # el ValidateSet de los parametros se revalida en cada asignacion, asi que resolver el
    # valor "no hay nada configurado" adentro de $Model / $Effort aborta el script.
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-ClaudeCommand', $f.FakeClaude) "`n`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-NotMatch 'cannot be validated' $r.Salida "el menu no puede morir validando la variable"

    $s = Get-Sesiones $f
    Assert-Equal 'opus' (Get-ArgValue $s[0] '--model') "Enter = opus"
    Assert-Equal 'high' (Get-ArgValue $s[0] '--effort') "Enter = high"
}

Test-Case "la configuracion de la plantilla, con modelo y effort en null, tambien pregunta" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-nulls' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "model": null, "effort": null }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-ClaudeCommand', $f.FakeClaude) "`n`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 'opus' (Get-ArgValue $s[0] '--model') "una clave en null es como si no estuviera"
}

Test-Case "un modelo desconocido en la configuracion corta con un error que lo nombra" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-modelo-raro' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "model": "gpt" }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "no puede arrancar con un modelo que no existe"
    Assert-Match "Modelo desconocido en la configuracion: 'gpt'" $r.Salida "el error tiene que nombrar el valor"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "un effort desconocido en la configuracion corta con un error que lo nombra" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-effort-raro' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "effort": "altisimo" }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "no puede arrancar con un effort que no existe"
    Assert-Match "Effort desconocido en la configuracion: 'altisimo'" $r.Salida "el error tiene que nombrar el valor"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "sin series que correr, un Enter en la pregunta de la carpeta corta ahi mismo" {
    $f = New-Fixture
    New-Serie $f 'serie-cerrada' @{ '01-uno.md' = 'x' } | Out-Null
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') -Encoding UTF8 `
        -Value 'terminada - serie-cerrada   # cerrada 2026-08-01'

    # Enter en "Carpeta con los prompts .md". Sin el corte, el script seguia preguntando modelo y
    # effort y recien ahi moria con "No existe la carpeta: " (sin carpeta).
    $r = Invoke-Runner $f @('-ClaudeCommand', $f.FakeClaude) "`n`n`n"
    Assert-True ($r.ExitCode -ne 0) "no hay nada que correr"
    Assert-Match 'No hay series pendientes' $r.Salida "primero avisa que estan todas terminadas"
    Assert-Match 'No elegiste ninguna carpeta' $r.Salida "y corta ahi, con un motivo"
    Assert-NotMatch 'Modelo:' $r.Salida "no puede seguir preguntando el modelo"
    Assert-NotMatch 'No existe la carpeta: *$' $r.Salida "ni morir con una ruta vacia"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "-StartFrom mas grande que el ultimo prompt corta, y dice hasta donde llega la serie" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-corta' @{ '01-uno.md' = 'uno'; '02-dos.md' = 'dos' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '9', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "un numero de inicio que no deja nada para correr tiene que cortar"
    Assert-Match 'No hay nada para correr desde el 9' $r.Salida "el error nombra el numero pedido"
    Assert-Match "tiene 2 prompts y el ultimo es el 2" $r.Salida "y dice hasta donde llega la serie"
    Assert-NotMatch 'No hay prompts .md para ejecutar' $r.Salida "no se confunde con una carpeta sin prompts"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "un numero de inicio entre dos prompts arranca en el siguiente que existe" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-salteada' @{ '01-uno.md' = 'uno'; '02-dos.md' = 'dos'; '05-cinco.md' = 'cinco' }

    # El 3 no existe como prompt, pero no es un error: se pidio "desde el 3" y el 05 esta despues.
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '3', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 1 $s.Count "corre solo el 05"
    Assert-Equal 'serie-salteada/05-cinco' (Get-ArgValue $s[0] '--name') "y arranca en el 05"
}

Test-Case "el numero de inicio se valida ANTES de preguntar el modelo y el effort" {
    $f = New-Fixture
    New-Serie $f 'unica' @{ '01-a.md' = 'a'; '02-b.md' = 'b' } | Out-Null

    # Serie [1] del menu, y despues un numero de inicio imposible. Sin -Model ni -Effort: si la
    # validacion quedara para el final, el script preguntaria las dos cosas antes de cortar.
    $r = Invoke-Runner $f @('-ClaudeCommand', $f.FakeClaude) "1`n9`n"
    Assert-True ($r.ExitCode -ne 0) "tiene que cortar. Salida:`n$($r.Salida)"
    Assert-Match 'No hay nada para correr desde el 9' $r.Salida "con el motivo"
    Assert-NotMatch 'Modelo:' $r.Salida "no llega a preguntar el modelo"
    Assert-NotMatch 'Effort:' $r.Salida "ni el effort"
}

Test-Case "-StartFrom negativo corta con un error, no se toma como 'desde el primero'" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-negativa' @{ '01-uno.md' = 'uno'; '02-dos.md' = 'dos' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '-3', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "un numero de inicio imposible no puede reinterpretarse"
    Assert-Match '-StartFrom no puede ser negativo' $r.Salida "el error tiene que decir que pasa"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "una clave desconocida en la configuracion corta, y sugiere la que quiso escribir" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-typo' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 `
        -Value '{ "modelo": "sonnet", "cualquiera": 1 }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "una clave que el script no mira no puede pasar como si nada"
    Assert-Match "clave desconocida: 'modelo'" $r.Salida "tiene que nombrar la clave"
    Assert-Match "Quisiste decir 'model'" $r.Salida "y sugerir la parecida"
    Assert-Match "clave desconocida: 'cualquiera'" $r.Salida "todas las que haya, no solo la primera"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "un valor con el tipo equivocado en la configuracion corta, diciendo que se esperaba" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-tipos' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 `
        -Value '{ "worktree": "true", "maxPromptChars": "1000", "model": 5 }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "un true entre comillas no es un booleano"
    Assert-Match "'worktree'" $r.Salida "nombra la clave booleana"
    Assert-Match 'true o false, sin comillas' $r.Salida "y dice como se escribe"
    Assert-Match "'maxPromptChars'" $r.Salida "nombra la clave numerica"
    Assert-Match "'model'" $r.Salida "nombra la clave de texto"
    Assert-Match '3 problemas' $r.Salida "los tres juntos, no de a uno por corrida"
}

Test-Case "las claves que empiezan con _ son comentarios y no molestan" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-comentada' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 `
        -Value '{ "_ayuda": "lo que sea", "_model": "texto de ayuda", "model": "sonnet", "effort": null }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Equal 'sonnet' (Get-ArgValue (Get-Sesiones $f)[0] '--model') "la clave de verdad se sigue leyendo"
}

Test-Case "la configuracion que instala el instalador pasa su propia validacion" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-plantilla' @{ '01-uno.md' = 'x' }
    $plantilla = Join-Path (Split-Path -Parent $PSScriptRoot) 'templates\session-prompts.config.json'
    Copy-Item -LiteralPath $plantilla -Destination (Join-Path $f.SeriesRoot 'session-prompts.config.json')

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "la plantilla no puede quedar en rojo contra el validador. Salida:`n$($r.Salida)"
    Assert-Equal 1 (Get-Sesiones $f).Count "y la corrida sale normal"
}

Test-Case "-BaseBranch, -BranchPrefix y -WorktreeRoot sin -Worktree avisan que no se aplican" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-sin-wt' @{ '01-uno.md' = 'x' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-BaseBranch', 'main', '-WorktreeRoot', 'Z:\nada', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "avisar no es cortar: la corrida es la que se pidio. Salida:`n$($r.Salida)"
    Assert-Match '-BaseBranch, -WorktreeRoot no se aplican sin -Worktree' $r.Salida "tiene que nombrar los que se pasaron"
    Assert-NotMatch '-BranchPrefix' $r.Salida "y solo esos"
    Assert-Equal 1 (Get-Sesiones $f).Count "la sesion corre igual"
}

Test-Case "-Worktree crea el worktree de la serie y corre las sesiones adentro" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-aislada' @{ '01-uno.md' = 'uno' }
    git -C $f.Repo add -A 2>&1 | Out-Null
    git -C $f.Repo commit -qm "serie" 2>&1 | Out-Null

    $wtRoot = Join-Path (Split-Path -Parent $f.Repo) ("wt-" + (Split-Path -Leaf $f.Repo))
    $script:Temporales += $wtRoot

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Worktree', '-WorktreeRoot', $wtRoot, '-BaseBranch', 'main', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $esperado = Join-Path $wtRoot 'serie-aislada'
    Assert-True (Test-Path -LiteralPath $esperado) "el worktree tiene que existir"

    $s = Get-Sesiones $f
    Assert-Equal (Get-Item -LiteralPath $esperado).FullName (Get-Item -LiteralPath $s[0].Cwd).FullName "la sesion corre parada en el worktree"

    $ramas = git -C $f.Repo branch --list 'sesiones/serie-aislada'
    Assert-Match 'sesiones/serie-aislada' ($ramas -join "`n") "tiene que existir la rama de la serie"

    # Segunda corrida: reutiliza el worktree en vez de fallar.
    Remove-Item -LiteralPath $f.Log
    $r2 = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                             '-Worktree', '-WorktreeRoot', $wtRoot, '-BaseBranch', 'main', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r2.ExitCode "segunda corrida. Salida:`n$($r2.Salida)"
    Assert-Match 'Worktree existente, lo reutilizo' $r2.Salida "tiene que reutilizarlo"

    git -C $f.Repo worktree remove --force $esperado 2>&1 | Out-Null
}

Test-Case "-Worktree se niega a crear el worktree adentro del checkout principal" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-adentro' @{ '01-uno.md' = 'uno' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Worktree', '-WorktreeRoot', (Join-Path $f.Repo 'wt'), '-BaseBranch', 'main', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match 'caeria DENTRO del checkout principal' $r.Salida "con el motivo"
}

Test-Case "una carpeta sin prompts numerados no es una serie ejecutable" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-vacia' @{ 'README.md' = 'no soy un prompt'; 'ESTADO.md' = 'tampoco' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match 'No hay prompts .md para ejecutar' $r.Salida "con el motivo"
}

# --- Afuera de un repo git -------------------------------------------------
# Hasta la 2.1.2 esto cortaba con "no esta dentro de un repo git". Ahora corre: lo unico que
# necesita git es -Worktree. Lo que estos casos cuidan es que no corra en cualquier lado -- la
# carpeta donde queda parada una serie entera se dice, o se confirma, pero no se elige callada.

Test-Case "una serie instalada afuera de un repo git corre, parada en el proyecto" {
    $f = New-Fixture -SinGit
    $serie = New-Serie $f 'serie-suelta' @{ '01-uno.md' = 'uno' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 1 $s.Count "tiene que correr la sesion"
    # El abuelo de la raiz de series: con el andamiaje en '<X>\docs\session-prompts', eso es '<X>',
    # exactamente lo que devolveria --show-toplevel adentro de un repo.
    Assert-Equal (Get-Item -LiteralPath $f.Repo).FullName (Get-Item -LiteralPath $s[0].Cwd).FullName "la sesion se para en la raiz del proyecto"
}

Test-Case "la carpeta deducida se imprime, no se elige en silencio" {
    $f = New-Fixture -SinGit
    $serie = New-Serie $f 'serie-suelta' @{ '01-uno.md' = 'uno' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Match 'no esta dentro de un repo git' $r.Salida "tiene que decir que no hay repo"
    Assert-Match ([regex]::Escape((Get-Item -LiteralPath $f.Repo).FullName)) $r.Salida "y cual es la carpeta que eligio"
}

Test-Case "-WorkDir le gana a la deduccion" {
    $f = New-Fixture -SinGit
    $serie = New-Serie $f 'serie-suelta' @{ '01-uno.md' = 'uno' }
    $otra = Join-Path $f.Repo 'otro-lado'
    New-Item -ItemType Directory -Path $otra -Force | Out-Null

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-WorkDir', $otra, '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal (Get-Item -LiteralPath $otra).FullName (Get-Item -LiteralPath $s[0].Cwd).FullName "la sesion tiene que correr en la carpeta pedida"
}

Test-Case "la clave workDir del config fija donde corren las sesiones" {
    $f = New-Fixture -SinGit
    $serie = New-Serie $f 'serie-suelta' @{ '01-uno.md' = 'uno' }
    $otra = Join-Path $f.Repo 'desde-el-config'
    New-Item -ItemType Directory -Path $otra -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 `
                -Value ('{ "workDir": ' + (ConvertTo-Json $otra) + ' }')

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal (Get-Item -LiteralPath $otra).FullName (Get-Item -LiteralPath $s[0].Cwd).FullName "la sesion tiene que correr donde dice el config"
}

Test-Case "un workDir que no existe corta, diciendo de donde salio" {
    $f = New-Fixture -SinGit
    $serie = New-Serie $f 'serie-suelta' @{ '01-uno.md' = 'uno' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-WorkDir', 'Z:\no\existe', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match 'El directorio de trabajo no existe' $r.Salida "con el motivo"
    Assert-Match '-WorkDir' $r.Salida "y de donde salio la carpeta"
    Assert-Equal 0 (Get-Sesiones $f).Count "sin lanzar ninguna sesion"
}

Test-Case "-Worktree afuera de un repo corta, en vez de correr sin el aislamiento que se pidio" {
    $f = New-Fixture -SinGit
    $serie = New-Serie $f 'serie-suelta' @{ '01-uno.md' = 'uno' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Worktree', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match '-Worktree pide un git worktree' $r.Salida "con el motivo"
    Assert-Equal 0 (Get-Sesiones $f).Count "sin lanzar ninguna sesion"
}

Test-Case "el worktree pedido desde el config tambien corta, y nombra el config" {
    $f = New-Fixture -SinGit
    $serie = New-Serie $f 'serie-suelta' @{ '01-uno.md' = 'uno' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') `
                -Value '{ "worktree": true }' -Encoding UTF8

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match "la clave 'worktree' de session-prompts.config.json" $r.Salida "tiene que decir de donde salio"
}

Test-Case "al cerrar una serie afuera de un repo no se sugiere ningun comando de git" {
    $f = New-Fixture -SinGit
    $serie = New-Serie $f 'serie-suelta' @{ '01-uno.md' = 'uno' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') `
                -Value "pendiente 1 serie-suelta" -Encoding UTF8

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match "'serie-suelta' marcada terminada" $r.Salida "la serie se cierra igual"
    Assert-NotMatch 'git -C' $r.Salida "un comando que no anda es peor que no decir nada"
}

Test-Case "una serie suelta, sin andamiaje, corre parada en la carpeta que la contiene" {
    # El camino 'sin instalar' del README: -PromptsPath a una carpeta cualquiera. Ahi subir dos
    # niveles se iria a una carpeta que no tiene nada que ver con la serie.
    $f = New-Fixture -SinGit
    $suelto = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-suelto-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path (Join-Path $suelto 'serie') -Force | Out-Null
    $script:Temporales += $suelto
    Set-Content -LiteralPath (Join-Path $suelto 'serie\01-uno.md') -Value 'x' -Encoding UTF8

    $r = Invoke-Runner $f @('-PromptsPath', (Join-Path $suelto 'serie'), '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal (Get-Item -LiteralPath $suelto).FullName (Get-Item -LiteralPath $s[0].Cwd).FullName "la sesion se para en la carpeta que contiene la serie"
}

Test-Case "adentro de un repo git nada de esto cambia: no se deduce ni se avisa" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-con-repo' @{ '01-uno.md' = 'uno' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-NotMatch 'no esta dentro de un repo git' $r.Salida "adentro de un repo no hay nada que avisar"

    $s = Get-Sesiones $f
    Assert-Equal (Get-Item -LiteralPath $f.Repo).FullName (Get-Item -LiteralPath $s[0].Cwd).FullName "la sesion se para en la raiz del repo"
}

Test-Case "el instalador deja el runner, las plantillas y los moldes en un repo limpio" {
    $repo = New-RepoVacio
    $r = Invoke-Instalador $repo @()
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $destino = Join-Path $repo 'docs\session-prompts'
    foreach ($archivo in @('Run-SessionPrompts.ps1', 'README.md', 'series-estado.txt',
                           'session-prompts.config.json', '.session-prompts-version',
                           '_plantillas\plantilla-session-prompt.md')) {
        Assert-True (Test-Path -LiteralPath (Join-Path $destino $archivo)) "falta $archivo"
    }

    $marca = Get-Content -LiteralPath (Join-Path $destino '.session-prompts-version') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Match '^\d+\.\d+\.\d+$' $marca.version "la marca tiene que guardar la version"
}

Test-Case "el instalador respeta la carpeta Docs/ si el repo ya usa esa convencion" {
    $repo = New-RepoVacio
    New-Item -ItemType Directory -Path (Join-Path $repo 'Docs\session-prompts') -Force | Out-Null

    $r = Invoke-Instalador $repo @()
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-True (Test-Path -LiteralPath (Join-Path $repo 'Docs\session-prompts\Run-SessionPrompts.ps1')) "tenia que instalar en Docs/"

    # En Windows 'docs' y 'Docs' son la MISMA carpeta, asi que Test-Path no distingue: lo que
    # se verifica es que no haya nacido una segunda carpeta con el otro nombre.
    $carpetas = @(Get-ChildItem -LiteralPath $repo -Directory | Where-Object { $_.Name -like 'docs' })
    Assert-Equal 1 $carpetas.Count "no tenia que crear una segunda carpeta de documentacion"
    Assert-Equal 'Docs' $carpetas[0].Name "tenia que respetar el nombre que el repo ya usaba"
}

Test-Case "reinstalar actualiza el runner y NO pisa la configuracion del repo" {
    $repo = New-RepoVacio
    Invoke-Instalador $repo @() | Out-Null

    $config = Join-Path $repo 'docs\session-prompts\session-prompts.config.json'
    Set-Content -LiteralPath $config -Value '{ "model": "sonnet" }' -Encoding UTF8

    $r = Invoke-Instalador $repo @()
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match '"model": "sonnet"' (Get-Content -LiteralPath $config -Raw -Encoding UTF8) "la configuracion del repo no se pisa"
}

Test-Case "el instalador se niega a pisar un runner modificado a mano" {
    $repo = New-RepoVacio
    Invoke-Instalador $repo @() | Out-Null

    $runner = Join-Path $repo 'docs\session-prompts\Run-SessionPrompts.ps1'
    Add-Content -LiteralPath $runner -Value '# cambio local del repo'
    $antes = (Get-FileHash -LiteralPath $runner).Hash

    $r = Invoke-Instalador $repo @()
    Assert-Equal 2 $r.ExitCode "tiene que salir con 2"
    Assert-Match 'MODIFICADO' $r.Salida "con el motivo"
    Assert-Equal $antes (Get-FileHash -LiteralPath $runner).Hash "no puede haber tocado el runner"

    # Con -Force si lo pisa, dejando una copia.
    $r2 = Invoke-Instalador $repo @('-Force')
    Assert-Equal 0 $r2.ExitCode "con -Force. Salida:`n$($r2.Salida)"
    Assert-True (Test-Path -LiteralPath "$runner.bak") "tiene que dejar el .bak"
    Assert-True ($antes -ne (Get-FileHash -LiteralPath $runner).Hash) "con -Force tiene que actualizarlo"
}

Test-Case "un checkout con autocrlf no convierte al runner ni al README en modificados" {
    # El repo destino tipico de Windows: core.autocrlf=true y ningun .gitattributes, que es el
    # default de Git for Windows. Al hacer checkout, git reescribe los finales de linea. El
    # contenido es el mismo -- y al runner no le afecta, ni siquiera lee el README -- pero los
    # bytes cambian. Con el hash de los bytes, cualquier clon nuevo del destino frenaba la
    # actualizacion con exit 2 y dejaba de actualizar el README en silencio.
    $repo = New-RepoVacio
    git -C $repo config core.autocrlf true
    Invoke-Instalador $repo @() | Out-Null

    $destino = Join-Path $repo 'docs\session-prompts'
    $runner  = Join-Path $destino 'Run-SessionPrompts.ps1'
    $readme  = Join-Path $destino 'README.md'

    git -C $repo add -A 2>&1 | Out-Null
    git -C $repo commit -qm "andamiaje" 2>&1 | Out-Null

    # Un clon nuevo, o cualquier checkout: git reescribe el archivo desde el indice.
    Remove-Item -LiteralPath $runner, $readme -Force
    git -C $repo checkout -- . 2>&1 | Out-Null

    $eranCrLf = ((Get-Content -LiteralPath $runner -Raw) -match "`r`n") -and
                ((Get-Content -LiteralPath $readme -Raw) -match "`r`n")
    if (-not $eranCrLf) { Skip-Case "el git de esta maquina no convirtio a CRLF con autocrlf=true" }

    $r = Invoke-Instalador $repo @()
    Assert-Equal 0 $r.ExitCode "un cambio de finales de linea no puede frenar la actualizacion. Salida:`n$($r.Salida)"
    Assert-NotMatch 'MODIFICADO'     $r.Salida "el runner no lo toco nadie"
    Assert-NotMatch 'ya tiene uno propio' $r.Salida "el README lo puso este instalador"
    Assert-Match    'sin modificar'  $r.Salida "tiene que reconocerlo como suyo"
}

Test-Case "una marca vieja, con el hash de los bytes, sigue reconociendo lo que instalo" {
    # Las marcas de 1.6.0 y anteriores guardan el hash de los BYTES. Si el archivo instalado tenia
    # CRLF -- como el runner que viene en el zip del release -- ese hash no coincide con el del
    # contenido normalizado, y sin la compatibilidad hacia atras la primera corrida del instalador
    # nuevo veria como modificado todo lo que dejo el viejo.
    $repo = New-RepoVacio
    Invoke-Instalador $repo @() | Out-Null

    $destino = Join-Path $repo 'docs\session-prompts'
    $runner  = Join-Path $destino 'Run-SessionPrompts.ps1'
    $readme  = Join-Path $destino 'README.md'
    $marca   = Join-Path $destino '.session-prompts-version'

    foreach ($f in @($runner, $readme)) {
        $texto = [System.IO.File]::ReadAllText($f) -replace "`r`n", "`n" -replace "`n", "`r`n"
        [System.IO.File]::WriteAllText($f, $texto)
    }

    # La marca como la escribia el instalador viejo: hash de los bytes, y sin el campo hashDe.
    $vieja = Get-Content -LiteralPath $marca -Raw -Encoding UTF8 | ConvertFrom-Json
    $vieja.runnerHash = (Get-FileHash -LiteralPath $runner -Algorithm SHA256).Hash
    $vieja.readmeHash = (Get-FileHash -LiteralPath $readme -Algorithm SHA256).Hash
    $sinHashDe = $vieja | Select-Object -Property * -ExcludeProperty hashDe
    Set-Content -LiteralPath $marca -Value ($sinHashDe | ConvertTo-Json) -Encoding UTF8

    $r = Invoke-Instalador $repo @()
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-NotMatch 'MODIFICADO'          $r.Salida "la marca vieja tiene que seguir valiendo"
    Assert-NotMatch 'ya tiene uno propio' $r.Salida "el README tambien"
    Assert-Match    'hashDe' (Get-Content -LiteralPath $marca -Raw -Encoding UTF8) "y la marca queda reescrita en el formato nuevo"
}

# --- El instalador, afuera de un repo git ---------------------------------
# Adentro de un repo la raiz la dice git y el instalador sigue sin preguntar nada. Afuera la
# deduce, y una carpeta deducida en silencio dejaria las sesiones paradas donde no es: se muestra
# y se espera. La confirmacion va ANTES de escribir el primer archivo.

function Get-WorkDirDelConfig([string]$seriesRoot) {
    $path = Join-Path $seriesRoot 'session-prompts.config.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json).workDir
}

Test-Case "el instalador afuera de un repo dice donde va todo, y con 'si' instala" {
    $destino = New-RepoVacio -SinGit
    $r = Invoke-Instalador $destino @() -stdin 'si'
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $series = Join-Path $destino 'docs\session-prompts'
    Assert-Match 'no esta dentro de un repo git' $r.Salida "tiene que decirlo"
    Assert-Match ([regex]::Escape($series)) $r.Salida "y donde queda el andamiaje"
    Assert-Match ([regex]::Escape($destino)) $r.Salida "y donde van a correr las sesiones"
    Assert-True (Test-Path -LiteralPath (Join-Path $series 'Run-SessionPrompts.ps1')) "el runner tiene que quedar instalado"

    # La carpeta confirmada queda escrita DONDE EL RUNNER LA LEE.
    Assert-Equal (Get-Item -LiteralPath $destino).FullName (Get-WorkDirDelConfig $series) "el config del destino tiene que fijar workDir"
}

Test-Case "sin confirmar, el instalador no escribe absolutamente nada" {
    $destino = New-RepoVacio -SinGit
    $r = Invoke-Instalador $destino @() -stdin 'no'
    Assert-True ($r.ExitCode -ne 0) "tiene que abortar"
    Assert-Match 'no se escribio nada' $r.Salida "y decirlo"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $destino 'docs'))) "el destino tiene que quedar como estaba"
}

Test-Case "-WorkDir es la confirmacion: el instalador no pregunta y fija esa carpeta" {
    $destino = New-RepoVacio -SinGit
    $otra = Join-Path $destino 'el-proyecto'
    New-Item -ItemType Directory -Path $otra -Force | Out-Null

    # Sin stdin: si preguntara, no habria quien conteste.
    $r = Invoke-Instalador $destino @('-WorkDir', $otra)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $series = Join-Path $destino 'docs\session-prompts'
    Assert-Equal (Get-Item -LiteralPath $otra).FullName (Get-WorkDirDelConfig $series) "workDir tiene que ser el que se paso"
}

Test-Case "reinstalar afuera de un repo no vuelve a preguntar ni pisa el workDir" {
    # Es el camino de '-Update': la carpeta se confirmo la primera vez y vive en el config. Ahi
    # ademas el instalador corre con su salida por un pipe, asi que una pregunta quedaria colgada.
    $destino = New-RepoVacio -SinGit
    Invoke-Instalador $destino @() -stdin 'si' | Out-Null

    $series = Join-Path $destino 'docs\session-prompts'
    $config = Join-Path $series 'session-prompts.config.json'
    $aMano = Join-Path $destino 'elegida-a-mano'
    New-Item -ItemType Directory -Path $aMano -Force | Out-Null
    Set-Content -LiteralPath $config -Value ('{ "workDir": ' + (ConvertTo-Json $aMano) + ' }') -Encoding UTF8

    $r = Invoke-Instalador $destino @()
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Equal (Get-Item -LiteralPath $aMano).FullName (Get-WorkDirDelConfig $series) "lo que eligio el repo destino no se toca"
}

Test-Case "el instalador escribe workDir sin romper el molde ni perder sus comentarios" {
    $destino = New-RepoVacio -SinGit
    Invoke-Instalador $destino @() -stdin 'si' | Out-Null

    $texto = Get-Content -LiteralPath (Join-Path $destino 'docs\session-prompts\session-prompts.config.json') -Raw -Encoding UTF8
    Assert-Match '"_workDir"'        $texto "la clave documentada tiene que seguir ahi"
    Assert-Match '"_maxPromptChars"' $texto "y el resto de los comentarios tambien"
    Assert-Equal 1 ([regex]::Matches($texto, '(?m)^\s*"workDir"\s*:').Count) "y la clave tiene que quedar UNA sola vez"
}

Test-Case "adentro de un repo el instalador no pregunta nada ni toca el workDir" {
    $repo = New-RepoVacio
    $r = Invoke-Instalador $repo @()
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-NotMatch 'no esta dentro de un repo git' $r.Salida "adentro de un repo no hay nada que confirmar"
    Assert-Equal $null (Get-WorkDirDelConfig (Join-Path $repo 'docs\session-prompts')) "workDir se queda en null: la raiz la dice git"
}

Test-Case "effort-sugerido menor o igual que el tope se usa sin preguntar" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-effort' @{
        '01-sin-marca.md' = 'sin marca'
        '02-baja.md'      = "<!-- effort-sugerido: low -->`n`ntramite corto"
        '03-igual.md'     = "<!-- effort-sugerido: high -->`n`nlo mismo que el tope"
    }
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 'high' (Get-ArgValue $s[0] '--effort') "la sesion sin marca usa el tope"
    Assert-Equal 'low'  (Get-ArgValue $s[1] '--effort') "la sesion que pide menos baja sola"
    Assert-Equal 'high' (Get-ArgValue $s[2] '--effort') "la sesion que pide lo mismo que el tope"
    Assert-Match 'baja desde high' $r.Salida "el plan tiene que decir por que bajo"
}

Test-Case "effort-sugerido mayor que el tope pregunta, y con Enter usa el de la sesion" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-effort-sube' @{ '01-dificil.md' = "<!-- effort-sugerido: max -->`n`nesto cuesta" }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude) "`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'sugiere effort max y la corrida esta en high' $r.Salida "tiene que avisar antes de arrancar"

    $s = Get-Sesiones $f
    Assert-Equal 'max' (Get-ArgValue $s[0] '--effort') "con Enter usa el sugerido"
}

Test-Case "en la pregunta de effort, la opcion 2 corre igual con el tope y la 3 aborta" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-effort-no' @{ '01-dificil.md' = "<!-- effort-sugerido: xhigh -->`n`nesto cuesta" }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'medium', '-ClaudeCommand', $f.FakeClaude) "2`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    $s = Get-Sesiones $f
    Assert-Equal 'medium' (Get-ArgValue $s[0] '--effort') "con 2 corre con el tope de la corrida"
    Assert-Match 'IGNORA el effort sugerido' $r.Salida "y lo deja escrito en el plan"

    Remove-Item -LiteralPath $f.Log -ErrorAction SilentlyContinue
    $r2 = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'medium', '-ClaudeCommand', $f.FakeClaude) "3`n"
    Assert-True ($r2.ExitCode -ne 0) "con 3 tiene que abortar"
    Assert-Equal 0 (Get-Sesiones $f).Count "y no lanzar ninguna sesion"
}

Test-Case "un prompt puede pedir modelo y effort a la vez" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-ambas' @{
        '01-barata.md' = "<!-- modelo-sugerido: sonnet -->`n<!-- effort-sugerido: low -->`n`ntramite"
    }
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 'sonnet' (Get-ArgValue $s[0] '--model') "modelo de la sesion"
    Assert-Equal 'low' (Get-ArgValue $s[0] '--effort') "effort de la sesion"
}

Test-Case "una marca con un valor invalido corta con error, no se ignora en silencio" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-marca-mala' @{ '01-mal.md' = "<!-- effort-sugerido: extra -->`n`nx" }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match "declara 'extra', que no es un valor valido" $r.Salida "con el motivo"
    Assert-Match 'low, medium, high, xhigh, max' $r.Salida "y con los valores validos"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "el prompt cruza INTACTO la linea de comandos hacia un .exe nativo" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    # El texto que se rompia bajo 5.1: comillas dobles, y una ruta con backslashes.
    $texto = 'El legacy loguea "Session ended" cuando cierra. La ruta es C:\temp\x.'
    $serie = New-Serie $f 'serie-nativa' @{ '01-cita.md' = $texto }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $script:EcoExe)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'NO escapa' $r.Salida "con un .exe nativo, el runner NO tiene que escapar"

    $s = Get-Sesiones $f
    Assert-Equal 1 $s.Count "una sesion"
    Assert-Equal $texto (Get-PromptTexto $s[0]) "el prompt tiene que llegar tal cual, con sus comillas"

    # Lo que rompia bajo 5.1 era que el argumento se PARTIA en la primera comilla: el pedazo de
    # atras llegaba como argumentos sueltos. Por eso no alcanza con mirar el ultimo.
    $anteriores = @($s[0].Args)[0..(@($s[0].Args).Count - 2)]
    Assert-True (-not ($anteriores | Where-Object { $_ -match 'Session|legacy|temp' })) "ningun pedazo del prompt puede haber quedado suelto como otro argumento"
}

Test-Case "un 'claude' que es un shim .cmd con el .exe al lado: usa el .exe" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    $shim = New-EcoShim $f   # queda al lado de una copia del .exe, con el mismo nombre
    $texto = "El legacy loguea `"Session ended`" cuando cierra.`nY esta segunda linea tambien tiene que llegar."
    $serie = New-Serie $f 'serie-shim' @{ '01-cita.md' = $texto }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $shim)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'resolvia a un shim' $r.Salida "tiene que avisar que cambio el shim por el ejecutable"

    $s = Get-Sesiones $f
    Assert-Equal $texto (Get-PromptTexto $s[0]) "el prompt multilinea tiene que llegar ENTERO"
}

Test-Case "un shim .cmd SIN ejecutable al lado: el runner no arranca, y dice por que" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    # El shim vive solo, sin ningun .exe con su nombre: no hay a que caerse.
    $soloShim = Join-Path $f.Repo 'solo\claude.cmd'
    New-Item -ItemType Directory -Path (Split-Path -Parent $soloShim) -Force | Out-Null
    Set-Content -LiteralPath $soloShim -Encoding ASCII -Value @('@echo off', ('"' + $script:EcoExe + '" %*'))

    $serie = New-Serie $f 'serie-solo-shim' @{ '01-cita.md' = "linea uno`nlinea dos" }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $soloShim)
    Assert-True ($r.ExitCode -ne 0) "tiene que negarse a arrancar"
    Assert-Match 'resuelve a un shim' $r.Salida "con el motivo"
    Assert-Match 'se trunca en su primera linea' $r.Salida "y explicando que se pierde"
    Assert-Match 'ClaudeCommand' $r.Salida "y que hacer al respecto"
    Assert-Equal 0 (Get-Sesiones $f).Count "no puede haber lanzado ninguna sesion"
}

Test-Case "si el llamador dejo el modo en Legacy, el runner lo fija y el prompt cruza intacto" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    # Con el modo en Legacy y sin hacer nada, esto se parte en la primera comilla y ademas
    # pierde el backslash final. El runner fija el modo para si mismo, asi que no pasa.
    $texto = "El legacy loguea `"Session ended`" cuando cierra.`nRuta: C:\temp\x\"
    $serie = New-Serie $f 'serie-legacy' @{ '01-cita.md' = $texto }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $script:EcoExe) -Legacy
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match "modo fijado en 'Standard'" $r.Salida "el runner tiene que fijar el modo, no compensarlo escapando"

    $s = Get-Sesiones $f
    Assert-Equal $texto (Get-PromptTexto $s[0]) "el prompt tiene que llegar tal cual, hasta el backslash final"
}

Test-Case "Windows PowerShell 5.1 no puede correr el runner (#Requires -Version 7.0)" {
    $ps51 = Get-Command powershell.exe -ErrorAction SilentlyContinue
    if (-not $ps51) { Skip-Case "no encontre powershell.exe (Windows PowerShell 5.1) en esta maquina" }

    $f = New-Fixture
    $salida = & $ps51.Source -NoProfile -ExecutionPolicy Bypass -File $f.Runner -Version 2>&1
    $code = $LASTEXITCODE

    Assert-True ($code -ne 0) "5.1 tiene que fallar, no correr el script"
    Assert-Match '#requires' (($salida | ForEach-Object { "$_" }) -join "`n") "y el motivo tiene que ser el #Requires, no otra cosa"
}

Test-Case "los payloads hostiles cruzan intactos: comillas, backticks, XML, HTML, JSON escapado" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    # Cada payload va en un here-string de comillas simples: adentro no hay escapado de
    # PowerShell, asi que lo que se lee aca es LITERALMENTE lo que tiene que llegar.
    $payloads = [ordered]@{}

    $payloads['comillas-dobles-pares'] = @'
dos comillas dobles seguidas: "" y otro par ""
'@
    $payloads['comilla-doble-impar'] = @'
una sola comilla doble: " y sigue el texto
'@
    $payloads['comillas-anidadas'] = @'
el mensaje "dice ""esto"" adentro" y termina
'@
    $payloads['backticks'] = @'
backtick simple `codigo`, doble `` y triple ``` bloque ```
'@
    $payloads['comillas-simples'] = @'
dos comillas simples: '' y un par ' ' y una sola '
'@
    $payloads['comilla-simple-escapada'] = @'
<caso>\'</caso>
'@
    $payloads['xml'] = @'
<root attr="valor" otro='simple'><![CDATA[texto con " y ' y & y < ]]><vacio /></root>
'@
    $payloads['html'] = @'
<div class="x" onclick='f("a")'>&amp; &lt; &quot; &#39; <br/></div>
'@
    $payloads['json-escapado'] = @'
{ "propiedad": "valor \n  \" \' valor" }
'@
    $payloads['json-con-rutas'] = @'
{"path":"C:\\temp\\x\\","cita":"dijo \"hola\"","fin":"\\"}
'@
    $payloads['json-en-bloque-multilinea'] = @'
Mandale exactamente este cuerpo:

```json
{ "a": "b \" c", "d": [1, 2], "e": "linea1\nlinea2", "f": "simple \' escapada" }
```
'@
    $payloads['combinado'] = @'
"" '' `` \\ \" \' <a b="c" d='e'> {"k": "v \" w"} y ``` fin
'@
    $payloads['backslash-final'] = @'
la ruta es C:\temp\x\
'@
    $payloads['metacaracteres-de-shell'] = @'
shell: & | > < ^ ( ) ; redireccion 2>&1 y tuberia a | more
'@
    $payloads['variables-de-entorno'] = @'
variables: %PATH% %1 %* !DELAYED! $env:PATH $(whoami) ${x}
'@
    $payloads['multilinea-con-comillas'] = @'
primera linea con "comillas dobles"
segunda con 'simples'
tercera con `backticks` y \" escapado
'@
    $payloads['guion-al-principio'] = @'
--dangerously-skip-permissions parece un flag pero es el texto del prompt
'@

    # Los que no se pueden escribir literalmente sin romper este archivo: PowerShell 7 trata
    # las comillas tipograficas como delimitadores de string.
    $payloads['acentos-agudos-y-tipograficas'] =
        'agudos: ' + [char]0xB4 + [char]0xB4 + ' dos seguidos, uno solo ' + [char]0xB4 +
        ' y tipograficas ' + [char]0x201C + [char]0x201D + [char]0x2018 + [char]0x2019 + ' fin'

    $payloads['unicode-y-emoji'] =
        'acentos: ' + [char]0xF3 + ' ' + [char]0xF1 + ' | CJK: ' + [char]0x4E2D + [char]0x6587 +
        ' | emoji: ' + [char]::ConvertFromUtf32(0x1F600) + ' | cirilico: ' + [char]0x0416

    $f = New-Fixture
    $serieDir = Join-Path $f.SeriesRoot 'serie-hostil'
    New-Item -ItemType Directory -Path $serieDir -Force | Out-Null

    $n = 0
    $esperados = [ordered]@{}
    foreach ($nombre in $payloads.Keys) {
        $n++
        $archivo = Join-Path $serieDir ("{0:D2}-{1}.md" -f $n, $nombre)
        # -NoNewline: lo esperado es EXACTAMENTE el payload, sin el salto que agrega Set-Content.
        Set-Content -LiteralPath $archivo -Value $payloads[$nombre] -Encoding UTF8 -NoNewline
        $esperados[$nombre] = Get-Content -LiteralPath $archivo -Raw -Encoding UTF8
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serieDir, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $script:EcoExe)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $sesiones = Get-Sesiones $f
    Assert-Equal $payloads.Count $sesiones.Count "tienen que haber corrido todos los payloads"

    $rotos = @()
    $i = 0
    foreach ($nombre in $payloads.Keys) {
        $args_ = @($sesiones[$i].Args)
        $recibido = if ($args_.Count) { $args_[-1] } else { '' }
        $i++

        if ($args_.Count -ne 11) {
            # 5 flags con su valor + el prompt. Mas argumentos = el prompt se PARTIO.
            $rotos += "$nombre (partido en $($args_.Count) argumentos)"
        } elseif ($recibido -ne $esperados[$nombre]) {
            $rotos += "$nombre (deformado: llego [$($recibido -replace "`n", '\n')])"
        }
    }

    Assert-True ($rotos.Count -eq 0) ("estos payloads no llegaron intactos:`n      " + ($rotos -join "`n      "))
}

Test-Case "el nombre de la serie y del prompt tambien cruzan intactos hacia --rc y --name" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture

    # Todo esto es legal en un nombre de archivo de Windows (que solo prohibe < > : " / \ | ? *)
    # y todo esto es especial para algun interprete.
    $serieNombre  = "rara & ^ %PATH% 'sim' ``bt`` (p) #h `$p ~t !b +m =i ,c ;p [c] {l}"
    $promptNombre = "01-raro & 'con' ``bt`` %VAR% !b.md"

    $serieDir = Join-Path $f.SeriesRoot $serieNombre
    New-Item -ItemType Directory -Path $serieDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $serieDir $promptNombre) -Encoding UTF8 -NoNewline -Value 'x'

    $r = Invoke-Runner $f @('-PromptsPath', $serieDir, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $script:EcoExe)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $esperado = "$serieNombre/" + [System.IO.Path]::GetFileNameWithoutExtension($promptNombre)
    $s = Get-Sesiones $f
    Assert-Equal $esperado (Get-ArgValue $s[0] '--rc') "el nombre de sesion de Remote Control"
    Assert-Equal $esperado (Get-ArgValue $s[0] '--name') "el nombre visible de la sesion"
    Assert-Equal 11 @($s[0].Args).Count "y nada se partio en el camino"
}

Test-Case "el README que instala explica los criterios de modelo y de effort" {
    $repo = New-RepoVacio
    Invoke-Instalador $repo @() | Out-Null

    $readme = Get-Content -LiteralPath (Join-Path $repo 'docs\session-prompts\README.md') -Raw -Encoding UTF8

    Assert-Match 'modelo-sugerido' $readme "tiene que documentar la marca de modelo"
    Assert-Match 'effort-sugerido' $readme "tiene que documentar la marca de effort"
    Assert-Match 'tope' $readme "y la regla del tope"
    Assert-Match 'sonnet' $readme "con criterio para elegir modelo"
    Assert-Match 'xhigh' $readme "y para elegir effort"
    Assert-Match 'pwsh' $readme "y como se corre"
    Assert-NotMatch 'powershell -File' $readme "nunca con powershell"
}

Test-Case "un README propio del repo no se pisa, salvo con -Force" {
    $repo = New-RepoVacio
    $destino = Join-Path $repo 'docs\session-prompts'
    New-Item -ItemType Directory -Path $destino -Force | Out-Null
    $readme = Join-Path $destino 'README.md'
    Set-Content -LiteralPath $readme -Value '# El indice de series de este repo' -Encoding UTF8

    $r = Invoke-Instalador $repo @()
    Assert-Equal 0 $r.ExitCode "la instalacion tiene que seguir. Salida:`n$($r.Salida)"
    Assert-Match 'ya tiene uno propio' $r.Salida "tiene que avisar que no lo pisa"
    Assert-Match 'El indice de series de este repo' (Get-Content -LiteralPath $readme -Raw -Encoding UTF8) "y no haberlo tocado"

    $r2 = Invoke-Instalador $repo @('-Force')
    Assert-Equal 0 $r2.ExitCode "con -Force. Salida:`n$($r2.Salida)"
    Assert-Match 'series de sesiones' (Get-Content -LiteralPath $readme -Raw -Encoding UTF8) "con -Force lo reemplaza"
    Assert-True (Test-Path -LiteralPath "$readme.bak") "dejando el .bak"

    # Y una reinstalacion posterior ya lo reconoce como suyo y lo actualiza sin quejarse.
    $r3 = Invoke-Instalador $repo @()
    Assert-Equal 0 $r3.ExitCode "reinstalacion. Salida:`n$($r3.Salida)"
    Assert-NotMatch 'ya tiene uno propio' $r3.Salida "ya es el nuestro: no tiene que quejarse"
}

Test-Case "la instalacion lanza una sesion de Claude con el prompt del CLAUDE.md" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $repo = New-RepoVacio
    $env:FAKE_CLAUDE_LOG = Join-Path $repo 'claude.log'

    $r = Invoke-Instalador $repo @('-ClaudeCommand', $script:EcoExe, '-Model', 'sonnet', '-Effort', 'low')
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    Assert-True (Test-Path -LiteralPath $env:FAKE_CLAUDE_LOG) "tenia que haber lanzado la sesion"
    $args_ = @((Get-Content -LiteralPath $env:FAKE_CLAUDE_LOG -Raw -Encoding UTF8 | ConvertFrom-Json).Args)

    Assert-True ($args_ -contains '-p') "en modo -p: una pasada, sin sesion interactiva"
    Assert-Equal 'sonnet' (Get-ArgValue @{ Args = $args_ } '--model') "el modelo que se pidio"
    Assert-Equal 'low' (Get-ArgValue @{ Args = $args_ } '--effort') "el effort que se pidio"
    Assert-Equal 'acceptEdits' (Get-ArgValue @{ Args = $args_ } '--permission-mode') "para que pueda escribir el CLAUDE.md"

    $prompt = $args_[-1]
    Assert-NotMatch '\{\{' $prompt "no pueden quedar marcadores sin reemplazar"
    Assert-NotMatch 'El instalador reemplaza los marcadores' $prompt "el comentario de la plantilla no se manda"
    Assert-Match 'CLAUDE\.md' $prompt "el prompt tiene que hablar del CLAUDE.md"
    Assert-Match 'powershell' $prompt "y de las afirmaciones viejas que hay que corregir"
    Assert-Match ([regex]::Escape((Join-Path $repo 'docs\session-prompts\README.md'))) $prompt "con la ruta real del README instalado"
}

Test-Case "el instalador con -ClaudeCommand vacio usa el default, no revienta al final" {
    $repo = New-RepoVacio

    # PATH minimo (solo el directorio de pwsh): asi 'claude' no resuelve en ninguna maquina y el
    # paso del CLAUDE.md se saltea limpio, sin lanzar nada. Lo que se prueba es que el vacio se
    # toma como "no me lo pasaron": antes, Get-Command reventaba con un error de binding DESPUES
    # de haber instalado todo, y la instalacion terminaba en rojo.
    $pathViejo = $env:PATH
    $minimo = @(
        (Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName)),
        (Split-Path -Parent (Get-Command git).Source)   # el instalador necesita git
    )
    $env:PATH = ($minimo -join ';')
    try {
        $r = Invoke-Instalador $repo @('-ClaudeCommand', '')
    } finally {
        $env:PATH = $pathViejo
    }

    Assert-Equal 0 $r.ExitCode "instalar tiene que terminar bien. Salida:`n$($r.Salida)"
    Assert-True (Test-Path -LiteralPath (Join-Path $repo 'docs\session-prompts\Run-SessionPrompts.ps1')) "el runner se instala igual"
    Assert-Match "No encontre 'claude'" $r.Salida "el vacio se toma como el default, y el paso se saltea con su motivo"
    Assert-NotMatch 'Cannot validate argument' $r.Salida "no puede salir un error de binding de PowerShell"
}

Test-Case "-SkipClaudeMd no lanza ninguna sesion" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $repo = New-RepoVacio
    $env:FAKE_CLAUDE_LOG = Join-Path $repo 'claude.log'

    $r = Invoke-Instalador $repo @('-SkipClaudeMd', '-ClaudeCommand', $script:EcoExe)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'no toco el CLAUDE.md' $r.Salida "tiene que decirlo"
    Assert-True (-not (Test-Path -LiteralPath $env:FAKE_CLAUDE_LOG)) "no puede haber lanzado nada"
}

Test-Case "-WhatIf no instala nada ni lanza la sesion" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $repo = New-RepoVacio
    $env:FAKE_CLAUDE_LOG = Join-Path $repo 'claude.log'

    $r = Invoke-Instalador $repo @('-WhatIf', '-ClaudeCommand', $script:EcoExe)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $repo 'docs\session-prompts\Run-SessionPrompts.ps1'))) "no tenia que copiar nada"
    Assert-True (-not (Test-Path -LiteralPath $env:FAKE_CLAUDE_LOG)) "ni lanzar la sesion"
    Assert-Match 'lanzaria una sesion' $r.Salida "pero si decir que la lanzaria"
}

Test-Case "el instalador instala desde un zip de release, sin tocar la red" {
    $repo = New-RepoVacio
    $rel = New-ReleaseFalso '9.9.9'

    $r = Invoke-Instalador $repo @('-ReleaseZip', $rel.Zip)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'Instalando desde' $r.Salida "tiene que decir de donde instala"

    $marca = Get-Content -LiteralPath (Join-Path $repo 'docs\session-prompts\.session-prompts-version') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal '9.9.9' $marca.version "la version instalada es la del release, no la de esta carpeta"
}

Test-Case "-FromRelease resuelve el tag y usa el zip que le den" {
    $repo = New-RepoVacio
    $rel = New-ReleaseFalso '9.9.9'

    $env:SESSION_PROMPTS_RELEASES_URL = $rel.Json
    $env:SESSION_PROMPTS_RELEASE_ZIP = $rel.Zip
    try {
        $r = Invoke-Instalador $repo @('-FromRelease', 'latest')
    } finally {
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
        Remove-Item Env:\SESSION_PROMPTS_RELEASE_ZIP -ErrorAction SilentlyContinue
    }

    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-True (Test-Path -LiteralPath (Join-Path $repo 'docs\session-prompts\Run-SessionPrompts.ps1')) "tenia que instalar"
}

Test-Case "-FromRelease sin poder averiguar el tag corta con un error que dice que hacer" {
    $repo = New-RepoVacio
    $env:SESSION_PROMPTS_RELEASES_URL = Join-Path ([System.IO.Path]::GetTempPath()) 'no-existe-este-json.json'
    try {
        $r = Invoke-Instalador $repo @('-FromRelease', 'latest')
    } finally {
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
    }

    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match 'No pude averiguar cual es el ultimo release' $r.Salida "con el motivo"
    Assert-Match '-FromRelease v1\.2\.3' $r.Salida "y con la salida a mano"
}

Test-Case "el instalador sin red tampoco reintenta con gh, y dice como salir a mano" {
    $repo = New-RepoVacio
    $gh = New-GhFalso $repo 'v9.9.9'

    # Sin SESSION_PROMPTS_RELEASES_URL: la fuente es la de siempre, o sea que el reintento con
    # gh esta habilitado y lo unico que lo frena es que no hubo respuesta del servidor.
    $pathOriginal = $env:PATH
    $env:PATH = $gh.Dir + [System.IO.Path]::PathSeparator + $env:PATH
    $env:FAKE_GH_LOG = $gh.Log
    try {
        $r = Invoke-Instalador $repo @('-FromRelease', 'latest') -Prologo $script:SinRedStub
    } finally {
        $env:PATH = $pathOriginal
        Remove-Item Env:\FAKE_GH_LOG -ErrorAction SilentlyContinue
    }

    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match 'No pude averiguar cual es el ultimo release' $r.Salida "con el motivo"
    Assert-Match '-ReleaseZip <ruta>' $r.Salida "y con la salida para una maquina sin salida a internet"
    Assert-True (-not (Test-Path -LiteralPath $gh.Log)) "sin respuesta del servidor no hay red, y gh solo agrega espera"
}

Test-Case "el instalador sin red no reintenta con gh la bajada de un tag concreto" {
    $repo = New-RepoVacio
    $gh = New-GhFalso $repo 'v9.9.9'

    # Con el tag dado no hay nada que averiguar: lo que falla es la bajada.
    $pathOriginal = $env:PATH
    $env:PATH = $gh.Dir + [System.IO.Path]::PathSeparator + $env:PATH
    $env:FAKE_GH_LOG = $gh.Log
    try {
        $r = Invoke-Instalador $repo @('-FromRelease', 'v9.9.9') -Prologo $script:SinRedStub
    } finally {
        $env:PATH = $pathOriginal
        Remove-Item Env:\FAKE_GH_LOG -ErrorAction SilentlyContinue
    }

    Assert-True ($r.ExitCode -ne 0) "tiene que fallar"
    Assert-Match 'No pude bajar el release' $r.Salida "con el motivo"
    Assert-True (-not (Test-Path -LiteralPath $gh.Log)) "sin respuesta del servidor no hay red, y gh solo agrega espera"
}

Test-Case "-ReleaseZip junto con -FromRelease avisa cual de los dos origenes usa" {
    $repo = New-RepoVacio
    $rel = New-ReleaseFalso '9.9.9'

    $r = Invoke-Instalador $repo @('-FromRelease', 'v1.0.0', '-ReleaseZip', $rel.Zip)

    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'uso el zip' $r.Salida "tiene que decir cual gano"
    Assert-Match 'ignoro -FromRelease v1.0.0' $r.Salida "y cual ignoro, con su valor"
    Assert-True (Test-Path -LiteralPath (Join-Path $repo 'docs\session-prompts\Run-SessionPrompts.ps1')) "instala igual"
}

Test-Case "el runner -Update baja el release y lo instala en su repo" {
    $f = New-Fixture
    $rel = New-ReleaseFalso '9.9.9'

    $env:SESSION_PROMPTS_RELEASES_URL = $rel.Json
    $env:SESSION_PROMPTS_RELEASE_ZIP = $rel.Zip
    try {
        # -Force porque el runner del fixture se copio a mano y no tiene marca de version:
        # es exactamente el estado de los repos que todavia usan la copia vieja.
        $r = Invoke-Runner $f @('-Update', '-SkipClaudeMd', '-Force')
    } finally {
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
        Remove-Item Env:\SESSION_PROMPTS_RELEASE_ZIP -ErrorAction SilentlyContinue
    }

    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'Actualizado a v9.9.9' $r.Salida "tiene que decir a que version quedo"
    Assert-Match 'Volve a correr el script' $r.Salida "y que hay que volver a correrlo"

    $instalado = Get-Content -LiteralPath $f.Runner -Raw -Encoding UTF8
    Assert-Match "RunnerVersion = '9.9.9'" $instalado "el runner del repo tiene que ser el del release"
}

Test-Case "-Update cuando ya estas en la ultima version no hace nada" {
    $f = New-Fixture
    $rel = New-ReleaseFalso '0.0.1'

    $env:SESSION_PROMPTS_RELEASES_URL = $rel.Json
    try {
        $r = Invoke-Runner $f @('-Update')
    } finally {
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
    }

    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'Ya estas en la ultima version' $r.Salida "tiene que decirlo"
}

Test-Case "al arrancar avisa que hay una version nueva y ofrece instalarla" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-chequeo' @{ '01-uno.md' = 'x' }
    $rel = New-ReleaseFalso '9.9.9'

    # El chequeo se anota una vez por dia en el perfil de la maquina: cada caso usa el suyo.
    $perfil = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-perfil-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $perfil -Force | Out-Null
    $script:Temporales += $perfil

    $localAppDataOriginal = $env:LOCALAPPDATA
    $env:LOCALAPPDATA = $perfil
    $env:SESSION_PROMPTS_RELEASES_URL = $rel.Json
    try {
        # Respondemos [2]: seguir con la version que tenemos.
        $r = Invoke-Runner $f @('-ProbarChequeo', '-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude) "2`n"
    } finally {
        $env:LOCALAPPDATA = $localAppDataOriginal
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
    }

    Assert-Equal 0 $r.ExitCode "la corrida tiene que seguir. Salida:`n$($r.Salida)"
    Assert-Match 'Hay una version nueva' $r.Salida "tiene que avisar"
    Assert-Match 'v9.9.9' $r.Salida "con cual"
    Assert-Equal 1 (Get-Sesiones $f).Count "y despues correr la serie igual"

    # El chequeo quedo anotado: la proxima corrida del dia no vuelve a preguntar.
    Assert-True (Test-Path -LiteralPath (Join-Path $perfil 'RunSessionPrompts\ultimo-chequeo.txt')) "tiene que anotar el chequeo"
}

Test-Case "si no se puede averiguar la version, la corrida sigue igual" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-sin-red' @{ '01-uno.md' = 'x' }

    $perfil = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-perfil-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $perfil -Force | Out-Null
    $script:Temporales += $perfil

    $localAppDataOriginal = $env:LOCALAPPDATA
    $env:LOCALAPPDATA = $perfil
    $env:SESSION_PROMPTS_RELEASES_URL = Join-Path ([System.IO.Path]::GetTempPath()) 'no-existe.json'
    try {
        $r = Invoke-Runner $f @('-ProbarChequeo', '-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    } finally {
        $env:LOCALAPPDATA = $localAppDataOriginal
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
    }

    Assert-Equal 0 $r.ExitCode "no poder chequear no puede romper la corrida. Salida:`n$($r.Salida)"
    Assert-NotMatch 'Hay una version nueva' $r.Salida "no puede inventar una version"
    Assert-Equal 1 (Get-Sesiones $f).Count "y la serie corre igual"
}

Test-Case "checkForUpdates false en la configuracion apaga el chequeo" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-sin-chequeo' @{ '01-uno.md' = 'x' }
    $rel = New-ReleaseFalso '9.9.9'
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "checkForUpdates": false }'

    $perfil = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-perfil-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $perfil -Force | Out-Null
    $script:Temporales += $perfil

    $localAppDataOriginal = $env:LOCALAPPDATA
    $env:LOCALAPPDATA = $perfil
    $env:SESSION_PROMPTS_RELEASES_URL = $rel.Json
    try {
        $r = Invoke-Runner $f @('-ProbarChequeo', '-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    } finally {
        $env:LOCALAPPDATA = $localAppDataOriginal
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
    }

    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-NotMatch 'Hay una version nueva' $r.Salida "con la configuracion en false no tiene que chequear"
}

Test-Case "sin red, el chequeo no reintenta con gh: no tendria nada que agregar, y no se acota" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-sin-red' @{ '01-uno.md' = 'x' }
    $gh = New-GhFalso $f.Repo 'v9.9.9'

    $r = Invoke-RunnerSinRed $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus',
        '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude) $script:SinRedStub $gh "2`n"

    Assert-Equal 0 $r.ExitCode "no poder chequear no puede romper la corrida. Salida:`n$($r.Salida)"
    Assert-True (-not (Test-Path -LiteralPath $gh.Log)) "sin respuesta del servidor no hay red, y 'gh api' contra una red que traga los paquetes tarda 21 segundos que nadie puede bajar"
    Assert-NotMatch 'Hay una version nueva' $r.Salida "y por lo tanto tampoco puede anunciar el tag que el doble de gh iba a contestar"
    Assert-Equal 1 (Get-Sesiones $f).Count "y la serie corre igual"
}

Test-Case "un 404 de la API si se reintenta con gh: puede ser el repo privado, o el limite anonimo" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-404' @{ '01-uno.md' = 'x' }
    $gh = New-GhFalso $f.Repo 'v9.9.9'

    $r = Invoke-RunnerSinRed $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus',
        '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude) $script:Respuesta404Stub $gh "2`n"

    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-True (Test-Path -LiteralPath $gh.Log) "el servidor contesto, asi que gh -- que va con la credencial del usuario -- si puede saber algo que la API anonima no"
    Assert-Match 'api repos/.+/releases/latest' (Get-Content -LiteralPath $gh.Log -Raw -Encoding UTF8) "y se le pide el ultimo release"
    Assert-Match 'Hay una version nueva de Run-SessionPrompts: v9\.9\.9' $r.Salida "y la respuesta de gh es la que se usa"
    Assert-Equal 1 (Get-Sesiones $f).Count "contestar que no a la oferta sigue con la corrida"
}

Test-Case "-Update sin red no reintenta la bajada con gh, y corta diciendo que no pudo" {
    $f = New-Fixture
    $rel = New-ReleaseFalso '9.9.9'
    $gh = New-GhFalso $f.Repo 'v9.9.9'

    # El tag se averigua de un archivo local: lo que no hay es red para BAJAR el zip.
    $env:SESSION_PROMPTS_RELEASES_URL = $rel.Json
    try {
        $r = Invoke-RunnerSinRed $f @('-Update', '-SkipClaudeMd') $script:SinRedStub $gh
    } finally {
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
    }

    Assert-True ($r.ExitCode -ne 0) "no puede decir que actualizo si no bajo nada"
    Assert-Match 'No pude bajar el release' $r.Salida "con el motivo"
    Assert-NotMatch 'Actualizado a' $r.Salida "y sin anunciar lo contrario"
    Assert-True (-not (Test-Path -LiteralPath $gh.Log)) "el mismo criterio vale para la bajada: sin red, gh solo agrega espera"
}

Test-Case "-Update no pisa un runner que el instalador no reconoce, y dice como forzarlo" {
    $f = New-Fixture
    $rel = New-ReleaseFalso '9.9.9'

    $env:SESSION_PROMPTS_RELEASES_URL = $rel.Json
    $env:SESSION_PROMPTS_RELEASE_ZIP = $rel.Zip
    try {
        # Sin -Force, contra un runner copiado a mano (sin marca de version).
        $r = Invoke-Runner $f @('-Update', '-SkipClaudeMd')
    } finally {
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
        Remove-Item Env:\SESSION_PROMPTS_RELEASE_ZIP -ErrorAction SilentlyContinue
    }

    Assert-True ($r.ExitCode -ne 0) "no puede decir que actualizo si no actualizo"
    Assert-NotMatch 'Actualizado a' $r.Salida "y no puede anunciar lo contrario"
    Assert-Match 'sin marca de version' $r.Salida "con el motivo del instalador"
    Assert-Match '-Update -Force' $r.Salida "y con la salida"

    $instalado = Get-Content -LiteralPath $f.Runner -Raw -Encoding UTF8
    Assert-NotMatch "RunnerVersion = '9.9.9'" $instalado "el runner tiene que haber quedado como estaba"
}

Test-Case "el instalador solo, sin el producto al lado, baja el release sin que se lo pidan" {
    $repo = New-RepoVacio
    $rel = New-ReleaseFalso '9.9.9'

    # Se copia SOLO el instalador a una carpeta aparte: es como queda cuando lo bajas por su
    # cuenta con irm.
    $suelto = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-suelto-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $suelto -Force | Out-Null
    $script:Temporales += $suelto
    Copy-Item -LiteralPath $script:Instalador -Destination $suelto

    $env:SESSION_PROMPTS_RELEASES_URL = $rel.Json
    $env:SESSION_PROMPTS_RELEASE_ZIP = $rel.Zip
    try {
        # Sin -FromRelease y sin -Repo: sale del directorio donde se lo corre.
        Push-Location -LiteralPath $repo
        try {
            $salida = & pwsh -NoProfile -File (Join-Path $suelto 'Install-SessionPrompts.ps1') -SkipClaudeMd 2>&1
            $code = $LASTEXITCODE
        } finally { Pop-Location }
    } finally {
        Remove-Item Env:\SESSION_PROMPTS_RELEASES_URL -ErrorAction SilentlyContinue
        Remove-Item Env:\SESSION_PROMPTS_RELEASE_ZIP -ErrorAction SilentlyContinue
    }

    $texto = ($salida | ForEach-Object { "$_" }) -join "`n"
    Assert-Equal 0 $code "exit code. Salida:`n$texto"
    Assert-Match 'No tengo el producto al lado' $texto "tiene que decir por que baja el release"

    $marca = Get-Content -LiteralPath (Join-Path $repo 'docs\session-prompts\.session-prompts-version') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal '9.9.9' $marca.version "instalo la version del release"
}

Test-Case "con el producto al lado NO baja nada: instala desde la carpeta" {
    $repo = New-RepoVacio

    # Sin overrides de release ni red: si intentara bajar algo, fallaria.
    $r = Invoke-Instalador $repo @()
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-NotMatch 'No tengo el producto al lado' $r.Salida "tiene el producto al lado"
    Assert-NotMatch 'Bajando el release' $r.Salida "asi que no tiene que bajar nada"
}

Test-Case "una linea mal escrita en series-estado.txt corta, y dice cual" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-estado-malo' @{ '01-uno.md' = 'x' }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') -Encoding UTF8 -Value @(
        '# el encabezado de siempre',
        '',
        'pendiente 1 serie-estado-malo',
        'terminadas - se-escribio-mal',
        'pendiente 2 otra con espacios'
    )

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-True ($r.ExitCode -ne 0) "tiene que cortar"
    Assert-Match 'linea 4' $r.Salida "diciendo en que linea esta el error"
    Assert-Match 'terminadas - se-escribio-mal' $r.Salida "y cual es"
    Assert-Match 'linea 5' $r.Salida "y la otra tambien: un nombre con espacios se leeria truncado"
    Assert-Match 'El formato de una linea es' $r.Salida "y con el formato correcto"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "el formato que ya usan los repos existentes se lee sin quejas" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-vigente' @{ '01-uno.md' = 'x' }
    New-Serie $f 'serie-cerrada' @{ '01-uno.md' = 'x' } | Out-Null
    New-Serie $f 'serie-cerrada-sin-fecha' @{ '01-uno.md' = 'x' } | Out-Null

    # Las tres formas que aparecen en los series-estado.txt reales.
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'series-estado.txt') -Encoding UTF8 -Value @(
        '# comentario, y una linea vacia abajo',
        '',
        'pendiente 1 serie-vigente',
        'terminada - serie-cerrada   # cerrada 2026-08-18',
        'terminada - serie-cerrada-sin-fecha'
    )

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-NotMatch 'No entiendo estas lineas' $r.Salida "el formato de siempre no puede molestar"
    Assert-Equal 1 (Get-Sesiones $f).Count "y la serie corre"
}

Test-Case "al cerrar, el comentario queda alineado con la columna que ya usa el archivo" {
    $f = New-Fixture
    $serie = New-Serie $f 'corta' @{ '01-uno.md' = 'x' }

    # El '#' arranca en la columna 42 en las tres lineas ya cerradas. 'corta' es un nombre bien
    # mas corto: con tres espacios fijos el comentario quedaria muy a la izquierda.
    $estadoPath = Join-Path $f.SeriesRoot 'series-estado.txt'
    Set-Content -LiteralPath $estadoPath -Encoding UTF8 -Value @(
        '# encabezado',
        'terminada - site-paraguas                 # cerrada 2026-07-27',
        'terminada - site-checkout                 # cerrada 2026-08-06',
        'terminada - reserva-datos                 # cerrada 2026-08-26',
        'pendiente 1 corta                         # la serie de prueba'
    )

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $linea = @(Get-Content -LiteralPath $estadoPath -Encoding UTF8 | Where-Object { $_ -match '^terminada\s+-\s+corta\b' })
    Assert-Equal 1 $linea.Count "la serie quedo cerrada"
    Assert-Equal 42 $linea[0].IndexOf('#') "el comentario arranca en la misma columna que el resto"
}

Test-Case "la columna que se copia es la mas frecuente, no la que empuja un nombre largo" {
    $f = New-Fixture
    $serie = New-Serie $f 'corta' @{ '01-uno.md' = 'x' }

    # Una sola linea desalineada -- la de nombre largo, que no entraba antes de la columna 42 --
    # no puede arrastrar a las que vienen despues.
    $estadoPath = Join-Path $f.SeriesRoot 'series-estado.txt'
    Set-Content -LiteralPath $estadoPath -Encoding UTF8 -Value @(
        'terminada - site-paraguas                 # cerrada 2026-07-27',
        'terminada - site-checkout                 # cerrada 2026-08-06',
        'terminada - documentacion-poda-y-consistencia   # cerrada 2026-08-25',
        'pendiente 1 corta'
    )

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $linea = @(Get-Content -LiteralPath $estadoPath -Encoding UTF8 | Where-Object { $_ -match '^terminada\s+-\s+corta\b' })[0]
    Assert-Equal 42 $linea.IndexOf('#') "gana la columna de las dos alineadas, no la 47 de la linea larga"
}

Test-Case "un nombre que no entra antes de la columna corre el comentario, no lo pisa" {
    $f = New-Fixture
    $nombre = 'una-serie-con-el-nombre-larguisimo-que-no-entra'
    $serie = New-Serie $f $nombre @{ '01-uno.md' = 'x' }

    $estadoPath = Join-Path $f.SeriesRoot 'series-estado.txt'
    Set-Content -LiteralPath $estadoPath -Encoding UTF8 -Value @(
        'terminada - site-paraguas                 # cerrada 2026-07-27',
        'terminada - site-checkout                 # cerrada 2026-08-06',
        "pendiente 1 $nombre"
    )

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $linea = @(Get-Content -LiteralPath $estadoPath -Encoding UTF8 | Where-Object { $_ -match '^terminada\s+-\s+' })[-1]
    Assert-Match ([regex]::Escape("terminada - $nombre   # cerrada ")) $linea "el nombre entero, y el comentario corrido a la derecha"
}

Test-Case "sin ninguna linea con comentario no hay columna que copiar: quedan tres espacios" {
    $f = New-Fixture
    $serie = New-Serie $f 'corta' @{ '01-uno.md' = 'x' }

    $estadoPath = Join-Path $f.SeriesRoot 'series-estado.txt'
    Set-Content -LiteralPath $estadoPath -Encoding UTF8 -Value @(
        '# un encabezado no es una linea de datos, y no define ninguna columna',
        'terminada - otra-serie',
        'pendiente 1 corta'
    )

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $linea = @(Get-Content -LiteralPath $estadoPath -Encoding UTF8 | Where-Object { $_ -match '^terminada\s+-\s+corta\b' })[0]
    Assert-Match 'terminada - corta   # cerrada ' $linea "el formato de siempre"
}

Test-Case "si la linea ya decia exactamente eso, el archivo no se toca ni se avisa nada" {
    $f = New-Fixture
    $serie = New-Serie $f 'ya-cerrada' @{ '01-uno.md' = 'x' }

    # El caso real: la ultima sesion de la serie la cierra ella misma y comitea, y este bloque
    # del runner corre despues. Si reescribe, lo unico que cambia es el espaciado -- y eso queda
    # como una diferencia sin contenido en el repo destino.
    $hoy = (Get-Date).ToString('yyyy-MM-dd')
    $estadoPath = Join-Path $f.SeriesRoot 'series-estado.txt'
    Set-Content -LiteralPath $estadoPath -Encoding UTF8 -Value @(
        'terminada - site-paraguas                 # cerrada 2026-07-27',
        "terminada - ya-cerrada                    # cerrada $hoy"
    )
    git -C $f.Repo add -A 2>&1 | Out-Null
    git -C $f.Repo commit -qm "estado" 2>&1 | Out-Null

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $estadoRel = 'docs/session-prompts/series-estado.txt'
    Assert-Equal 0 @(git -C $f.Repo status --porcelain -- $estadoRel).Count "el archivo tiene que quedar igual que comiteado"
    Assert-Match 'ya figuraba terminada' $r.Salida "y se dice que no se toco"
    Assert-NotMatch 'Queda sin comitear' $r.Salida "no puede pedir un commit de algo que no cambio"
}

Test-Case "al cerrar imprime el comando de commit, y NO lo ejecuta" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-sin-comitear' @{ '01-uno.md' = 'x' }

    # El archivo de estado tiene que estar comiteado ANTES: si no, queda sin seguimiento y
    # 'git status' lo mostraria igual, y el caso no probaria nada.
    $estadoPath = Join-Path $f.SeriesRoot 'series-estado.txt'
    Set-Content -LiteralPath $estadoPath -Encoding UTF8 -Value @('pendiente 1 serie-sin-comitear')
    git -C $f.Repo add -A 2>&1 | Out-Null
    git -C $f.Repo commit -qm "estado" 2>&1 | Out-Null

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    Assert-Match 'Queda sin comitear a proposito' $r.Salida "dice que el cambio queda en el working tree"
    Assert-Match ([regex]::Escape('commit -m "docs(series): cerrar serie-sin-comitear" -- series-estado.txt')) $r.Salida `
        "y el comando, acotado a ese unico archivo"
    Assert-NotMatch 'commit -a' $r.Salida "nunca un commit que barra todo el arbol"

    $estadoRel = 'docs/session-prompts/series-estado.txt'
    $pendiente = @(git -C $f.Repo status --porcelain -- $estadoRel)
    Assert-Equal 1 $pendiente.Count "el runner no commitea: el cambio tiene que seguir sin comitear"
    Assert-Match '^\s*M' $pendiente[0] "y el archivo figura modificado"
}

# --- -Unattended: la serie corre sola ---------------------------------------
# Todos los casos de aca abajo pasan 'si' por stdin: el modo se confirma a mano y sin eso no
# arranca (hay un caso que lo verifica).

# Un prompt listo para correr sin supervision: con la marca de version que el modo exige.
function Get-PromptDesatendida([string]$cuerpo) {
    return "<!-- runner-requerido: 2.0 -->`n`n$cuerpo"
}

Test-Case "-Unattended lanza cada sesion en modo no interactivo, sin Remote Control" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-hl' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 2 $s.Count "las dos sesiones corren"
    Assert-True (@($s[0].Args) -contains '-p') "-p: la sesion no es interactiva"
    Assert-Equal 'stream-json' (Get-ArgValue $s[0] '--output-format') "el stream es el canal de vuelta"
    Assert-True (@($s[0].Args) -contains '--verbose') "stream-json en -p necesita --verbose"
    Assert-Equal 'auto' (Get-ArgValue $s[0] '--permission-mode') "en -Unattended el permiso es 'auto' y no se elige"
    Assert-NotMatch '--rc' (@($s[0].Args) -join ' ') "Remote Control es interactivo: no va"
    Assert-Match 'structured_output|"result"' (Get-ArgValue $s[0] '--json-schema') "el esquema del resultado viaja"
    Assert-Match 'SIN SUPERVISION' (Get-ArgValue $s[0] '--append-system-prompt') "y el contrato tambien"
    Assert-Match '^[0-9a-f-]{36}$' (Get-ArgValue $s[0] '--session-id') "cada sesion se lanza con su id, para poder abrirla despues"
    Assert-Equal 'serie-hl/02-dos' (Get-ArgValue $s[1] '--name') "el nombre de la sesion sigue igual"
}

Test-Case "sin -Unattended no cambia nada: ni -p, ni contrato, ni esquema" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-normal' @{ '01-uno.md' = 'x' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    $todos = @($s[0].Args) -join ' '
    Assert-NotMatch '\-p( |$)'              $todos "la corrida de siempre es interactiva"
    Assert-NotMatch '--append-system-prompt' $todos "el contrato es exclusivo de -Unattended"
    Assert-NotMatch '--json-schema'          $todos "el esquema tambien"
    Assert-Match    '--rc'                   $todos "y Remote Control sigue estando"
}

Test-Case "el contrato le dice a la sesion que su turno ES la sesion entera" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-contrato' @{ '01-uno.md' = (Get-PromptDesatendida 'la primera') }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    # VISTO en una corrida real: una sesion mando la suite de integracion al fondo, programo un
    # despertador para volver en diez minutos, y cerro el turno con 'ok' y un reason que decia
    # "en progreso, no listo para cerrar todavia". Si el contrato no se lo dice, la sesion no
    # tiene como saberlo -- y el reason no se parsea, asi que el runner tampoco puede darse
    # cuenta. Esto es lo unico que separa esa corrida de seguir sobre trabajo a medias.
    $contrato = Get-ArgValue (Get-Sesiones $f)[0] '--append-system-prompt'
    Assert-Match 'NO HAY UN DESPUES'  $contrato "que su turno es toda la sesion"
    Assert-Match 'segundo plano'      $contrato "que lo que deje corriendo atras se muere con ella"
    Assert-Match 'despertadores'      $contrato "que no hay quien la vuelva a llamar"
    Assert-Match 'a medias es "stop"' $contrato "y que un turno que no alcanzo va 'stop', no 'ok'"
}

Test-Case "una sesion que devuelve 'stop' frena la serie, y el motivo se imprime" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-stop' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n" -fakeResult 'stop' `
                            -fakeReason 'no encontre el archivo de configuracion'
    Assert-True ($r.ExitCode -ne 0) "una serie frenada no termina bien. Salida:`n$($r.Salida)"
    Assert-Equal 1 (Get-Sesiones $f).Count "la segunda sesion NO se lanza"
    Assert-Match 'pidio frenar' $r.Salida "tiene que decir que fue la sesion la que freno"
    Assert-Match 'no encontre el archivo de configuracion' $r.Salida "y el motivo que dio"
}

Test-Case "el comando para retomar se imprime ENTERO, con los flags de modo de la corrida" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-retomar' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-MaxBudgetUsd', '3.5', '-ClaudeCommand', $f.FakeClaude) "si`n" `
                            -fakeResult 'stop'
    Assert-True ($r.ExitCode -ne 0) "la serie frena. Salida:`n$($r.Salida)"

    # Un fragmento como '-StartFrom 1' obliga a reconstruir el resto justo cuando la corrida se
    # corto por algo que no esperabas. Tiene que estar TODO: el pwsh, la ruta del script, la de la
    # serie, el numero, y los flags de modo -- sin ellos la linea copiada corre distinto y nadie
    # lo dice.
    Assert-Match 'pwsh -File "[^"]+Run-SessionPrompts\.ps1"' $r.Salida "va el ejecutable y el script, con ruta"
    Assert-Match '-PromptsPath "[^"]+serie-retomar"'         $r.Salida "y la ruta de la serie, absoluta y entre comillas"
    Assert-Match '-StartFrom 1'                              $r.Salida "y el numero de la sesion que freno"
    Assert-Match '-Unattended'                               $r.Salida "y el modo, que si falta la linea corre distinto"
    Assert-Match '-MaxBudgetUsd 3\.5'                        $r.Salida "y el techo de gasto, con punto decimal"
}

Test-Case "cuando la sesion sale con error, -Unattended repite el comando para retomarla" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-error' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n" -fakeExit 7
    Assert-Equal 7 $r.ExitCode "el exit code de la sesion se propaga. Salida:`n$($r.Salida)"
    Assert-Equal 1 (Get-Sesiones $f).Count "la segunda no arranca"

    # El mismo id con el que se lanzo, no uno nuevo: es lo unico que hace util al mensaje.
    $id = Get-ArgValue (Get-Sesiones $f)[0] '--session-id'
    Assert-Match ([regex]::Escape("claude --resume $id")) $r.Salida "repite el comando con el id de la sesion que fallo"
    Assert-Match 'para retomar' $r.Salida "y dice para que sirve"
}

Test-Case "una sesion que no deja resultado frena, y se distingue de la que pidio frenar" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-mudo' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n" -fakeResult 'sin-result'
    Assert-True ($r.ExitCode -ne 0) "la ausencia de senal NO es un permiso para seguir. Salida:`n$($r.Salida)"
    Assert-Equal 1 (Get-Sesiones $f).Count "la segunda no arranca"
    Assert-Match 'sin dejar ningun resultado' $r.Salida "el diagnostico es otro que el de 'stop'"
    Assert-NotMatch 'pidio frenar' $r.Salida "y no se confunden"
    Assert-Match 'toque dos archivos' $r.Salida "dice lo ultimo que la sesion estaba haciendo"
}

Test-Case "en -Unattended el log dice a que version resolvio el CLI cada alias" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-version' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = "<!-- modelo-sugerido: haiku -->`n" + (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'modelo: claude-opus-99-9' $r.Salida "la version sale del 'init', no de una tabla del runner"
    Assert-Match 'modelo: claude-haiku-99-9' $r.Salida "y es la de cada sesion"
}

Test-Case "un 'result' sin el objeto estructurado tambien frena" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-sin-obj' @{ '01-uno.md' = (Get-PromptDesatendida 'x'); '02-dos.md' = (Get-PromptDesatendida 'y') }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n" -fakeResult 'sin-structured'
    Assert-True ($r.ExitCode -ne 0) "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'sin el resultado estructurado' $r.Salida "y lo dice"
    Assert-Equal 1 (Get-Sesiones $f).Count "la segunda no arranca"
}

Test-Case "un veredicto fuera de la enumeracion frena, no se toma como 'ok'" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-raro' @{ '01-uno.md' = (Get-PromptDesatendida 'x'); '02-dos.md' = (Get-PromptDesatendida 'y') }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n" -fakeResult 'raro'
    Assert-True ($r.ExitCode -ne 0) "exit code. Salida:`n$($r.Salida)"
    Assert-Match "result: quiza" $r.Salida "nombra el valor que llego"
    Assert-Equal 1 (Get-Sesiones $f).Count "la segunda no arranca"
}

Test-Case "una sesion que no quedo en modo auto frena, aunque devuelva 'ok'" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-sin-auto' @{ '01-uno.md' = (Get-PromptDesatendida 'x'); '02-dos.md' = (Get-PromptDesatendida 'y') }

    # MEDIDO contra el CLI real (tools\Measure-ModoAuto.ps1): con el modo auto apagado, la
    # sesion arranca en 'default', sale con exit 0 y deja un resultado que parece bueno.
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n" -fakePermissionMode 'default'
    Assert-True ($r.ExitCode -ne 0) "un 'ok' en otro modo no es un permiso para seguir. Salida:`n$($r.Salida)"
    Assert-Equal 1 (Get-Sesiones $f).Count "la segunda no arranca"
    Assert-Match "corrio en modo de permisos 'default', no en 'auto'" $r.Salida "dice en que modo quedo"
    Assert-Match 'disableAutoMode' $r.Salida "y por que puede haber pasado"
    Assert-NotMatch 'la sesion hizo lo suyo' $r.Salida "el reason de esa sesion no se presenta como resultado"
}

Test-Case "un 'init' que no dice el modo de permisos tambien frena" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-init-mudo' @{ '01-uno.md' = (Get-PromptDesatendida 'x'); '02-dos.md' = (Get-PromptDesatendida 'y') }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n" -fakePermissionMode 'sin-campo'
    Assert-True ($r.ExitCode -ne 0) "no saber el modo es no poder confiar en el resultado. Salida:`n$($r.Salida)"
    Assert-Equal 1 (Get-Sesiones $f).Count "la segunda no arranca"
    Assert-Match 'no informo en que modo de permisos corrio' $r.Salida "y lo dice"
}

Test-Case "-Unattended se niega a correr una serie que no declara el runner que necesita" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-vieja' @{
        '01-uno.md' = (Get-PromptDesatendida 'esta si')
        '02-dos.md' = 'esta no declara nada'
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 1 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match '02-dos.md' $r.Salida "nombra el prompt que falta marcar"
    Assert-NotMatch '01-uno.md' $r.Salida "y no el que si esta marcado"
    Assert-Match 'runner-requerido' $r.Salida "y dice que marca poner"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "la misma serie sin -Unattended corre igual que siempre" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-mixta' @{
        '01-uno.md' = (Get-PromptDesatendida 'con marca')
        '02-dos.md' = "<!-- automatico: no | pide una decision -->`n`nsin marca de version"
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "las marcas de -Unattended no pueden molestar a la corrida normal. Salida:`n$($r.Salida)"
    Assert-Equal 2 (Get-Sesiones $f).Count "las dos sesiones corren"
}

Test-Case "un prompt que pide un runner mas nuevo que el instalado corta" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-futuro' @{ '01-uno.md' = "<!-- runner-requerido: 99.0 -->`n`ndel futuro" }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 1 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'mas nuevo que el instalado' $r.Salida "dice cual es el problema"
    Assert-Match '-Update' $r.Salida "y como salir"
}

Test-Case "un prompt escrito para un runner anterior al contrato no corre solo" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-1x' @{ '01-uno.md' = "<!-- runner-requerido: 1.7 -->`n`nde antes" }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 1 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'declara 1.7' $r.Salida "nombra lo que el prompt dice"
}

Test-Case "una marca de -Unattended mal escrita corta, no se ignora en silencio" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-marca-mala' @{
        '01-uno.md' = "<!-- runner-requerido: dos -->`n`nx"
        '02-dos.md' = "<!-- automatico: quiza -->`n`ny"
    }

    # Sin -Unattended: una marca mal escrita es un error igual.
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 1 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'no es un numero de version' $r.Salida "la de version"
    Assert-Match 'no es un valor valido'      $r.Salida "y la de automatico, las dos juntas"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "una sesion marcada 'automatico: no' frena la corrida automatica antes de llegar" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-freno' @{
        '01-uno.md'  = (Get-PromptDesatendida 'la primera')
        '02-dos.md'  = (Get-PromptDesatendida 'la segunda')
        '03-tres.md' = "<!-- runner-requerido: 2.0 -->`n<!-- automatico: no | hace deploy a produccion -->`n`nla tercera"
        '04-cuatro.md' = (Get-PromptDesatendida 'la cuarta')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 0 $r.ExitCode "frenar donde se dijo NO es un fallo. Salida:`n$($r.Salida)"
    Assert-Equal 2 (Get-Sesiones $f).Count "corre hasta la anterior y para"
    Assert-Match 'FRENA antes de 03-tres.md' $r.Salida "y lo avisa ANTES de arrancar"
    Assert-Match 'hace deploy a produccion'  $r.Salida "con el motivo que dio el prompt"
    Assert-Match '-StartFrom 3'              $r.Salida "y como seguir a mano"

    # Entero, y SIN -Unattended: esa sesion es justamente la que no puede correr sola, asi que
    # una linea que se copia tal cual no puede pedir el modo que la tiene prohibida.
    Assert-Match 'pwsh -File "[^"]+Run-SessionPrompts\.ps1"' $r.Salida "el comando va entero"
    $linea = @($r.Salida -split '\r?\n' | Where-Object { $_ -match '-StartFrom 3' })[0]
    Assert-NotMatch '-Unattended' $linea "y sin -Unattended, que es lo que esa sesion no puede"
}

Test-Case "si la primera sesion pide humano, -Unattended no tiene nada que correr" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-freno-1' @{
        '01-uno.md' = "<!-- runner-requerido: 2.0 -->`n<!-- automatico: no -->`n`nla primera"
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 1 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
    Assert-Match 'no queda nada que correr' $r.Salida "y dice por que"
}

Test-Case "-Unattended no deja elegir el modo de permisos" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-perm' @{ '01-uno.md' = (Get-PromptDesatendida 'x') }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-FullAuto', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 1 $r.ExitCode "con -FullAuto corta. Salida:`n$($r.Salida)"
    Assert-Match 'permission-mode auto' $r.Salida "y dice cual es el modo de este modo"

    $r2 = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                             '-Unattended', '-PermissionMode', 'acceptEdits', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 1 $r2.ExitCode "con -PermissionMode tambien corta. Salida:`n$($r2.Salida)"

    # '-Auto' dice lo mismo que ya va a pasar: no molesta.
    $r3 = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                             '-Unattended', '-Auto', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 0 $r3.ExitCode "-Auto es redundante, no contradictorio. Salida:`n$($r3.Salida)"
}

Test-Case "la configuracion del repo no puede meter otro modo de permisos en -Unattended" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-perm-cfg' @{ '01-uno.md' = (Get-PromptDesatendida 'x') }
    Set-Content -LiteralPath (Join-Path $f.SeriesRoot 'session-prompts.config.json') -Encoding UTF8 -Value '{ "fullAuto": true }'

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match "Uso 'auto'" $r.Salida "se pisa, pero se DICE"

    $s = Get-Sesiones $f
    Assert-Equal 'auto' (Get-ArgValue $s[0] '--permission-mode') "y el modo es auto"
    Assert-NotMatch 'dangerously-skip-permissions' (@($s[0].Args) -join ' ') "el fullAuto del archivo no viaja"
}

Test-Case "sin confirmar, -Unattended no lanza ninguna sesion" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-sin-ok' @{ '01-uno.md' = (Get-PromptDesatendida 'x') }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "`n"
    Assert-Equal 1 $r.ExitCode "un Enter no alcanza. Salida:`n$($r.Salida)"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
    Assert-Match 'NO hay Remote Control' $r.Salida "y la advertencia dice lo que se pierde"
}

Test-Case "-MaxBudgetUsd viaja con punto decimal aunque la maquina use coma" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-techo' @{ '01-uno.md' = (Get-PromptDesatendida 'x') }

    $prologo = "[System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new('es-AR')"
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-MaxBudgetUsd', '2.5', '-ClaudeCommand', $f.FakeClaude) "si`n" -Prologo $prologo
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Equal '2.5' (Get-ArgValue (Get-Sesiones $f)[0] '--max-budget-usd') "con coma, el CLI lo leeria distinto"
}

Test-Case "-MaxBudgetUsd sin -Unattended avisa que no aplica" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-techo2' @{ '01-uno.md' = 'x' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-MaxBudgetUsd', '2', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 1 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'solo aplica con -Unattended' $r.Salida "y dice por que"
}

# --- -ResumeWhen5HoursLimit: esperar el limite y reanudar --------------------
# El comportamiento del CLI real que esto asume esta MEDIDO, no supuesto, y la medicion se
# rehace sin gastar cuota con: pwsh -File .\tools\Measure-Limite5Horas.ps1
#
# Aca el doble emite el mismo evento que emite claude.exe. 'resetsAt' se pasa como un offset en
# segundos: negativo = el limite ya vencio, que es como se prueba el resume sin que la suite se
# quede esperando cinco horas.

Test-Case "-ResumeWhen5HoursLimit sin -Unattended avisa que no aplica" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-lim0' @{ '01-uno.md' = 'x' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-ResumeWhen5HoursLimit', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 1 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'solo aplica con -Unattended' $r.Salida "y dice por que"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza nada"
}

Test-Case "sin el flag, el limite de 5 horas frena la serie como cualquier otra falla" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-lim1' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n" -fakeLimit 'five_hour'
    Assert-True ($r.ExitCode -ne 0) "la serie no termina bien. Salida:`n$($r.Salida)"
    Assert-Equal 1 (Get-Sesiones $f).Count "no reanuda nada, y la segunda sesion no se lanza"
    Assert-Match 'limite de uso de 5 horas' $r.Salida "el motivo se dice con todas las letras"
    Assert-Match '-ResumeWhen5HoursLimit' $r.Salida "y se dice que hay una forma de que espere"

    # El comando que sirve aca no es el que se acaba de cortar: es el que no se hubiera cortado.
    # Repetir la misma linea sin el flag es repetir el corte a la vuelta de cinco horas.
    Assert-Match 'pwsh -File "[^"]+Run-SessionPrompts\.ps1"[^\r\n]+-ResumeWhen5HoursLimit' $r.Salida `
        "y el comando entero para retomar YA lleva el flag"
}

Test-Case "con el flag, espera el limite y reanuda LA MISMA sesion con el mismo contrato" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-lim2' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ResumeWhen5HoursLimit', '-ClaudeCommand', $f.FakeClaude) "si`n" `
                            -fakeLimit 'five_hour' -fakeLimitCalls 1
    Assert-Equal 0 $r.ExitCode "la serie termina bien. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 3 $s.Count "la primera choca, se reanuda, y despues corre la segunda"

    $idOriginal = Get-ArgValue $s[0] '--session-id'
    Assert-Match '^[0-9a-f-]{36}$' $idOriginal "la sesion que choco tenia su id"
    Assert-Equal $idOriginal (Get-ArgValue $s[1] '--resume') "reanuda ESA sesion, no una nueva"
    Assert-True (-not (Get-ArgValue $s[1] '--session-id')) "un resume no crea una sesion nueva"

    # Lo que hace que la sesion reanudada pueda dejar resultado: sin estos dos, el semaforo la
    # leeria como una sesion que se colgo.
    Assert-Match 'structured_output|"result"' (Get-ArgValue $s[1] '--json-schema') "el esquema viaja tambien en el resume"
    Assert-Match 'SIN SUPERVISION' (Get-ArgValue $s[1] '--append-system-prompt') "y el contrato tambien"
    Assert-Equal 'auto' (Get-ArgValue $s[1] '--permission-mode') "el resume corre con los mismos permisos"

    # El prompt de continuacion, con sus acentos: es el que se probo a mano.
    Assert-Equal ([char]0x4C + "e pegaste al l" + [char]0xED + "mite de 5 horas. Continu" + [char]0xE1 + ".") (Get-PromptTexto $s[1]) `
        "la sesion reanudada recibe el prompt corto de continuacion, no el original de nuevo"
}

Test-Case "la espera va hasta el vencimiento MAS el margen, no hasta el vencimiento" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-lim3' @{ '01-uno.md' = (Get-PromptDesatendida 'la primera') }

    # El limite vence 297 segundos ANTES de ahora: con el margen de 5 minutos, el runner tiene
    # que esperar unos 3 segundos mas. Si el margen no existiera, reanudaria al instante.
    $reloj = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ResumeWhen5HoursLimit', '-ClaudeCommand', $f.FakeClaude) "si`n" `
                            -fakeLimit 'five_hour' -fakeLimitCalls 1 -fakeLimitResetIn -297
    $reloj.Stop()

    Assert-Equal 0 $r.ExitCode "la serie termina bien. Salida:`n$($r.Salida)"
    Assert-Equal 2 (Get-Sesiones $f).Count "choco y se reanudo"
    Assert-True ($reloj.Elapsed.TotalSeconds -ge 2) "tiene que haber esperado el margen (tardo $([Math]::Round($reloj.Elapsed.TotalSeconds,1))s)"
    Assert-Match 'reanudo' $r.Salida "y decir cuando iba a reanudar"
}

Test-Case "si vuelve a pegarle al limite despues de reanudar, la serie frena" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-lim4' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ResumeWhen5HoursLimit', '-ClaudeCommand', $f.FakeClaude) "si`n" `
                            -fakeLimit 'five_hour' -fakeLimitCalls 9
    Assert-True ($r.ExitCode -ne 0) "la serie no termina bien. Salida:`n$($r.Salida)"
    Assert-Equal 2 (Get-Sesiones $f).Count "una espera por sesion: choca, reanuda, y ahi corta"
    Assert-Match 'volvio a pegarle al limite' $r.Salida "y dice que ya habia reanudado una vez"
}

Test-Case "un limite que no es el de 5 horas no dispara ninguna espera" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-lim5' @{ '01-uno.md' = (Get-PromptDesatendida 'la primera') }

    # El semanal llega por el mismo evento y se ve casi igual, pero no se destraba esperando un
    # rato: confundirlos dejaria la serie dormida por algo que ninguna espera arregla.
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ResumeWhen5HoursLimit', '-ClaudeCommand', $f.FakeClaude) "si`n" `
                            -fakeLimit 'seven_day' -fakeLimitCalls 1
    Assert-True ($r.ExitCode -ne 0) "la serie no termina bien. Salida:`n$($r.Salida)"
    Assert-Equal 1 (Get-Sesiones $f).Count "no reanuda nada"
    Assert-NotMatch 'donde quedo' $r.Salida "y no anuncia ninguna reanudacion"
    Assert-Match 'limite de uso semanal alcanzado' $r.Salida "pero SI dice cual fue el limite: un 'exit 1' pelado manda a buscar un bug que no existe"
}

Test-Case "un vencimiento absurdamente lejos no deja la serie dormida: corta y lo dice" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-lim6' @{ '01-uno.md' = (Get-PromptDesatendida 'la primera') }

    # Un limite de 5 horas no puede vencer dentro de 20. Si el evento lo dice, algo no es lo que
    # creemos, y esperar 20 horas es la peor manera de enterarse.
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ResumeWhen5HoursLimit', '-ClaudeCommand', $f.FakeClaude) "si`n" `
                            -fakeLimit 'five_hour' -fakeLimitCalls 1 -fakeLimitResetIn 72000
    Assert-True ($r.ExitCode -ne 0) "la serie no termina bien. Salida:`n$($r.Salida)"
    Assert-Equal 1 (Get-Sesiones $f).Count "no reanuda nada"
    Assert-Match 'no espero' $r.Salida "y dice por que no espero"
}

Test-Case "-ResumeWhen5HoursLimit se anuncia antes de arrancar, no se descubre corriendo" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-lim7' @{ '01-uno.md' = (Get-PromptDesatendida 'x') }

    # Sin confirmar: alcanza con ver lo que se le dijo al humano ANTES de la primera sesion.
    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ResumeWhen5HoursLimit', '-MaxBudgetUsd', '3',
                            '-ClaudeCommand', $f.FakeClaude) "`n"
    Assert-Equal 1 $r.ExitCode "sin 'si' no arranca. Salida:`n$($r.Salida)"
    Assert-Match 'ESPERANDO' $r.Salida "la advertencia dice que la maquina se queda esperando"
    Assert-Match 'por invocacion' $r.Salida "y que el techo de gasto se puede duplicar"
}

Test-Case "el esquema y el contrato tambien cruzan intactos hacia un .exe nativo" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    $serie = New-Serie $f 'serie-args' @{ '01-uno.md' = (Get-PromptDesatendida 'x') }

    # El esquema es JSON con comillas dobles por todos lados, y el contrato es un texto multilinea
    # con comillas adentro: son exactamente las dos formas que este script existe para no romper.
    # Con -Legacy el llamador deja el modo de pasaje de argumentos en el viejo, y el runner tiene
    # que fijarlo igual para estos dos argumentos, no solo para el prompt.
    $env:FAKE_CLAUDE_STREAM = 'todo bien'
    try {
        $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                                '-Unattended', '-ClaudeCommand', $script:EcoExe) "si`n" -Legacy
    } finally {
        Remove-Item Env:\FAKE_CLAUDE_STREAM -ErrorAction SilentlyContinue
    }
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match "modo fijado en 'Standard'" $r.Salida "el runner fija el modo tambien en esta corrida"

    $s = Get-Sesiones $f
    $esquema = Get-ArgValue $s[0] '--json-schema'
    $contrato = Get-ArgValue $s[0] '--append-system-prompt'

    # El esquema tiene que seguir siendo JSON valido del otro lado: si una comilla se perdio en el
    # camino, esto revienta -- que es justo lo que queremos que pase en un test y no en una corrida.
    $o = $esquema | ConvertFrom-Json
    Assert-Equal 'ok'   $o.properties.result.enum[0] "el esquema cruza como JSON valido"
    Assert-Equal 'stop' $o.properties.result.enum[1] "con los dos valores del enum"

    Assert-Match 'SIN SUPERVISION HUMANA' $contrato "el contrato cruza entero"
    Assert-Match 'Ante la duda, "stop"'    $contrato "con sus comillas dobles adentro"
    Assert-True ($contrato.Contains("`n"))  "y multilinea: es lo que el shim .cmd truncaria"
}

Test-Case "al terminar una corrida interactiva se avisa que -Unattended existe" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-oferta' @{ '01-uno.md' = 'la primera'; '02-dos.md' = 'la segunda' }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match 'Si cerrar con /exit te molesta' $r.Salida "el aviso aparece al final"
    Assert-Match 'sin\s+Remote Control'           $r.Salida "y dice lo que se pierde, no solo lo que se gana"

    # Sin comando para copiar: la serie que acaba de terminar no se vuelve a correr, y mandarlo a
    # correr ESTA seria mandarlo a ningun lado.
    Assert-NotMatch '-PromptsPath.*-Unattended' $r.Salida "no va un comando sobre una serie ya terminada"
}

Test-Case "el aviso de -Unattended no aparece donde seria ruido" {
    $f = New-Fixture

    # Una sola sesion: no hay "cada sesion" que moleste.
    $sola = New-Serie $f 'serie-sola' @{ '01-uno.md' = 'unica' }
    $r1 = Invoke-Runner $f @('-PromptsPath', $sola, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r1.ExitCode "exit code. Salida:`n$($r1.Salida)"
    Assert-NotMatch 'te molesta' $r1.Salida "con una sola sesion el aviso no tiene sentido"

    # Y en una corrida que ya es desatendida, menos todavia.
    $dos = New-Serie $f 'serie-ya-desatendida' @{
        '01-uno.md' = (Get-PromptDesatendida 'la primera')
        '02-dos.md' = (Get-PromptDesatendida 'la segunda')
    }
    $r2 = Invoke-Runner $f @('-PromptsPath', $dos, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                             '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 0 $r2.ExitCode "exit code. Salida:`n$($r2.Salida)"
    Assert-NotMatch 'te molesta' $r2.Salida "ya lo esta usando"
}

Test-Case "un prompt guardado en la ANSI de Windows corta, en vez de perder los acentos" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-ansi' @{ '01-uno.md' = 'sin acentos'; '02-dos.md' = 'x'; '03-tres.md' = 'x' }

    # Los acentos por codigo: este archivo se mantiene en ASCII puro.
    $conAcentos = "Objetivo: la ejecuci" + [char]0x00F3 + "n del compa" + [char]0x00F1 + "ero."
    [System.IO.File]::WriteAllText((Join-Path $serie '02-dos.md'), $conAcentos, [System.Text.Encoding]::GetEncoding(1252))
    # UTF-16 SIN BOM: pasa la validacion de UTF-8 (el NUL es un byte valido) y se leeria como basura.
    [System.IO.File]::WriteAllText((Join-Path $serie '03-tres.md'), 'texto ascii', [System.Text.UnicodeEncoding]::new($false, $false))

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 1 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Equal 0 (Get-Sesiones $f).Count "no lanza NINGUNA sesion: el corte es antes de todo"
    Assert-Match '02-dos.md: no es UTF-8 valido' $r.Salida "nombra el archivo y el motivo"
    Assert-Match '03-tres.md: tiene bytes NUL'   $r.Salida "y el UTF-16 sin BOM se distingue"
    Assert-NotMatch '01-uno.md' $r.Salida "el que esta bien no se nombra"
    Assert-Match 'utf8NoBOM' $r.Salida "y dice como convertirlo"
}

Test-Case "UTF-8 con BOM, UTF-16 con BOM y ASCII puro se aceptan sin ruido" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-encodings' @{ '01-uno.md' = 'x'; '02-dos.md' = 'x'; '03-tres.md' = 'x' }

    $conAcentos = "la ejecuci" + [char]0x00F3 + "n del compa" + [char]0x00F1 + "ero"
    [System.IO.File]::WriteAllText((Join-Path $serie '01-uno.md'), $conAcentos, [System.Text.UTF8Encoding]::new($true))
    [System.IO.File]::WriteAllText((Join-Path $serie '02-dos.md'), $conAcentos, [System.Text.UnicodeEncoding]::new($false, $true))
    [System.IO.File]::WriteAllText((Join-Path $serie '03-tres.md'), 'nada mas que ascii', [System.Text.Encoding]::ASCII)

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $f.FakeClaude)
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-NotMatch 'no estan guardados en UTF-8' $r.Salida "ninguno de los tres puede molestar"

    $s = Get-Sesiones $f
    Assert-Equal 3 $s.Count "las tres corren"
    Assert-Equal $conAcentos (Get-PromptTexto $s[0]) "y el texto con acentos cruza intacto (BOM UTF-8)"
    Assert-Equal $conAcentos (Get-PromptTexto $s[1]) "y tambien desde UTF-16 con BOM"
}

Test-Case "las marcas se leen igual si el repo destino entrega los .md en CRLF" {
    $f = New-Fixture
    $serie = New-Serie $f 'serie-crlf' @{ '01-uno.md' = 'x'; '02-dos.md' = 'x'; '03-tres.md' = 'x' }

    # CRLF explicito, que es como Git para Windows deja los .md en un repo SIN .gitattributes.
    # Es el caso normal en un repo destino, no un borde: si el patron de las marcas no lo
    # contempla, ninguna marca aplica y no aplica EN SILENCIO.
    $crlf = @{
        '01-uno.md'  = "<!-- runner-requerido: 2.0 -->`r`n<!-- effort-sugerido: low -->`r`n`r`nla primera"
        '02-dos.md'  = "<!-- runner-requerido: 2.0 -->`r`n<!-- modelo-sugerido: sonnet -->`r`n`r`nla segunda"
        '03-tres.md' = "<!-- runner-requerido: 2.0 -->`r`n<!-- automatico: no | pide un humano -->`r`n`r`nla tercera"
    }
    foreach ($nombre in $crlf.Keys) {
        [System.IO.File]::WriteAllText((Join-Path $serie $nombre), $crlf[$nombre], [System.Text.UTF8Encoding]::new($false))
    }

    $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                            '-Unattended', '-ClaudeCommand', $f.FakeClaude) "si`n"
    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"

    $s = Get-Sesiones $f
    Assert-Equal 2 $s.Count "la tercera pide humano: la corrida frena antes"
    Assert-Match 'FRENA antes de 03-tres.md' $r.Salida "la marca 'automatico' tiene que leerse con CRLF"
    Assert-Match 'pide un humano' $r.Salida "y su motivo tambien"
    Assert-Equal 'low' (Get-ArgValue $s[0] '--effort') "la de effort tambien"
    Assert-Equal 'sonnet' (Get-ArgValue $s[1] '--model') "y la de modelo"
    Assert-NotMatch 'no lo declaran' $r.Salida "y la de version: sin ella -Unattended ni arrancaria"
}

# El canal de vuelta tiene DOS lados, y cada uno se rompe distinto. Un solo caso no alcanza: si el
# runner leyera mal Y escribiera mal con la MISMA codificacion equivocada, los bytes que salen son
# iguales a los que entraron y el error se cancela. Esta MEDIDO: un caso solo dejaba pasar una de
# las dos mutaciones. Por eso van separados.

Test-Case "el runner LEE bien el resultado con acentos aunque la consola no este en UTF-8" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    $serie = New-Serie $f 'serie-utf8-lee' @{ '01-uno.md' = (Get-PromptDesatendida 'x') }

    # Los acentos se arman por codigo: este archivo se mantiene en ASCII puro, como los .ps1 del
    # producto. El .exe los emite en bytes UTF-8 crudos.
    $conAcentos = "ejecuci" + [char]0x00F3 + "n " + [char]0x00F1 + "andu compa" + [char]0x00F1 + "ero"
    $env:FAKE_CLAUDE_STREAM = $conAcentos
    $env:HOST_LOG = Join-Path $f.Repo 'consola.txt'

    # El pwsh hijo arranca con la consola en la ANSI de Windows: ahi el runner tiene que ponerla en
    # UTF-8 o los bytes del .exe se leen como mojibake. Write-Host se desvia a un archivo escrito en
    # UTF-8 explicito, para que lo unico bajo medicion sea la LECTURA.
    $prologo = "[Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(1252); " +
               "function Write-Host { param([Parameter(Position=0, ValueFromRemainingArguments=`$true)]`$Object, `$ForegroundColor, [switch]`$NoNewline) " +
               "Add-Content -LiteralPath `$env:HOST_LOG -Value ((@(`$Object) -join ' ')) -Encoding UTF8 }"
    try {
        $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                                '-Unattended', '-ClaudeCommand', $script:EcoExe) "si`n" -Prologo $prologo
        $consola = Get-Content -LiteralPath $env:HOST_LOG -Raw -Encoding UTF8
    } finally {
        Remove-Item Env:\FAKE_CLAUDE_STREAM -ErrorAction SilentlyContinue
        Remove-Item Env:\HOST_LOG -ErrorAction SilentlyContinue
    }

    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match ([regex]::Escape($conAcentos)) $consola "el 'reason' tiene que decodificarse byte a byte, no como mojibake"
}

Test-Case "el runner ESCRIBE en UTF-8, y lo fija antes de su primera linea" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    $serie = New-Serie $f 'serie-utf8-escribe' @{ '01-uno.md' = (Get-PromptDesatendida 'x') }

    # Aca el .exe emite la linea en ASCII PURO, con los acentos como escapes del JSON: la lectura no
    # puede fallar, asi que lo unico medido es con que codificacion el runner IMPRIME lo que ya
    # decodifico bien. Sin desviar Write-Host: se mide la consola de verdad.
    $env:FAKE_CLAUDE_STREAM_JSON = 'ejecuci\u00f3n \u00f1andu compa\u00f1ero'
    $esperado = "ejecuci" + [char]0x00F3 + "n " + [char]0x00F1 + "andu compa" + [char]0x00F1 + "ero"

    $prologo = "[Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(1252)"
    $previo = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        $r = Invoke-Runner $f @('-PromptsPath', $serie, '-StartFrom', '0', '-Model', 'opus', '-Effort', 'high',
                                '-Unattended', '-ClaudeCommand', $script:EcoExe) "si`n" -Prologo $prologo
    } finally {
        [Console]::OutputEncoding = $previo
        Remove-Item Env:\FAKE_CLAUDE_STREAM_JSON -ErrorAction SilentlyContinue
    }

    Assert-Equal 0 $r.ExitCode "exit code. Salida:`n$($r.Salida)"
    Assert-Match ([regex]::Escape($esperado)) $r.Salida "si el encoding se fija tarde, el host sigue escribiendo en la ANSI vieja"
}

# Los dos casos de arriba miran el canal que se PARSEA, que solo existe en -Unattended. Pero por
# ese mismo stdout vuelve todo lo que la sesion escribe en una corrida normal, y la sesion del
# CLAUDE.md que lanza el instalador: ahi nadie parsea nada, y aun asi la consola tiene que estar en
# UTF-8, porque si no cada acento se dibuja como mojibake.
#
# Van dos casos y no uno porque son dos procesos distintos y cada uno tiene que arreglarse solo:
# MEDIDO, con el runner en la ANSI y el instalador en UTF-8 la salida sale rota lo mismo.

Test-Case "el runner pone la consola en UTF-8 tambien SIN -Unattended" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $f = New-Fixture
    $serie = New-Serie $f 'serie-utf8-atendida' @{ '01-uno.md' = 'hola' }

    $conAcentos = "ejecuci" + [char]0x00F3 + "n " + [char]0x00F1 + "andu compa" + [char]0x00F1 + "ero"
    $env:FAKE_CLAUDE_LOG = $f.Log
    $env:FAKE_CLAUDE_STREAM = $conAcentos
    try {
        $r = Invoke-EnConsolaAnsi $f.Runner @('-SkipUpdateCheck', '-PromptsPath', $serie, '-StartFrom', '0',
                                              '-Model', 'opus', '-Effort', 'high', '-ClaudeCommand', $script:EcoExe) `
                                  (Join-Path $f.Repo 'consola.txt') "`n`n"
    } finally {
        Remove-Item Env:\FAKE_CLAUDE_STREAM -ErrorAction SilentlyContinue
    }

    Assert-Match ([regex]::Escape($conAcentos)) $r.Salida "lo que escribe la sesion pasa derecho a la pantalla: tiene que llegar entero"
}

Test-Case "el instalador pone la consola en UTF-8 antes de la sesion del CLAUDE.md" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $repo = New-RepoVacio
    $conAcentos = "ejecuci" + [char]0x00F3 + "n " + [char]0x00F1 + "andu compa" + [char]0x00F1 + "ero"
    $env:FAKE_CLAUDE_LOG = Join-Path $repo 'claude.log'
    $env:FAKE_CLAUDE_STREAM = $conAcentos
    try {
        $r = Invoke-EnConsolaAnsi $script:Instalador @('-Repo', $repo, '-ClaudeCommand', $script:EcoExe) `
                                  (Join-Path $repo 'consola.txt')
    } finally {
        Remove-Item Env:\FAKE_CLAUDE_STREAM -ErrorAction SilentlyContinue
    }

    Assert-True (Test-Path -LiteralPath $env:FAKE_CLAUDE_LOG) "tenia que haber lanzado la sesion. Salida:`n$($r.Salida)"
    Assert-Match ([regex]::Escape($conAcentos)) $r.Salida "el informe de esa sesion es lo primero que ve el que instala"
}

# Lo que NO se puede arreglar de este lado se avisa. Viniendo de un runner anterior a la 2.0.1, el
# que lee la salida del instalador es ese runner, en la ANSI de Windows: el informe de la sesion
# del CLAUDE.md sale roto igual. El instalador lo sabe --la version previa esta en la marca-- y
# pone una linea antes, para que nadie crea que se corrompio algo.

Test-Case "viniendo de un runner viejo, el instalador avisa que el mojibake es solo estetico" {
    Initialize-EcoExe
    if (-not $script:EcoExe) { Skip-Case $script:EcoMotivo }

    $repo = New-RepoVacio
    $marca = Join-Path $repo 'docs\session-prompts\.session-prompts-version'
    $env:FAKE_CLAUDE_LOG = Join-Path $repo 'claude.log'

    # Una instalacion cualquiera, para tener runner y marca. Despues se le cambia la version a
    # mano: es la unica parte de la marca que mira este aviso, y asi el caso no necesita bajar
    # ningun release viejo.
    Invoke-Instalador $repo @() | Out-Null
    $ansi  = "[Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(1252)"
    $utf8  = "[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new(`$false)"
    $args_ = @('-ClaudeCommand', $script:EcoExe)

    function Set-VersionDeLaMarca([string]$version) {
        $j = Get-Content -LiteralPath $marca -Raw -Encoding UTF8 | ConvertFrom-Json
        $j.version = $version
        Set-Content -LiteralPath $marca -Value ($j | ConvertTo-Json) -Encoding UTF8
    }

    Set-VersionDeLaMarca '1.7.0'
    $viejo = Invoke-Instalador $repo $args_ $ansi
    Assert-Match 'solo estetico' $viejo.Salida "viniendo de la 1.7.0 y con la consola en ANSI, hay que avisar"
    Assert-Match '1\.7\.0' $viejo.Salida "y nombrar de que version se viene"

    # Con la consola ya en UTF-8 no hay nada que avisar, aunque se venga de la misma version vieja.
    Set-VersionDeLaMarca '1.7.0'
    $enUtf8 = Invoke-Instalador $repo $args_ $utf8
    Assert-NotMatch 'solo estetico' $enUtf8.Salida "en una consola UTF-8 no sale roto nada"

    # Y viniendo de un runner que ya lo arregla, tampoco: ese lee en UTF-8.
    Set-VersionDeLaMarca "$($script:VersionQueFijaElEncoding)"
    $nuevo = Invoke-Instalador $repo $args_ $ansi
    Assert-NotMatch 'solo estetico' $nuevo.Salida "desde la $($script:VersionQueFijaElEncoding) el runner lee en UTF-8"
}

# --- Las teclas de mas -----------------------------------------------------
# Un Enter doble en una pregunta contestaba tambien la siguiente. Eso solo existe con un teclado de
# verdad: con la entrada redirigida, que es como corre el resto de la suite, no hay buffer que
# vaciar. Por eso el runner corre aca en una consola propia, oculta, con las teclas inyectadas.

Test-Case "un Enter de mas no contesta la pregunta siguiente" {
    if (-not $IsWindows) { Skip-Case "las teclas se inyectan con la API de consola de Windows" }

    $f = New-Fixture
    New-Serie $f 'serie-teclas' @{ '01-uno.md' = (Get-PromptDesatendida 'hola') } | Out-Null

    # El doble de Read-Host anota si al preguntar quedaba alguna tecla pendiente, contesta, y deja
    # dos Enter de mas: uno en el acto y otro 80 ms despues, que es el segundo golpe de un doble.
    $driver = Join-Path $f.Repo 'consola-con-teclas.ps1'
    Set-Content -LiteralPath $driver -Encoding UTF8 -Value @'
param([string]$Runner, [string]$Claude, [string]$Anotado, [string]$Pantalla)
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Threading;
public static class Teclado {
    [StructLayout(LayoutKind.Explicit, CharSet = CharSet.Unicode)]
    public struct Evento {
        [FieldOffset(0)]  public ushort Tipo;
        [FieldOffset(4)]  public int Abajo;
        [FieldOffset(8)]  public ushort Repeticiones;
        [FieldOffset(10)] public ushort Tecla;
        [FieldOffset(12)] public ushort Scan;
        [FieldOffset(14)] public char Caracter;
        [FieldOffset(16)] public uint Estado;
    }
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
    [DllImport("kernel32.dll", EntryPoint = "WriteConsoleInputW")]
    static extern bool WriteConsoleInput(IntPtr h, Evento[] e, int n, out int escritos);
    public static void Enter() {
        Evento[] e = new Evento[2];
        for (int i = 0; i < 2; i++) {
            e[i].Tipo = 1; e[i].Abajo = 1 - i; e[i].Repeticiones = 1; e[i].Tecla = 13; e[i].Caracter = '\r';
        }
        int n;
        WriteConsoleInput(GetStdHandle(-10), e, 2, out n);
    }
    public static void EnterEn(int ms) {
        Thread t = new Thread(delegate() { Thread.Sleep(ms); Enter(); });
        t.IsBackground = true;
        t.Start();
    }
}
"@
function Read-Host([string]$pregunta) {
    # Nadie contesta en menos de esto: si el segundo golpe llega ahora, la pregunta se lo come.
    Start-Sleep -Milliseconds 150
    Add-Content -LiteralPath $Anotado -Encoding UTF8 -Value ("{0}|{1}" -f [Console]::KeyAvailable, $pregunta)
    [Teclado]::Enter()
    [Teclado]::EnterEn(80)
    if ($pregunta -match 'pega una ruta') { return '1' }
    if ($pregunta -match "Escribi 'si'")  { return 'si' }
    return ''
}
[Teclado]::Enter()
if (-not [Console]::KeyAvailable) { Set-Content -LiteralPath $Anotado -Value 'SIN-TECLADO'; exit 3 }
& $Runner -SkipUpdateCheck -Unattended -ClaudeCommand $Claude *> $Pantalla
'@

    $anotado = Join-Path $f.Repo 'preguntas.txt'
    $pantalla = Join-Path $f.Repo 'pantalla.txt'
    $env:FAKE_CLAUDE_LOG = $f.Log
    $p = Start-Process pwsh -WindowStyle Hidden -PassThru -WorkingDirectory $f.Repo -ArgumentList @(
        '-NoProfile', '-File', "`"$driver`"", "`"$($f.Runner)`"", "`"$($f.FakeClaude)`"", "`"$anotado`"", "`"$pantalla`"")
    if (-not $p.WaitForExit(60000)) { $p.Kill(); throw "la consola con teclas no termino en 60 segundos" }

    $lineas = @(if (Test-Path -LiteralPath $anotado) { Get-Content -LiteralPath $anotado -Encoding UTF8 })
    if ($lineas -contains 'SIN-TECLADO') { Skip-Case "esta sesion no puede abrir una consola con teclado" }
    $visto = if (Test-Path -LiteralPath $pantalla) { Get-Content -LiteralPath $pantalla -Raw } else { '' }

    Assert-Equal 5 $lineas.Count "serie, desde donde, modelo, effort y confirmacion. Pantalla:`n$visto"
    foreach ($l in $lineas) { Assert-Match '^False\|' $l "quedo una tecla pendiente al preguntar" }
    Assert-Equal 1 @(Get-Sesiones $f).Count "y la corrida arranca igual"
}

Test-Case "ninguna pregunta del runner llama a Read-Host por su cuenta" {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Runner, [ref]$null, [ref]$null)
    $llamadas = @($ast.FindAll({
        param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Read-Host'
    }, $true))
    Assert-Equal 1 $llamadas.Count "la unica llamada es la de Read-Respuesta, que descarta lo pendiente antes"
}

# --- Cierre ---------------------------------------------------------------

Write-Host ""
$omitidos = if ($script:Omitidos -gt 0) { ", $script:Omitidos omitidos" } else { "" }
if ($script:Fallados -eq 0) {
    Write-Host "$script:Pasados casos, todos verdes$omitidos." -ForegroundColor Green
} else {
    Write-Host "$script:Pasados verdes, $script:Fallados en rojo$omitidos." -ForegroundColor Red
}

if ($KeepTemp) {
    Write-Host "Temporales conservados:" -ForegroundColor DarkGray
    $script:Temporales | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
} else {
    foreach ($t in $script:Temporales) {
        if (Test-Path -LiteralPath $t) {
            try { Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction Stop } catch { }
        }
    }
}

exit ([int]($script:Fallados -gt 0))
