# Ölçüm sonuçları

Tüm sayılar lab koşularından alınmıştır; ayrıntı ve yöntem `docs/` altındaki raporlarda. Generator ~9 msj/sn hızla koşu başına 600 numaralı mesaj gönderir (aksi belirtilmedikçe). Kayıp = alınan dosyalardaki SEQ boşlukları, kesinti = `tcpdump -tttt proto 112` ile VRRP advert'leri.

## 1. Temel senaryolar (VRRPv2, `advert_int 1`)

| Koşu | Senaryo | Kayıp | VRRP kesintisi | Toplam kesinti | VIP taşındı |
|---|---|---|---|---|---|
| A1 | Planlı kapatma | 5 (%0.8) | 0.610 sn | 0.66 sn | Evet |
| A2 | Ani çökme (`sysrq`) | 38 (%6.3) | 3.610 sn | ~4.2 sn | Evet |
| B | rsyslog öldü, `track_script` yok | 324 (%54) | — | 35.9 sn | **Hayır** |
| C | rsyslog öldü, `track_script` var (`interval 2`) | 49 (%8.2) | ~3 sn | ~5.5 sn | Evet |

- A1 iki kez tekrarlandı: 5 kayıp, 0.657 sn ve 0.678 sn.
- Teorik değerler: A1 (256−100)/256 = 0.609 sn, A2 3×1 + 0.609 = 3.609 sn.
- Baseline (VIP devre dışı, node'a doğrudan): col-A 300/300, col-B 20/20, boşluk yok.

## 2. Failover ayarı (servis arızası senaryosu)

| Yapılandırma | VRRP devri | Kesinti | Kayıp |
|---|---|---|---|
| VRRPv2, `interval 2`, `advert_int 1` | 3.610 sn | 5.5–6.7 sn | 49–59 |
| VRRPv2, `interval 1`, `advert_int 1` | 3.610 sn | 4.6–5.2 sn | 40–45 |
| **VRRPv3, `interval 1`, `advert_int 0.5`** | **1.805 sn** | **2.8–3.4 sn** | **24–29** |

Teorik: `advert_int 0.5` → 3×0.5 + (156×0.5)/256 = 1.805 sn.

## 3. Transport karşılaştırması

Yapılandırma: VRRPv3, `advert_int 0.5`, `interval 1`, `fall 2`, `sync="on"`. Senaryo: servis arızası.

| | UDP | TCP | TLS |
|---|---|---|---|
| Kayıp | 25 | 3 | 3 |
| Kesinti | 2.907 sn | 3.543 sn | 3.061 sn |
| Koşu süresi | 66.6 sn | 69.7 sn | 69.2 sn |
| Baseline'a göre uzama | ~0 | +2.8 sn | +2.7 sn |
| İstemcinin bildirdiği kayıp | — | 2 | 2 |

Baseline (failover'sız): üçü de 600/600.

Önceki yapılandırmada (VRRPv2, `interval 2`) adil karşılaştırma: UDP 59 kayıp / 6.686 sn, TCP 4 kayıp / 6.649 sn; TCP koşusu 5.7 sn daha uzun sürdü. Her iki ayarda da TCP kaybı **gecikmeye** çeviriyor (gönderen bloke oluyor), mesajları kurtarmıyor.

### TCP'nin hata bildirimi

| Arıza | Gerçek kayıp | İstemcinin bildirdiği |
|---|---|---|
| Servis arızası (node ayakta) | 3 | 2 |
| Ani çökme, `naive` mod | 69 | **1** |

## 4. Disk buffer / fsync

Failover yok; generator doğrudan col-A'ya gönderdi (~61 msj/sn), col-A `Stop-VM -TurnOff` ile sert kapatıldı. Ölçülen: alınıp diske yazılamayan mesaj.

| Koşu | `sync` kapalı | `sync="on"` |
|---|---|---|
| 1 | 483 mesaj / 8.014 sn | 0 |
| 2 | 236 mesaj / 4.198 sn | 0 |
| 3 | 203 mesaj / 3.529 sn | 0 |
| Ortalama | 307 mesaj / 5.25 sn | 0 |

Maliyet: 20.000 mesajlık burst'te dosyanın tamamlanması `sync` kapalı 1.035 sn, açık 1.016 sn (ölçüm çözünürlüğü 50 ms). Fark ölçülemedi.

## 5. Otomatik iyileştirme (labwatch)

Yapılandırma: VRRPv3, `advert_int 0.5`, `interval 1`, `sync="on"`.

| | İyileştirme kapalı | İyileştirme açık |
|---|---|---|
| Failover kaybı | 27 | 26 |
| Failback kaybı | — | 0 (col-B son SEQ 421, col-A ilk SEQ 422) |
| Yedeksiz kalınan süre | elle onarıma kadar | ~21 sn |

## 6. Gerçek kaynak (OPNsense)

Hedef VIP, col-A sert kapatıldı: kesinti ~3.8 sn (VRRPv2, `advert_int 1`). Firewall tarafında ayar değişmedi; VIP'in MAC değişimi cihazın kendi logunda görüldü.

## 7. labmetrics (deneysel)

| Yük | Sonuç | Değerlendirme |
|---|---|---|
| Temel çizgi | medyan 550 msj/dk | — |
| `gen.ps1 -Burst 20000` | ORTA (arıza benzeri) | Doğru |
| `gen-varied.ps1` | KRİTİK, en sık şablon %3 | Doğru |
| `gen-scan.ps1` (v1) | ORTA | Yanlış |
| `gen-scan.ps1` (v2) | — | Doğrulanmadı |
