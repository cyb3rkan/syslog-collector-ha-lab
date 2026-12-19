# gen-tcp.ps1 - numarali TCP syslog mesaji ureticisi (514/tcp, satir sonu ile cerceveleme)
# -Mode naive : yazma hatasinda mesaji atar, sonrakine gecer
# -Mode retry : yeniden baglanip ayni mesaji tekrar gonderir (~8 sn sonra pes eder)
#
# Not: TCP'de Write'in basarili donmesi teslim anlamina gelmez; yalnizca isletim
# sisteminin gonderim tamponuna kopyalandigini soyler. Olcumde bu fark goruldu.
param(
    [string]$Target = "10.10.10.50",
    [int]$Port  = 514,
    [int]$Rate  = 10,
    [int]$Count = 600,
    [ValidateSet("naive","retry")]
    [string]$Mode = "naive"
)

function Connect-Syslog {
    param($T, $P)
    $c = New-Object System.Net.Sockets.TcpClient
    $c.SendTimeout = 2000
    $c.Connect($T, $P)
    $c.NoDelay = $true
    return $c
}

$client = $null; $stream = $null
$dropped = 0; $resent = 0; $reconnects = 0; $writeErrors = 0
$delay = [int](1000 / $Rate)

Write-Host "Hedef: $Target : $Port (TCP)  |  Mod: $Mode  |  $Count mesaj"
Write-Host "Baslangic: $((Get-Date).ToString('HH:mm:ss.fff'))"

for ($i = 1; $i -le $Count; $i++) {
    $ts    = (Get-Date).ToString("HH:mm:ss.fff")
    $bytes = [Text.Encoding]::ASCII.GetBytes("<134>SEQ=$i TS=$ts`n")

    $sent = $false; $attempt = 0
    while (-not $sent) {
        $attempt++
        try {
            if ($null -eq $client -or -not $client.Connected) {
                $client = Connect-Syslog $Target $Port
                $stream = $client.GetStream()
                $reconnects++
            }
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
            $sent = $true
            if ($attempt -gt 1) { $resent++ }
        }
        catch {
            $writeErrors++
            if ($client) { try { $client.Close() } catch {} }
            $client = $null
            if ($Mode -eq "naive") { $dropped++; break }
            if ($attempt -ge 40)   { $dropped++; break }   # ~8 sn sonra pes et
            Start-Sleep -Milliseconds 200
        }
    }

    if ($i % 100 -eq 0) { Write-Host "  $i gonderildi" }
    Start-Sleep -Milliseconds $delay
}

if ($client) { try { $client.Close() } catch {} }

Write-Host "Bitis: $((Get-Date).ToString('HH:mm:ss.fff'))"
Write-Host "--- Istemci istatistikleri ---"
Write-Host "  Yazma hatasi    : $writeErrors"
Write-Host "  Yeniden baglanti: $reconnects"
Write-Host "  Tekrar gonderim : $resent"
Write-Host "  Vazgecilen      : $dropped"
