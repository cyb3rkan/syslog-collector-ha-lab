# gen-scan.ps1 - tarama profili: tek mesaj sablonu, binlerce rastgele kaynak IP
# labmetrics v1'in bu yuku yanlislikla "ariza" saydigi olculdu; v2 bunun icin yazildi.
param(
    [string]$Target = "10.10.10.50",
    [int]$Port  = 514,
    [int]$Count = 20000,
    [switch]$Burst,
    [int]$Rate  = 10
)

$rnd = New-Object System.Random
$udp = New-Object System.Net.Sockets.UdpClient
$udp.Connect($Target, $Port)
$delay = [int](1000 / $Rate)

Write-Host "Hedef: $Target : $Port  |  $Count mesaj  |  tek sablon, cok kaynak IP"
Write-Host "Baslangic: $((Get-Date).ToString('HH:mm:ss.fff'))"

for ($i = 1; $i -le $Count; $i++) {
    $ts  = (Get-Date).ToString("HH:mm:ss.fff")
    $sip = "{0}.{1}.{2}.{3}" -f $rnd.Next(1,223), $rnd.Next(0,255), $rnd.Next(0,255), $rnd.Next(1,254)
    $body = "filterlog: match block in TCP $sip -> 10.20.30.40 port 443"
    $bytes = [Text.Encoding]::ASCII.GetBytes("<134>SEQ=$i TS=$ts $body")
    $udp.Send($bytes, $bytes.Length) | Out-Null
    if ($i % 2000 -eq 0) { Write-Host "  $i gonderildi" }
    if (-not $Burst) { Start-Sleep -Milliseconds $delay }
}

$udp.Close()
Write-Host "Bitis: $((Get-Date).ToString('HH:mm:ss.fff'))"
