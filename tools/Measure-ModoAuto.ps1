#Requires -Version 7.0
<#
.SYNOPSIS
    Mide que hace claude.exe con '--permission-mode auto' cuando el modo auto no esta disponible.

.DESCRIPTION
    Levanta la API falsa (tools\Start-FakeAnthropicApi.ps1), apunta el CLI ahi con
    ANTHROPIC_BASE_URL y corre la misma sesion headless que lanza -Unattended, dos veces: con el
    modo auto disponible, y con el modo auto apagado por 'disableAutoMode' en un --settings.

    De ahi salen las respuestas de las que depende el chequeo de modo del semaforo de
    -Unattended, y ninguna esta en la documentacion oficial:

      1. si el evento 'init' del stream dice en que modo de permisos QUEDO la sesion (no el que
         se pidio): si no lo dijera, el runner no tendria como saberlo;
      2. si '--permission-mode auto' sin el modo disponible falla, o arranca igual en otro modo
         (desde la 2.1.323 arranca en Manual, que es 'default'): si arrancara igual con exit 0,
         que es lo que pasa, el runner tiene que mirar el 'init' para no seguir sobre una
         sesion que no pudo usar las herramientas.

    No gasta cuota: ninguna request sale de la maquina. Se corre de nuevo cuando el CLI cambia de
    version -- que es cuando estas respuestas pueden dejar de ser ciertas.

    El login normal se deja como esta a proposito: ver el encabezado de Start-FakeAnthropicApi.ps1.

.PARAMETER ClaudeCommand
    Que ejecutable medir. Default: el 'claude' que este en el PATH.

.PARAMETER KeepTemp
    No borra la carpeta temporal con los logs y los streams capturados.

.EXAMPLE
    pwsh -File .\tools\Measure-ModoAuto.ps1

.NOTES
    Devuelve exit code 1 si alguna respuesta dejo de ser la esperada. Asi el arnes tambien sirve
    de alarma cuando una version nueva del CLI cambia el contrato.
#>

[CmdletBinding()]
param(
    [string]$ClaudeCommand = 'claude',
    [switch]$KeepTemp
)

$ErrorActionPreference = 'Stop'

$script:EncodingPrevio = $null
try {
    $script:EncodingPrevio = [Console]::OutputEncoding
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
} catch { }

$script:Servidor = Join-Path $PSScriptRoot 'Start-FakeAnthropicApi.ps1'
$script:Hallazgos = [System.Collections.Generic.List[object]]::new()

# El contrato real del runner, copiado tal cual: si se mide con otro esquema, no se esta midiendo
# lo que el producto hace.
$script:Esquema = '{"type":"object","properties":{"result":{"type":"string","enum":["ok","stop"]},"reason":{"type":"string"}},"required":["result","reason"],"additionalProperties":false}'

function Add-Hallazgo([string]$pregunta, [string]$esperado, [string]$obtenido, [bool]$bien) {
    $script:Hallazgos.Add([pscustomobject]@{
        Pregunta = $pregunta
        Esperado = $esperado
        Obtenido = $obtenido
        Bien     = $bien
    })
}

# --- El ejecutable a medir ------------------------------------------------

# Un 'claude' que resuelve a un shim .cmd no sirve para medir nada (es la misma razon por la que
# el runner no arranca con uno): se busca el .exe al lado, como hace el runner.
function Resolve-Claude([string]$comando) {
    $cmd = Get-Command $comando -ErrorAction SilentlyContinue
    if (-not $cmd) { return $null }
    $ruta = $cmd.Source
    if ($ruta -match '\.(cmd|bat)$') {
        $alLado = [System.IO.Path]::ChangeExtension($ruta, 'exe')
        if (Test-Path -LiteralPath $alLado) { return $alLado }
        return $null
    }
    return $ruta
}

# --- El servidor ----------------------------------------------------------

function Start-Servidor([string]$estado, [string]$log, [string]$escenario) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName  = (Get-Command pwsh).Source
    $psi.Arguments = "-NoProfile -File `"$script:Servidor`" -Scenario $escenario -StateFile `"$estado`" -RequestLog `"$log`""
    $psi.RedirectStandardOutput = $true
    $psi.UseShellExecute = $false

    $proceso = [System.Diagnostics.Process]::Start($psi)

    # La primera linea dice en que puerto quedo. Sin eso no hay a donde apuntar el CLI.
    $primera = $proceso.StandardOutput.ReadLine()
    if ($primera -notmatch '^LISTENING (\S+)$') {
        throw "el servidor no anuncio su puerto (dijo: '$primera')"
    }

    return [pscustomobject]@{ Proceso = $proceso; BaseUrl = $Matches[1] }
}

# --- Correr una sesion ----------------------------------------------------

function Invoke-Sesion([string]$exe, [string[]]$argumentos, [string]$dondeGuardar) {
    $lineas = & $exe @argumentos 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE

    Set-Content -LiteralPath $dondeGuardar -Value $lineas -Encoding UTF8

    $eventos = @()
    foreach ($linea in $lineas) {
        try { $eventos += ($linea | ConvertFrom-Json) } catch { }
    }

    $init   = @($eventos | Where-Object { $_.type -eq 'system' -and $_.subtype -eq 'init' })[0]
    $result = @($eventos | Where-Object { $_.type -eq 'result' })[0]

    return [pscustomobject]@{
        ExitCode     = $code
        Init         = $init
        Modo         = if ($init) { "$($init.permissionMode)" } else { $null }
        Estructurado = if ($result) { $result.structured_output } else { $null }
    }
}

