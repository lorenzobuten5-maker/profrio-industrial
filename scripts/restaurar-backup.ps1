<#
.SYNOPSIS
  Restaura un formulario borrado (o toda una tabla) desde una copia de seguridad local hacia Supabase.
.EXAMPLE
  # Restaurar el formulario de intervención #450 desde el backup más reciente:
  .\scripts\restaurar-backup.ps1 -Tipo intervencion -Numero 450

  # Restaurar un formulario de materiales por ID:
  .\scripts\restaurar-backup.ps1 -Tipo materiales -Id "uuid-aqui"

  # Restaurar todos los formularios faltantes (sin sobrescribir los existentes):
  .\scripts\restaurar-backup.ps1 -Tipo intervencion -Todo
#>

param(
  [Parameter(Mandatory = $true)]
  [ValidateSet('intervencion', 'materiales')]
  [string]$Tipo,

  [int]$Numero,
  [string]$Id,
  [switch]$Todo,
  [switch]$Sobrescribir,
  [string]$BackupFolder
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$EnvFile = Join-Path $ProjectRoot '.env.local'

$Token = $env:SUPABASE_ACCESS_TOKEN
$ProjectRef = $env:SUPABASE_PROJECT_REF
if (Test-Path $EnvFile) {
  Get-Content $EnvFile | ForEach-Object {
    if ($_ -match '^\s*([^#=]+?)\s*=\s*(.+?)\s*$') {
      $k = $Matches[1]; $v = $Matches[2]
      if ($k -eq 'SUPABASE_ACCESS_TOKEN' -and -not $Token) { $Token = $v }
      if ($k -eq 'SUPABASE_PROJECT_REF' -and -not $ProjectRef) { $ProjectRef = $v }
    }
  }
}
if (-not $Token) { throw "Falta SUPABASE_ACCESS_TOKEN en .env.local" }
if (-not $ProjectRef) { $ProjectRef = 'tiokuyziwnwbqysztpzb' }

$BackupsRoot = Join-Path $ProjectRoot 'backups'
if (-not $BackupFolder) {
  $latest = Get-ChildItem -Path $BackupsRoot -Directory | Sort-Object Name -Descending | Select-Object -First 1
  if (-not $latest) { throw "No hay copias de seguridad en $BackupsRoot" }
  $BackupFolder = $latest.FullName
}

$Tabla = if ($Tipo -eq 'intervencion') { 'formularios_intervencion' } else { 'formularios_materiales' }
$JsonPath = Join-Path $BackupFolder "$Tabla.json"
if (-not (Test-Path $JsonPath)) { throw "No existe $JsonPath" }

Write-Host "Leyendo respaldo: $JsonPath"
$rows = Get-Content $JsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($rows -isnot [System.Array]) { $rows = @($rows) }

$targets = @()
if ($Todo) {
  $targets = $rows
} elseif ($Numero) {
  $targets = $rows | Where-Object { [int]$_.numero -eq $Numero }
} elseif ($Id) {
  $targets = $rows | Where-Object { $_.id -eq $Id }
} else {
  throw "Debes indicar -Numero <n>, -Id <uuid> o -Todo."
}

if (-not $targets -or $targets.Count -eq 0) {
  throw "No se encontró ningún registro coincidente en el respaldo."
}

$ApiUri = "https://api.supabase.com/v1/projects/$ProjectRef/database/query"
$Headers = @{
  Authorization  = "Bearer $Token"
  'Content-Type' = 'application/json; charset=utf-8'
}

# Obtener columnas y tipos reales para construir un INSERT seguro vía jsonb_populate_record
$colsBody = [System.Text.Encoding]::UTF8.GetBytes((@{
  query = "SELECT column_name FROM information_schema.columns WHERE table_schema = 'public' AND table_name = '$Tabla' ORDER BY ordinal_position;"
} | ConvertTo-Json -Compress))
$colsRes = Invoke-RestMethod -Uri $ApiUri -Method Post -Headers $Headers -Body $colsBody
$colNames = ($colsRes | ForEach-Object { $_.column_name })
$colListSql = ($colNames | ForEach-Object { "`"$_`"" }) -join ', '
$updateSetSql = ($colNames | Where-Object { $_ -ne 'id' } | ForEach-Object { "`"$_`" = EXCLUDED.`"$_`"" }) -join ', '
$conflictClause = if ($Sobrescribir) { "ON CONFLICT (id) DO UPDATE SET $updateSetSql" } else { "ON CONFLICT (id) DO NOTHING" }

$restored = 0
foreach ($row in $targets) {
  $rowJson = ($row | ConvertTo-Json -Depth 10 -Compress)
  # Escapar comillas simples para SQL literal
  $rowJsonEscaped = $rowJson.Replace("'", "''")

  $sql = @"
INSERT INTO public.$Tabla ($colListSql)
SELECT $colListSql
FROM jsonb_populate_record(NULL::public.$Tabla, '$rowJsonEscaped'::jsonb)
$conflictClause
RETURNING id, numero;
"@
  $body = [System.Text.Encoding]::UTF8.GetBytes((@{ query = $sql } | ConvertTo-Json -Compress))
  $res = Invoke-RestMethod -Uri $ApiUri -Method Post -Headers $Headers -Body $body
  if ($res -and $res.Count -gt 0) {
    $restored++
    Write-Host "Restaurado #$($row.numero) (ID: $($row.id))"
  } else {
    Write-Host "Omitido #$($row.numero) (ya existe en la base de datos)"
  }
}

Write-Host "Proceso finalizado. Registros restaurados: $restored / $($targets.Count)."
