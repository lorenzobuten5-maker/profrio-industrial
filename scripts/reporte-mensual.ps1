<#
.SYNOPSIS
  Genera el reporte mensual estructurado (CSV + HTML imprimible) y actualiza el dataset maestro para Power BI.
.EXAMPLE
  .\scripts\reporte-mensual.ps1
  .\scripts\reporte-mensual.ps1 -Anio 2026 -Mes 12
  .\scripts\reporte-mensual.ps1 -MesAnterior
#>

param(
  [int]$Anio,
  [int]$Mes,
  [switch]$MesAnterior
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

$refDate = Get-Date
if ($MesAnterior) { $refDate = $refDate.AddMonths(-1) }
if (-not $Anio) { $Anio = $refDate.Year }
if (-not $Mes)  { $Mes  = $refDate.Month }

$Periodo = "{0:D4}-{1:D2}" -f $Anio, $Mes
$ReportesRoot = Join-Path $ProjectRoot 'reportes'
$OutDir = Join-Path $ReportesRoot $Periodo
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$ApiUri = "https://api.supabase.com/v1/projects/$ProjectRef/database/query"
$Headers = @{
  Authorization  = "Bearer $Token"
  'Content-Type' = 'application/json; charset=utf-8'
}

function Invoke-SupabaseSQL {
  param([string]$Sql)
  $body = [System.Text.Encoding]::UTF8.GetBytes((@{ query = $Sql } | ConvertTo-Json -Compress))
  $respBytes = Invoke-WebRequest -Uri $ApiUri -Method Post -Headers $Headers -Body $body -UseBasicParsing
  $jsonText = [System.Text.Encoding]::UTF8.GetString($respBytes.RawContentStream.ToArray())
  return ($jsonText | ConvertFrom-Json)
}

function Write-CsvUtf8Bom {
  param([object[]]$Data, [string]$Path)
  if (-not $Data -or $Data.Count -eq 0) {
    [System.IO.File]::WriteAllText($Path, "", [System.Text.UTF8Encoding]::new($true))
    return
  }
  $csvLines = $Data | ConvertTo-Csv -NoTypeInformation
  $content = ($csvLines -join "`r`n")
  [System.IO.File]::WriteAllText($Path, $content, [System.Text.UTF8Encoding]::new($true))
}

Write-Host "Generando reporte mensual para $Periodo..."

# 1. Resumen mensual por técnico y tipo
$resumen = Invoke-SupabaseSQL "SELECT * FROM public.generar_reporte_mensual($Anio, $Mes);"
$resumenCsv = Join-Path $OutDir "resumen_mensual_$Periodo.csv"
Write-CsvUtf8Bom -Data $resumen -Path $resumenCsv
Write-Host "Resumen mensual guardado: $resumenCsv ($($resumen.Count) filas)"

# 2. Detalle completo del mes
$detalleMes = Invoke-SupabaseSQL "SELECT * FROM public.exportar_detalle_powerbi($Anio, $Mes);"
$detalleCsv = Join-Path $OutDir "detalle_formularios_$Periodo.csv"
Write-CsvUtf8Bom -Data $detalleMes -Path $detalleCsv
Write-Host "Detalle del mes guardado: $detalleCsv ($($detalleMes.Count) registros)"

# 3. Dataset maestro completo para Power BI Desktop (todos los meses)
$detalleCompleto = Invoke-SupabaseSQL "SELECT * FROM public.exportar_detalle_powerbi(NULL, NULL);"
$powerBiCsv = Join-Path $ReportesRoot "powerbi_dataset_completo.csv"
Write-CsvUtf8Bom -Data $detalleCompleto -Path $powerBiCsv
Write-Host "Dataset Power BI actualizado: $powerBiCsv ($($detalleCompleto.Count) registros totales)"

# 4. Reporte visual HTML imprimible (Cryo-Blue)
$totalMes = $detalleMes.Count
$pendMes  = ($detalleMes | Where-Object { $_.estado -ieq 'pendiente' }).Count
$factMes  = ($detalleMes | Where-Object { $_.estado -ieq 'facturado' }).Count
$montoMes = ($detalleMes | Measure-Object -Property monto_total -Sum).Sum
if ($null -eq $montoMes) { $montoMes = 0 }

$filasResumenHtml = ($resumen | ForEach-Object {
  "<tr>
    <td><strong>$($_.tecnico)</strong><br><small style='color:#64748b'>$($_.tecnico_email)</small></td>
    <td>$($_.tipo)</td>
    <td style='text-align:center;font-weight:700'>$($_.total_formularios)</td>
    <td style='text-align:center;color:#d97706'>$($_.pendientes)</td>
    <td style='text-align:center;color:#059669'>$($_.facturados)</td>
    <td style='text-align:center'>$($_.primera_hora) - $($_.ultima_hora)</td>
    <td style='text-align:center'>$($_.hora_promedio)</td>
    <td style='text-align:right'>$ $('{0:N2}' -f [decimal]$_.monto_total)</td>
  </tr>"
}) -join "`n"

$porFranja = $detalleMes | Group-Object franja_horaria | ForEach-Object {
  "<tr><td>$($_.Name)</td><td style='text-align:center;font-weight:700'>$($_.Count)</td></tr>"
}
$filasFranjaHtml = $porFranja -join "`n"

$html = @"
<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="UTF-8">
  <title>Reporte Mensual ProFrio Industrial — $Periodo</title>
  <style>
    body { font-family: 'Segoe UI', Inter, Arial, sans-serif; background: #F0F7FF; color: #0F172A; margin: 0; padding: 24px; }
    .wrap { max-width: 1050px; margin: 0 auto; background: #fff; border-radius: 16px; padding: 28px; box-shadow: 0 10px 30px rgba(30,58,138,0.1); }
    .header { display: flex; justify-content: space-between; align-items: center; border-bottom: 2px solid #1E3A8A; padding-bottom: 14px; margin-bottom: 20px; }
    .header h1 { margin: 0; color: #1E3A8A; font-size: 22px; }
    .kpis { display: grid; grid-template-columns: repeat(4, 1fr); gap: 14px; margin-bottom: 24px; }
    .kpi { background: #F0F7FF; border: 1px solid #BFDBFE; border-radius: 12px; padding: 14px; text-align: center; }
    .kpi .num { font-size: 26px; font-weight: 800; color: #1E3A8A; }
    .kpi .lbl { font-size: 12px; color: #475569; margin-top: 4px; }
    h2 { color: #1E3A8A; font-size: 16px; margin-top: 24px; }
    table { width: 100%; border-collapse: collapse; margin-top: 8px; font-size: 13px; }
    th { background: #1E3A8A; color: #fff; padding: 9px 10px; text-align: left; }
    td { padding: 8px 10px; border-bottom: 1px solid #E2E8F0; }
    tr:nth-child(even) td { background: #F8FAFC; }
    @media print { body { background: #fff; padding: 0; } .wrap { box-shadow: none; } }
  </style>
</head>
<body>
  <div class="wrap">
    <div class="header">
      <div>
        <h1>ProFrio Industrial E.I.R.L. — Reporte Mensual</h1>
        <div style="color:#475569;font-size:13px;">Periodo: <strong>$Periodo</strong> | Generado: $(Get-Date -Format 'dd/MM/yyyy HH:mm')</div>
      </div>
      <button onclick="window.print()" style="background:#2563EB;color:#fff;border:none;padding:9px 16px;border-radius:8px;cursor:pointer;font-weight:600;">Imprimir / PDF</button>
    </div>
    <div class="kpis">
      <div class="kpi"><div class="num">$totalMes</div><div class="lbl">Total Formularios</div></div>
      <div class="kpi"><div class="num" style="color:#d97706">$pendMes</div><div class="lbl">Pendientes</div></div>
      <div class="kpi"><div class="num" style="color:#059669">$factMes</div><div class="lbl">Enviados / Facturados</div></div>
      <div class="kpi"><div class="num">$ $('{0:N2}' -f [decimal]$montoMes)</div><div class="lbl">Total Materiales</div></div>
    </div>
    <h2>Desglose por Técnico, Tipo y Horario</h2>
    <table>
      <thead>
        <tr>
          <th>Técnico</th><th>Tipo</th><th style="text-align:center">Total</th>
          <th style="text-align:center">Pendientes</th><th style="text-align:center">Facturados</th>
          <th style="text-align:center">Rango Horario</th><th style="text-align:center">Hora Promedio</th>
          <th style="text-align:right">Monto</th>
        </tr>
      </thead>
      <tbody>$filasResumenHtml</tbody>
    </table>
    <h2>Actividad por Franja Horaria</h2>
    <table style="max-width:420px;">
      <thead><tr><th>Franja Horaria</th><th style="text-align:center">Formularios</th></tr></thead>
      <tbody>$filasFranjaHtml</tbody>
    </table>
  </div>
</body>
</html>
"@

$htmlPath = Join-Path $OutDir "reporte_$Periodo.html"
[System.IO.File]::WriteAllText($htmlPath, $html, [System.Text.UTF8Encoding]::new($true))
Write-Host "Reporte visual HTML guardado: $htmlPath"
