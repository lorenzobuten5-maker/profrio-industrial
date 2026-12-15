<#
.SYNOPSIS
  Registra la tarea programada mensual en Windows para generar el reporte del mes cerrado y actualizar Power BI.
#>

$TaskName = 'ProFrio_Reporte_Mensual'
$ScriptPath = Join-Path $PSScriptRoot 'reporte-mensual.ps1'

if (-not (Test-Path $ScriptPath)) {
  throw "No se encontró $ScriptPath"
}

$Action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`" -MesAnterior"
$Trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Monday -At '08:00'
$Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

# Usar schtasks para programación mensual exacta (día 1 de cada mes a las 08:00)
schtasks /Create /TN $TaskName /TR "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`" -MesAnterior" /SC MONTHLY /D 1 /ST 08:00 /F | Out-Null

Write-Host "Tarea programada mensual '$TaskName' registrada para el día 1 de cada mes a las 08:00 AM."
