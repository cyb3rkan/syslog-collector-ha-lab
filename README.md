# syslog-collector-ha-lab

Firewall/switch loglarını toplayan syslog collector katmanında **tek hata noktasını (SPOF) kaldıran** Keepalived/VRRP tabanlı bir HA lab'ı ve bu yapının arıza anında **ne kadar log kaybettiğinin ölçümü**.

Hyper-V üzerinde kurulan iki Ubuntu collector (rsyslog) tek bir sanal IP'nin (VIP) arkasında çalışır. Log kaynakları yalnızca VIP'i tanır; aktif collector ölürse VIP diğerine geçer. Lab'ın amacı "çalışıyor" demek değil, her arıza tipinde kaç mesajın kaybolduğunu numaralı bir log üreticiyle saymak.

## Problem

Ağ cihazları syslog'u genellikle **tek bir hedefe** gönderir. O hedef (collector) düşerse loglar sessizce kaybolur; UDP'de hata bile oluşmaz. Collector katmanı SIEM'e giden tüm ağ loglarının geçtiği tek noktadır.

İki soru ölçüldü:

1. Node çöktüğünde ve yalnızca collector servisi çöktüğünde ne kadar log kaybolur?
2. Bu kayıp transport seçimi, disk yazma ayarı ve failover ayarıyla ne kadar azaltılabilir?

## Mimari

```
                        ┌──────────────────────────────────────────────┐
  fw-01 (OPNsense)      │  LabInternal 10.10.10.0/24 (Hyper-V Internal)│
  10.10.10.60  ─┐       │                                              │
                │       │        VIP 10.10.10.50 (VRRP vrid 51)        │
  gen.ps1       ├──────►│        ┌──────────────┴──────────────┐       │
  (Windows host)│ UDP/TCP 514    │                             │       │
                │ TLS 6514  ┌────┴─────┐  VRRP advert   ┌──────┴───┐   │
                ┘       │   │  col-A   │◄──────────────►│  col-B   │   │
                        │   │ .20      │  224.0.0.18    │ .21      │   │
                        │   │ MASTER   │                │ BACKUP   │   │
                        │   │ prio 150 │                │ prio 100 │   │
                        │   └──────────┘                └──────────┘   │
                        │   rsyslog + keepalived + labwatch (her iki node)
                        └──────────────────────────────────────────────┘

  track_script chk_syslog: UDP 514 / TCP 514 / TLS 6514 dinlenmiyorsa
  priority 150 − 60 = 90 < 100  →  VIP col-B'ye geçer
```

- **Keepalived 2.2.8**: VRRPv3, `advert_int 0.5`, preemption açık.
- **track_script**: servis durumuna değil **porta** bakar (`ss`). `interval 1`, `fall 2`, `rise 2`, `weight -60`.
- **rsyslog 8.2312.0**: UDP/TCP 514 ve TLS 6514 girişleri ayrı bir ruleset'e bağlı, ham mesaj + varış zamanı + gönderen IP ile yazılır, `sync="on"`.
- **labwatch**: 30 sn'de bir çalışan onarım scripti. Restart'ın çözebileceği arızada servisi kaldırır, çözemeyeceği arızada (disk dolu, bozuk config, yanlış dosya sahibi, AppArmor, sertifika) müdahaleyi engeller ve KRİTİK alarm üretir.

## Sonuçlar

### Arıza senaryoları (Faz 1 — VRRPv2, `advert_int 1`)

| | A1 planlı kapatma | A2 ani çökme | B servis öldü, track_script **yok** | C servis öldü, track_script **var** |
|---|---|---|---|---|
| Kayıp (600 mesajdan) | **5** | **38** | **324** (%54) | **49** |
| VRRP kesintisi | 0.610 sn | 3.610 sn | — | ~3 sn |
| Toplam kesinti | 0.66 sn | ~4.2 sn | **35.9 sn** | ~5.5 sn |
| VIP taşındı mı | Evet | Evet | **Hayır** | Evet |

**En önemli bulgu Koşu B:** node sağlıklı, VRRP akıyor, VIP yerinde, ama collector servisi ölü. Keepalived bunu görmez; 35.9 saniye boyunca gelen her log alarm üretmeden kayboldu. Node seviyesinde HA tek başına yetmiyor; servisi port seviyesinde izleyen `track_script` kaybı 324'ten 49'a indirdi.

