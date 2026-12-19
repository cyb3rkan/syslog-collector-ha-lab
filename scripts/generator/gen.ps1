# gen.ps1 - numarali UDP syslog mesaji ureticisi
# Mesaj bicimi: <134>SEQ=n TS=hh:mm:ss.fff  -> kayip, SEQ bosluklarindan hesaplanir.
#
# -KillAt N : N. mesajdan sonra Hyper-V VM'ini sert kapatir (Stop-VM -TurnOff).
#             Yonetici PowerShell gerektirir. Ayni SEQ'de tekrarlanabilir olcum icin.
# -Burst    : beklemeden, olabildigince hizli gonderir.
#
# Ornek: powershell -ExecutionPolicy Bypass -File .\gen.ps1 -Target 10.10.10.50 -Count 600
param(
    [string]$Target = "10.10.10.50",
    [int]$Port   = 514,
    [int]$Rate   = 10,
    [int]$Count  = 600,
    [int]$KillAt = 0,
    [switch]$Burst,
    [string]$KillVM = "col-A"
)
$udp = New-Object System.Net.Sockets.UdpClient
$udp.Connect($Target, $Port)
$delay = [int](1000 / $Rate)
Write-Host "Hedef: $Target : $Port  |  $Count mesaj, ~$Rate msj/sn"
if ($KillAt -gt 0) { Write-Host "Otomatik kapatma: $KillVM @ SEQ $KillAt" }
Write-Host "Baslangic: $((Get-Date).ToString('HH:mm:ss.fff'))"
for ($i = 1; $i -le $Count; $i++) {
    $ts    = (Get-Date).ToString("HH:mm:ss.fff")
    $bytes = [Text.Encoding]::ASCII.GetBytes("<134>SEQ=$i TS=$ts")
    $udp.Send($bytes, $bytes.Length) | Out-Null
    if ($KillAt -gt 0 -and $i -eq $KillAt) {
        Write-Host "  >>> SEQ $i : $KillVM TurnOff  $((Get-Date).ToString('HH:mm:ss.fff'))"
        Stop-VM -Name $KillVM -TurnOff -Force
    }
    if ($i % 100 -eq 0) { Write-Host "  $i gonderildi" }
    if (-not $Burst) { Start-Sleep -Milliseconds $delay }
}
$udp.Close()
Write-Host "Bitis: $((Get-Date).ToString('HH:mm:ss.fff'))"
