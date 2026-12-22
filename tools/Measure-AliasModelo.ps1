#Requires -Version 7.0
<#
.SYNOPSIS
    Mide a que modelo resuelve claude.exe cada alias que le pasa el runner.

.DESCRIPTION
    Levanta la API falsa (tools\Start-FakeAnthropicApi.ps1), apunta el CLI ahi con
    ANTHROPIC_BASE_URL y corre la misma sesion headless que lanza -Unattended, una vez por
    familia: opus, sonnet y haiku.

    De ahi salen las respuestas de las que depende que el runner no fije versiones:

      1. si el CLI acepta el alias pelado y lo resuelve a un modelo de ESA familia;
      2. si el evento 'init' del stream dice la version exacta, que es la que el runner imprime,
         y si es la misma que viaja en la request;
      3. si el effort pedido llega a la request en las tres familias;
      4. si el modo de permisos 'auto' queda activo en las tres, porque sin el -Unattended
         frena la serie.

    El numero de version NO se compara contra nada: cambia con cada modelo nuevo, y que cambie
    solo es justamente lo que se busca. El informe lo muestra.

    No gasta cuota: ninguna request sale de la maquina. Se corre de nuevo cuando el CLI cambia de
    version -- que es cuando estas respuestas pueden dejar de ser ciertas.

    El login normal se deja como esta a proposito: ver el encabezado de Start-FakeAnthropicApi.ps1.

.PARAMETER ClaudeCommand
    Que ejecutable medir. Default: el 'claude' que este en el PATH.

.PARAMETER KeepTemp
    No borra la carpeta temporal con los logs y los streams capturados.

.EXAMPLE
    pwsh -File .\tools\Measure-AliasModelo.ps1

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
        Modelo       = if ($init) { "$($init.model)" } else { $null }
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

Write-Host ""
Write-Host "== Arnes de los alias de modelo ==" -ForegroundColor Cyan
Write-Host "  ejecutable medido : $exe"
Write-Host "  version           : $((& $exe --version 2>&1 | Select-Object -First 1))"
Write-Host "  carpeta temporal  : $temp"
Write-Host ""

$servidor = Start-Servidor $estado $log 'ok'
$baseUrlPrevio = $env:ANTHROPIC_BASE_URL
$env:ANTHROPIC_BASE_URL = $servidor.BaseUrl

# Las requests que salieron con la conversacion de la sesion. El CLI manda tambien otras, sin
# cuerpo o de tareas laterales: se reconocen porque no llevan el prompt.
function Get-RequestsDe([string]$prompt) {
    if (-not (Test-Path -LiteralPath $log)) { return @() }
    $encontradas = @()
    foreach ($linea in (Get-Content -LiteralPath $log -Encoding UTF8)) {
        $r = $linea | ConvertFrom-Json
        if (-not $r.body) { continue }
        $cuerpo = if ($r.body -is [string]) { $r.body } else { $r.body | ConvertTo-Json -Depth 50 -Compress }
        if ($cuerpo -notmatch [regex]::Escape($prompt)) { continue }
        $encontradas += ($cuerpo | ConvertFrom-Json)
    }
    return $encontradas
}

# Los mismos flags que lanza -Unattended, menos el system prompt del contrato, que no cambia
# nada de lo que se mide aca. 'low' a proposito: no es el default de ningun modelo, asi que si
# llega a la request es porque viajo.
$comunes = @(
    '-p',
    '--output-format', 'stream-json',
    '--verbose',
    '--json-schema', $script:Esquema,
    '--permission-mode', 'auto',
    '--effort', 'low'
)

try {
    Push-Location -LiteralPath $temp

    foreach ($alias in @('opus', 'sonnet', 'haiku')) {
        Write-Host "Una sesion con '--model $alias'..." -ForegroundColor Yellow
        $prompt = "medicion-del-alias-$alias"
        $sesion = Invoke-Sesion $exe (@('--model', $alias) + $comunes + @($prompt)) (Join-Path $temp "stream-$alias.txt")

        Add-Hallazgo "'$alias' resuelve a un modelo de esa familia, y el 'init' dice cual" `
            "exit 0 y model=claude-$alias-<version>" `
            "exit=$($sesion.ExitCode) model=$($sesion.Modelo ?? '(sin init)')" `
            ($sesion.ExitCode -eq 0 -and $sesion.Modelo -match "^claude-$alias-\d")

        $requests = @(Get-RequestsDe $prompt)
        $modelos  = @($requests | ForEach-Object { $_.model } | Select-Object -Unique)
        $efforts  = @($requests | ForEach-Object { $_.output_config.effort } | Select-Object -Unique)

        Add-Hallazgo "'$alias': la request lleva ese mismo modelo y el effort pedido" `
            "model=$($sesion.Modelo) effort=low" `
            "model=$($modelos -join ',') effort=$($efforts -join ',')" `
            ($modelos.Count -eq 1 -and $modelos[0] -eq $sesion.Modelo -and $efforts.Count -eq 1 -and $efforts[0] -eq 'low')

        Add-Hallazgo "'$alias' admite el modo de permisos 'auto'" `
            'permissionMode=auto' `
            "permissionMode=$($sesion.Modo ?? '(sin init)')" `
            ($sesion.Modo -eq 'auto')
    }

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
    Write-Host "El runner pasa el alias sin version porque se apoya en ellas: revisalo antes de confiar en el modelo de una corrida." -ForegroundColor Yellow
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
