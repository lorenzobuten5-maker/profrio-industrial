<#
.SYNOPSIS
  Copia de seguridad diaria local de la base de datos ProFrio Industrial (Supabase).
.DESCRIPTION
  Exporta todas las tablas (profiles, presencia, formularios_intervencion, formularios_materiales)
  y el snapshot del esquema (funciones, políticas RLS, índices, columnas) a backups/YYYY-MM-DD_HHmmss/.
  Rota automáticamente copias con más de 30 días de antigüedad.
#>

param(
  [int]$RetentionDays = 30
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$EnvFile = Join-Path $ProjectRoot '.env.local'

# Cargar variables desde .env.local si existen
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

if (-not $Token) {
  throw "Falta SUPABASE_ACCESS_TOKEN en .env.local o variable de entorno."
}
if (-not $ProjectRef) {
  $ProjectRef = 'tiokuyziwnwbqysztpzb'
}

$ApiUri = "https://api.supabase.com/v1/projects/$ProjectRef/database/query"
$Headers = @{
  Authorization  = "Bearer $Token"
  'Content-Type' = 'application/json; charset=utf-8'
}

function Invoke-SupabaseSQL {
  param([string]$Sql)
  $body = [System.Text.Encoding]::UTF8.GetBytes((@{ query = $Sql } | ConvertTo-Json -Compress))
  return Invoke-RestMethod -Uri $ApiUri -Method Post -Headers $Headers -Body $body
}

$Stamp = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$BackupsRoot = Join-Path $ProjectRoot 'backups'
$TargetDir = Join-Path $BackupsRoot $Stamp
$LogFile = Join-Path $BackupsRoot 'backup.log'

New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null

function Write-BackupLog {
  param([string]$Msg)
  $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Msg"
  Add-Content -Path $LogFile -Value $line -Encoding UTF8
  Write-Host $line
}

Write-BackupLog "Iniciando backup diario en $TargetDir..."

try {
  # 1. Resumen previo usando la función RPC en DB
  $summary = Invoke-SupabaseSQL "SELECT * FROM public.obtener_resumen_backup();"

  # 2. Exportar cada tabla por lotes para evitar límites de tamaño (por fotos/firmas base64)
  $tables = @(
    @{ name = 'profiles'; order = 'id' },
    @{ name = 'presencia'; order = 'id' },
    @{ name = 'formularios_intervencion'; order = 'created_at, id' },
    @{ name = 'formularios_materiales'; order = 'created_at, id' }
  )

  $counts = @{}
  foreach ($t in $tables) {
    $tName = $t.name
    $tOrder = $t.order
    $allRows = [System.Collections.Generic.List[object]]::new()
    $offset = 0
    $batchSize = 100

    while ($true) {
      $batch = Invoke-SupabaseSQL "SELECT * FROM public.$tName ORDER BY $tOrder LIMIT $batchSize OFFSET $offset;"
      if ($null -eq $batch -or $batch.Count -eq 0) { break }
      foreach ($r in $batch) { $allRows.Add($r) }
      if ($batch.Count -lt $batchSize) { break }
      $offset += $batchSize
    }

    $outPath = Join-Path $TargetDir "$tName.json"
    $allRows | ConvertTo-Json -Depth 10 | Set-Content -Path $outPath -Encoding UTF8
    $counts[$tName] = $allRows.Count
    Write-BackupLog "Exportada tabla ${tName}: $($allRows.Count) registros."
  }

  # 3. Exportar snapshot del esquema (columnas, funciones, políticas RLS, índices)
  $schemaSnapshot = @{
    columns   = Invoke-SupabaseSQL "SELECT table_name, column_name, data_type, column_default, is_nullable FROM information_schema.columns WHERE table_schema = 'public' ORDER BY table_name, ordinal_position;"
    functions = Invoke-SupabaseSQL "SELECT p.proname AS name, pg_get_functiondef(p.oid) AS definition FROM pg_proc p JOIN pg_namespace n ON p.pronamespace = n.oid WHERE n.nspname = 'public' ORDER BY p.proname;"
    policies  = Invoke-SupabaseSQL "SELECT tablename, policyname, cmd, qual, with_check FROM pg_policies WHERE schemaname = 'public' ORDER BY tablename, policyname;"
    indexes   = Invoke-SupabaseSQL "SELECT tablename, indexname, indexdef FROM pg_indexes WHERE schemaname = 'public' ORDER BY tablename, indexname;"
  }
  $schemaSnapshot | ConvertTo-Json -Depth 10 | Set-Content -Path (Join-Path $TargetDir 'schema-snapshot.json') -Encoding UTF8

  # 4. Guardar manifiesto de verificación
  $manifest = @{
    timestamp   = (Get-Date).ToString('o')
    project_ref = $ProjectRef
    db_summary  = $summary
    exported    = $counts
    status      = 'OK'
  }
  $manifest | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $TargetDir 'manifest.json') -Encoding UTF8

  # 5. Rotación automática: eliminar backups con más de $RetentionDays días
  $cutoff = (Get-Date).AddDays(-$RetentionDays)
  Get-ChildItem -Path $BackupsRoot -Directory | Where-Object { $_.LastWriteTime -lt $cutoff } | ForEach-Object {
    Remove-Item -Path $_.FullName -Recurse -Force
    Write-BackupLog "Backup antiguo eliminado por rotación: $($_.Name)"
  }

  Write-BackupLog "Backup completado con éxito."
} catch {
  Write-BackupLog "ERROR en backup: $($_.Exception.Message)"
  throw
}