Ölçülen VRRP süreleri teorik değerlerle milisaniye seviyesinde uyuştu (planlı: (256−100)/256 = 0.609 sn, çökme: 3×1 + 0.609 = 3.609 sn).

### Transport: kayıp mı, gecikme mi?

VRRPv3, `advert_int 0.5`, `interval 1`, `sync="on"`, servis arızası:

| | UDP | TCP | TLS |
|---|---|---|---|
| Kayıp | 25 | 3 | 3 |
| Kesinti | 2.907 sn | 3.543 sn | 3.061 sn |
| Koşu süresi | 66.6 sn | 69.7 sn | 69.2 sn |

- TCP/TLS mesajları **kurtarmıyor**, gönderen ~2.8 sn bloke olduğu için **üretimini erteliyor**. Kuyruk tutabilen bir gönderen için bu gecikme demek, canlı trafikten log üreten bir firewall için kayıp demek.
- TLS'in TCP'ye ek maliyeti ölçülemedi.
- TCP hatayı her zaman göstermiyor: ani çökmede 69 mesaj kayboldu, istemci yalnızca 1 hata gördü (karşı taraf yok olduğu için RST gelmiyor).
- Her iki node'un sertifikasında SAN'a **VIP de** yazıldı; failover sonrası `CN=col-b` sertifikası `10.10.10.50` için geçerli kaldı.

### Disk yazma (fsync)

Collector sert kapatıldığında alınıp diske yazılamayan mesaj:

| | `sync` kapalı | `sync="on"` |
|---|---|---|
| 3 koşu | 483 / 236 / 203 mesaj | 0 / 0 / 0 |
| Ortalama pencere | 5.25 sn | 0 |

20.000 mesajlık burst'te maliyet ölçülemedi (1.035 sn kapalı, 1.016 sn açık).

### Failover süresini kısaltma

| Yapılandırma | VRRP devri | Kesinti | Kayıp |
|---|---|---|---|
| VRRPv2, `interval 2`, `advert_int 1` | 3.610 sn | 5.5–6.7 sn | 49–59 |
| VRRPv2, `interval 1`, `advert_int 1` | 3.610 sn | 4.6–5.2 sn | 40–45 |
| VRRPv3, `interval 1`, `advert_int 0.5` | 1.805 sn | 2.8–3.4 sn | 24–29 |

Bedeli: VRRPv3 kimlik doğrulamayı kaldırıyor (koruma segment izolasyonundan geliyor) ve `advert_int 0.5` paylaşımlı ağda yanlış failover riskini artırır. v2→v3 geçişi iki node'da aynı anda yapılmalı; tek node'a uygulandığında çift MASTER riski oluştu.

### Otomatik onarım (labwatch)

| | Kapalı | Açık |
|---|---|---|
| Failover kaybı | 27 | 26 |
| Failback kaybı | — | **0** |
| Yedeksiz kalınan süre | elle onarıma kadar | ~21 sn |

Otomatik onarım ek kayıp üretmedi; failback boşluksuz (col-B son SEQ 421, col-A ilk SEQ 422).

Tüm tablolar: [`results/README.md`](results/README.md).

## Lab topolojisi

| VM | OS | Adres | Rol |
|---|---|---|---|
| col-A | Ubuntu 24.04.4 LTS (Gen 2) | 10.10.10.20 (`eth1`) | Collector, MASTER |
| col-B | Ubuntu 24.04.4 LTS (Gen 2) | 10.10.10.21 (`eth1`) | Collector, BACKUP |
| — | — | 10.10.10.50 | VIP |
| fw-01 | OPNsense 26.7 (Gen 1) | MGMT 10.10.10.60, LAN 192.168.1.1/24 | Gerçek syslog kaynağı |
| Windows host | — | LabInternal üzerinde | `gen*.ps1` ile ölçüm |

