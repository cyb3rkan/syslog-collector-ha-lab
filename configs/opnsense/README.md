# OPNsense — gerçek log kaynağı (fw-01)

OPNsense bu labda router olarak değil, **yalnızca syslog üreten bir cihaz** olarak kullanıldı. Amaç, VIP mimarisinin gerçek bir ağ cihazıyla da çalıştığını göstermek. Kayıp ölçümü numaralı generator ile yapıldı; gerçek cihaz logu sayılabilir değil (bkz. `docs/keepalived-ha-lab-raporu.md` §6.5).

## VM

- OPNsense 26.7 (amd64), Hyper-V **Generation 1** (FreeBSD önyükleyicisi Gen 2 Güvenli Önyükleme ile uyumsuz)
- Her adaptöre elle statik MAC atandı (`...AA:01:00 / :01 / :02`), böylece kurulum ekranında hangi kartın hangisi olduğu okunabilir

| Arayüz | Hyper-V switch | Tip | Rol | Adres |
|---|---|---|---|---|
| WAN (hn0) | Default Switch | NAT | Paket güncellemeleri | DHCP |
| LAN (hn1) | LabLAN | Private | Korumalı ağ, DHCP sunucusu burada | 192.168.1.1/24 |
| MGMT (hn2) | LabInternal | Internal | Syslog gönderimi | 10.10.10.60/24 |

> LAN **Private** olmalı. Internal olursa Windows host da bu ağa girer ve OPNsense'in DHCP'sinden varsayılan ağ geçidi alabilir. External switch hiç kullanılmamalı: LAN'daki DHCP sunucusu fiziksel ağa yayın yapar.

## Uzak syslog hedefi

**System → Settings → Logging → Remote** altında yeni hedef:

| Alan | Değer |
|---|---|
| Transport | UDP(4) |
| Applications | Boş (tümü) |
| Levels | Boş (tümü) |
| Hostname | `10.10.10.50` (VIP — node adresi değil) |
| Port | `514` |

Hedef VIP olduğu için firewall hangi collector'ın aktif olduğunu bilmez; failover sırasında burada hiçbir şey değişmez. Doğrulama:

```bash
# collector üzerinde
sudo tcpdump -ni eth1 'udp port 514 and host 10.10.10.60'
```

## Saat dilimi

OPNsense varsayılan olarak **UTC** ile gelir. Collector'lar Europe/Istanbul'daysa kayıtlarda 3 saat fark oluşur ve SIEM'de olay sırası bozulur.

- **System → Settings → General → Timezone** ayarlanmalı.
- Ayar çalışan süreçlere uygulanmaz: açılıştan beri çalışan süreçler (örn. `devd`) eski saat dilimiyle devam eder. Doğrulamadan önce servisleri yeniden başlatın veya cihazı yeniden başlatın.

## Failover'ın cihaz tarafındaki kaydı

col-A sert kapatıldığında OPNsense kendi logunda VIP'in MAC değişimini gördü (gratuitous ARP'ın bağımsız kanıtı):

```
hostwatch: changed ethernet address host 10.10.10.50
           moved from 00:15:5d:58:46:0f to 00:15:5d:58:46:11 at hn2
```

Ölçülen kesinti ~3.8 sn (VRRPv2, `advert_int 1`).