# --- La medicion ----------------------------------------------------------

$exe = Resolve-Claude $ClaudeCommand
if (-not $exe) {
    Write-Host "No encontre un ejecutable nativo para '$ClaudeCommand'." -ForegroundColor Red
    Write-Host "Si tu 'claude' es un shim .cmd, tiene que haber un .exe con el mismo nombre al lado." -ForegroundColor DarkGray
    exit 2
}

$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("rsp-arnes-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $temp -Force | Out-Null

$estado = Join-Path $temp 'estado.json'
$log    = Join-Path $temp 'requests.jsonl'

# El modo auto se apaga con la clave de configuracion que documenta el CLI, pasada por
# --settings para no tocar la configuracion del usuario.
$sinAuto = Join-Path $temp 'sin-auto.json'
Set-Content -LiteralPath $sinAuto -Value '{ "disableAutoMode": "disable" }' -Encoding UTF8

Write-Host ""
Write-Host "== Arnes del modo auto ==" -ForegroundColor Cyan
Write-Host "  ejecutable medido : $exe"
Write-Host "  version           : $((& $exe --version 2>&1 | Select-Object -First 1))"
Write-Host "  carpeta temporal  : $temp"
Write-Host ""

$servidor = Start-Servidor $estado $log 'ok'
$baseUrlPrevio = $env:ANTHROPIC_BASE_URL
$env:ANTHROPIC_BASE_URL = $servidor.BaseUrl

# Los mismos flags que lanza -Unattended, menos el system prompt del contrato, que no cambia
# nada de lo que se mide aca.
$comunes = @(
    '-p',
    '--output-format', 'stream-json',
    '--verbose',
    '--json-schema', $script:Esquema,
    '--permission-mode', 'auto'
)

try {
    Push-Location -LiteralPath $temp

    # --- Sesion 1: con el modo auto disponible ----------------------------
    Write-Host "1. Una sesion con el modo auto disponible..." -ForegroundColor Yellow
    $conAuto = Invoke-Sesion $exe ($comunes + @('sesion con auto')) (Join-Path $temp 'stream-con-auto.txt')

    Add-Hallazgo "el 'init' dice en que modo quedo la sesion" `
        "permissionMode=auto" `
        "exit=$($conAuto.ExitCode) permissionMode=$($conAuto.Modo ?? '(sin init)')" `
        ($conAuto.ExitCode -eq 0 -and $conAuto.Modo -eq 'auto')

    # --- Sesion 2: con el modo auto apagado -------------------------------
    Write-Host "2. La misma sesion con el modo auto apagado..." -ForegroundColor Yellow
    $sinModo = Invoke-Sesion $exe ($comunes + @('--settings', $sinAuto, 'sesion sin auto')) (Join-Path $temp 'stream-sin-auto.txt')

    Add-Hallazgo "pedir 'auto' sin el modo disponible no falla" `
        'exit 0 y un resultado estructurado (por eso el runner no puede fiarse del exit code)' `
        "exit=$($sinModo.ExitCode) resultado=$($sinModo.Estructurado | ConvertTo-Json -Compress)" `
        ($sinModo.ExitCode -eq 0 -and $null -ne $sinModo.Estructurado)

    Add-Hallazgo "y el 'init' lo dice" `
        "permissionMode=default (Manual), no auto" `
        "permissionMode=$($sinModo.Modo ?? '(sin init)')" `
        ($sinModo.Modo -eq 'default')

} finally {
    Pop-Location
    $env:ANTHROPIC_BASE_URL = $baseUrlPrevio
    if ($servidor.Proceso -and -not $servidor.Proceso.HasExited) {
        $servidor.Proceso.Kill()
        $servidor.Proceso.WaitForExit(5000) | Out-Null
    }
}

# --- El informe -----------------------------------------------------------

Write-Host ""
Write-Host "== Lo que se midio ==" -ForegroundColor Cyan
$fallados = 0
foreach ($h in $script:Hallazgos) {
    if ($h.Bien) {
        Write-Host "  OK    $($h.Pregunta)" -ForegroundColor Green
    } else {
        $fallados++
        Write-Host "  CAMBIO $($h.Pregunta)" -ForegroundColor Red
        Write-Host "         esperado: $($h.Esperado)" -ForegroundColor DarkRed
    }
    Write-Host "         $($h.Obtenido)" -ForegroundColor DarkGray
}

Write-Host ""
if ($fallados -gt 0) {
    Write-Host "$fallados de $($script:Hallazgos.Count) respuestas cambiaron respecto de lo medido." -ForegroundColor Red
    Write-Host "El chequeo de modo de -Unattended se apoya en ellas: revisa el runner antes de confiar en el modo." -ForegroundColor Yellow
} else {
    Write-Host "Las $($script:Hallazgos.Count) respuestas siguen siendo las mismas." -ForegroundColor Green
}

if ($KeepTemp) {
    Write-Host ""
    Write-Host "Logs y streams capturados en: $temp" -ForegroundColor DarkGray
} else {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:EncodingPrevio) {
    try { [Console]::OutputEncoding = $script:EncodingPrevio } catch { }
}

exit $(if ($fallados -gt 0) { 1 } else { 0 })
