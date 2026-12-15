<#
.SYNOPSIS
  Registra la tarea programada en Windows para ejecutar backup-db.ps1 todos los días.
#>

param(
  [string]$Hora = '23:00'
)

$TaskName = 'ProFrio_Backup_Diario'
$ScriptPath = Join-Path $PSScriptRoot 'backup-db.ps1'

if (-not (Test-Path $ScriptPath)) {
  throw "No se encontró $ScriptPath"
}

$Action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`""
$Trigger = New-ScheduledTaskTrigger -Daily -At $Hora
$Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Settings $Settings -Description 'Copia de seguridad diaria local de Supabase para ProFrio Industrial' -Force | Out-Null

Write-Host "Tarea programada '$TaskName' registrada correctamente para ejecutarse todos los días a las $Hora."
Write-Host "Si la PC estaba apagada a esa hora, se ejecutará automáticamente al encenderse."