| Hyper-V switch | Tip | Kullanım |
|---|---|---|
| LabInternal | Internal | 10.10.10.0/24, collector'lar + VIP + host |
| LabLAN | Private | OPNsense LAN (DHCP burada, host'a sızmaması için Private) |
| Default Switch | NAT | Paket güncellemeleri |

External switch kullanılmadı; lab host'un bağlı olduğu fiziksel ağa köprülenmiyor.

## Kullanılan teknolojiler

Hyper-V · Ubuntu 24.04 · Keepalived 2.2.8 (VRRPv2/v3) · rsyslog 8.2312.0 (imudp, imtcp, gtls) · OPNsense 26.7 · OpenSSL (lab CA, SAN) · systemd timer · tcpdump · Bash · PowerShell

## Repo yapısı

```
configs/
  keepalived/   keepalived-col-a.conf, keepalived-col-b.conf (son hali, VRRPv3)
                keepalived-vrrpv2-ilk-surum.conf.example, chk_syslog.sh
  rsyslog/      10-lab-collector.conf + kurulum notları
  tls/          sertifika-uret.sh (lab CA + SAN'da VIP) + notlar
  systemd/      labwatch / labmetrics service + timer, /etc/default örneği
  opnsense/     uzak syslog hedefi ve saat dilimi notları
scripts/
  collector/    seqcheck, labreset, labstate, bufcheck, labwatch, labmetrics (deneysel)
  generator/    gen.ps1 (UDP, -KillAt, -Burst), gen-tcp.ps1, gen-tls.ps1,
                gen-varied.ps1, gen-scan.ps1
docs/
  keepalived-ha-lab-raporu.md          ölçüm raporu
  konfigurasyon-ve-tasarim-kararlari.md her kararın alternatifleri ve gerekçesi
  collector-otomasyon-raporu.md         labwatch tasarımı ve ölçümü
  siem-maliyet-edos-cercevesi.md        araştırma notu (ölçülmedi)
  pdf/                                  raporların PDF halleri
results/        tüm ölçüm tabloları
```

## Hızlı kurulum

Her iki collector'da (col-B için `keepalived-col-b.conf`):

```bash
sudo apt install keepalived rsyslog-gnutls
# rsyslog
sudo mkdir -p /var/log/lab
sudo install -o syslog -g adm -m 640 /dev/null /var/log/lab/received.log
sudo install -o syslog -g adm -m 640 /dev/null /var/log/lab/alarms.log
sudo cp configs/rsyslog/10-lab-collector.conf /etc/rsyslog.d/
# TLS (sertifikalar /etc/rsyslog.d/tls altında olmalı, AppArmor nedeniyle)
cd configs/tls && ./sertifika-uret.sh   # ayrıntı: configs/tls/README.md
# keepalived
sudo install -o root -g root -m 755 configs/keepalived/chk_syslog.sh /usr/local/bin/
sudo cp configs/keepalived/keepalived-col-a.conf /etc/keepalived/keepalived.conf
sudo rsyslogd -N1 && sudo systemctl restart rsyslog keepalived
# yardımcı scriptler
sudo install -m 755 scripts/collector/* /usr/local/bin/
```

Ölçüm (Windows host, PowerShell):

```powershell
.\gen.ps1 -Target 10.10.10.50 -Count 600            # VIP'e 600 numaralı mesaj
.\gen.ps1 -Target 10.10.10.50 -Count 600 -KillAt 300 # 300. mesajda col-A'yı sert kapat
```

Sonra her node'da `seqcheck` ile alınan SEQ aralığını ve boşlukları okuyun; koşu öncesi `labstate`, koşular arası `labreset`.

## Sınırlar

- Ölçümler tek host üzerinde, izole sanal segmentte, ~9 msj/sn (fsync testinde ~61 msj/sn) hızda alındı. Yüksek hacimde veya yavaş diskte sonuçlar farklı olabilir.
- `Stop-VM -TurnOff` konuk seviyesinde güç kaybıdır; fiziksel elektrik kesintisi test edilmedi.
- TLS tek yönlü (`authMode="anon"`); mTLS ve RELP ölçülmedi. `gen-tls.ps1` sunucu sertifikasını doğrulamaz, yalnızca raporlar (üretimde kabul edilemez).
- Tek aktif collector modeli; IPVS / yük dağıtımı yok.
- Split-brain tespiti ve node'lar arası saat sapması kontrolü yok (labda col-B saati 64 dk kaydı, `timedatectl` "synchronized: yes" gösterdi).
- `labmetrics` deneysel; v2 sınıflandırması doğrulanmadı.
- Azure Arc / AMA / Sentinel entegrasyonu bu reponun kapsamında değil.

## Lisans

[MIT](LICENSE)
