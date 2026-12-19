# gen-varied.ps1 - cesitli icerikli yuk (4 farkli mesaj kalibi, rastgele IP/kullanici/port)
# labmetrics siniflandirma testi icin "saldiri benzeri" profil.
# Adresler dokumantasyon araliklarindan (RFC 5737) ve ornek ic agdan secildi.
param(
    [string]$Target = "10.10.10.50",
    [int]$Port  = 514,
    [int]$Count = 20000,
    [switch]$Burst,
    [int]$Rate = 10
)

$acts  = @("blocked","allowed","denied","dropped","reset","timeout")
$users = @("admin","user01","svc_backup","guest","operator","root","test01")
$prots = @("TCP","UDP","ICMP")
$rnd   = New-Object System.Random

$udp = New-Object System.Net.Sockets.UdpClient
$udp.Connect($Target, $Port)
$delay = [int](1000 / $Rate)

Write-Host "Hedef: $Target : $Port  |  $Count mesaj  |  cesitli icerik"
Write-Host "Baslangic: $((Get-Date).ToString('HH:mm:ss.fff'))"

for ($i = 1; $i -le $Count; $i++) {
    $ts   = (Get-Date).ToString("HH:mm:ss.fff")
    $sip  = "203.0.113." + $rnd.Next(1,254)
    $dip  = "10.20.30."  + $rnd.Next(1,254)
    $act  = $acts[$rnd.Next(0,$acts.Length)]
    $usr  = $users[$rnd.Next(0,$users.Length)]
    $prt  = $prots[$rnd.Next(0,$prots.Length)]
    $port = $rnd.Next(1,65535)

    switch ($rnd.Next(0,4)) {
        0 { $body = "filterlog: $act $prt $sip -> $dip port $port" }
        1 { $body = "sshd: Failed password for $usr from $sip port $port" }
        2 { $body = "auth: user $usr session $act from $sip" }
        3 { $body = "ids: signature match $act src $sip dst $dip proto $prt" }
    }

    $bytes = [Text.Encoding]::ASCII.GetBytes("<134>SEQ=$i TS=$ts $body")
    $udp.Send($bytes, $bytes.Length) | Out-Null
    if ($i % 2000 -eq 0) { Write-Host "  $i gonderildi" }
    if (-not $Burst) { Start-Sleep -Milliseconds $delay }
}

$udp.Close()
Write-Host "Bitis: $((Get-Date).ToString('HH:mm:ss.fff'))"
