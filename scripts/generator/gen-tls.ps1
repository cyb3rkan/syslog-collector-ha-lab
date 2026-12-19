# gen-tls.ps1 - numarali TLS syslog mesaji ureticisi (6514/tcp)
# Her baglantida sunucu sertifikasinin sahibini yazar; failover aninda
# CN=col-a -> CN=col-b gecisi canli gorulur.
#
# UYARI: Dogrulama geri cagrisi her sertifikayi kabul ediyor. Bu bir olcum araci
# kisitidir (PowerShell 5.1 / .NET Framework ile ozel CA'yi guven deposuna
# eklemek zahmetli). Sertifika kimligi openssl s_client ile ayrica dogrulandi.
# Uretimde bu yaklasim KABUL EDILEMEZ.
param(
    [string]$Target = "10.10.10.50",
    [int]$Port  = 6514,
    [int]$Rate  = 10,
    [int]$Count = 600,
    [ValidateSet("naive","retry")]
    [string]$Mode = "naive"
)

$validate = { param($snd, $cert, $chain, $errors) return $true }

function Connect-TlsSyslog {
    param($T, $P)
    $t = New-Object System.Net.Sockets.TcpClient
    $t.SendTimeout = 2000
    $t.Connect($T, $P)
    $t.NoDelay = $true
    $s = New-Object System.Net.Security.SslStream(
        $t.GetStream(), $false,
        [System.Net.Security.RemoteCertificateValidationCallback]$validate)
    $s.AuthenticateAsClient($T, $null,
        [System.Security.Authentication.SslProtocols]::Tls12, $false)
    $subj = $s.RemoteCertificate.Subject
    Write-Host "  [TLS] $((Get-Date).ToString('HH:mm:ss.fff'))  sertifika: $subj"
    return ,@($t, $s)
}

$tcp = $null; $ssl = $null
$dropped = 0; $resent = 0; $reconnects = 0; $writeErrors = 0
$delay = [int](1000 / $Rate)

Write-Host "Hedef: $Target : $Port (TLS)  |  Mod: $Mode  |  $Count mesaj"
Write-Host "Baslangic: $((Get-Date).ToString('HH:mm:ss.fff'))"

for ($i = 1; $i -le $Count; $i++) {
    $ts    = (Get-Date).ToString("HH:mm:ss.fff")
    $bytes = [Text.Encoding]::ASCII.GetBytes("<134>SEQ=$i TS=$ts`n")

    $sent = $false; $attempt = 0
    while (-not $sent) {
        $attempt++
        try {
            if ($null -eq $tcp -or -not $tcp.Connected) {
                $pair = Connect-TlsSyslog $Target $Port
                $tcp = $pair[0]; $ssl = $pair[1]
                $reconnects++
            }
            $ssl.Write($bytes, 0, $bytes.Length)
            $ssl.Flush()
            $sent = $true
            if ($attempt -gt 1) { $resent++ }
        }
        catch {
            $writeErrors++
            if ($writeErrors -le 3) {
                Write-Host "  HATA ($i): $($_.Exception.GetBaseException().Message)"
            }
            if ($ssl) { try { $ssl.Dispose() } catch {} }
            if ($tcp) { try { $tcp.Close() } catch {} }
            $tcp = $null; $ssl = $null
            if ($Mode -eq "naive") { $dropped++; break }
            if ($attempt -ge 40)   { $dropped++; break }
            Start-Sleep -Milliseconds 200
        }
    }

    if ($i % 100 -eq 0) { Write-Host "  $i gonderildi" }
    Start-Sleep -Milliseconds $delay
}

if ($ssl) { try { $ssl.Dispose() } catch {} }
if ($tcp) { try { $tcp.Close() } catch {} }

Write-Host "Bitis: $((Get-Date).ToString('HH:mm:ss.fff'))"
Write-Host "--- Istemci istatistikleri ---"
Write-Host "  Yazma hatasi    : $writeErrors"
Write-Host "  Yeniden baglanti: $reconnects"
Write-Host "  Tekrar gonderim : $resent"
Write-Host "  Vazgecilen      : $dropped"
