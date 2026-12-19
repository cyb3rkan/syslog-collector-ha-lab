# Syslog Collector HA — Keepalived Lab Raporu

**Tarih:** 28 Temmuz 2026
**Kapsam:** Firewall/switch loglarını toplayan collector katmanında SPOF'suz yapı — Keepalived VRRP ile çalışan demo ve failover ölçümleri

---

## 1. Hedef → Çıktı eşleşmesi

| Hedef | Durum | Nerede |
|---|---|---|
| Collector HA mimarisinin çalışan halini labda kurmak | ✅ Tamamlandı | Bölüm 2–5 |
| Keepalived ana omurga | ✅ Kuruldu, MASTER/BACKUP çalışıyor | Bölüm 2 |
| VIP, node IP'lerinden ayrı üçüncü adres | ✅ `10.10.10.50`, node'lar `.20` / `.21` | Bölüm 2 |
| `track_script` ile **port** seviyesinde servis kontrolü (fall/rise) | ✅ Uygulandı ve ölçüldü | Koşu C |
| `virtual_router_id` öncesi segmentte VRRP/HSRP taraması | ✅ Yapıldı, çakışma yok (`0 packets captured`) | Bölüm 2 |
| Multicast filtreliyse `unicast_peer` moduna geçiş | ✅ Gerek kalmadı, multicast doğrulandı | Bölüm 2 |
| IPVS kullanılacak mı | ❔ Hâlâ açık — gerekçe Bölüm 9 | — |
| Gerçek cihazın bu mimariye log basması | ✅ OPNsense entegre edildi | Bölüm 6 |

---

## 2. Kurulum

**Sanallaştırma:** Hyper-V, izole "Internal" sanal switch, `10.10.10.0/24`. Dış dünyaya çıkışı yok; VM'lerin paket yönetimi için ayrı bir NIC var.

**Node'lar:** Ubuntu 24.04.4 LTS (kernel 6.8.0-136)

| Node | Lab IP | Rol | Öncelik |
|---|---|---|---|
| col-A | 10.10.10.20 | MASTER | 150 |
| col-B | 10.10.10.21 | BACKUP | 100 |

**Collector:** rsyslog 8.2312.0, UDP 514. `imudp` girişine ayrılmış bir ruleset ile loglar `/var/log/lab/received.log` dosyasına ham (`rawmsg`) olarak, varış zaman damgasıyla yazılıyor.

**HA katmanı:** Keepalived 2.2.8
- `virtual_router_id 51`, `advert_int 1`, VRRPv2 auth
- VIP `10.10.10.50/24`, `eth1` üzerinde
- Koşu C'de ek olarak `vrrp_script chk_syslog`: `interval 2`, `fall 2`, `rise 2`, `weight -60`

**Segment taraması:** `virtual_router_id 51` seçilmeden önce segmentte VRRP (proto 112) ve HSRP (udp 1985) taraması yapıldı; kendi trafiği dışlanarak 30 saniye dinlendi. Sonuç: `0 packets captured`. Çakışan bir örnek yok.

**Multicast doğrulaması:** col-B üzerinde `tcpdump proto 112` ile `10.10.10.20 > 224.0.0.18` advert'leri saniyede bir gözlendi. Multicast segmentte çalışıyor, bu nedenle `unicast_peer` yapılandırmasına geçilmedi.

---

## 3. Ölçüm yöntemi

Log kaynağı olarak, gerçek bir firewall yerine **numaralı SEQ üreten bir generator** kullanıldı. Gerekçe: gerçek cihaz logu düzensiz ve sayısız akar, kaybı sayamazsınız. Generator her mesaja artan bir `SEQ` numarası ve kendi **gönderim zaman damgası** (`TS=`) koyar.

- Format: `<134>SEQ=n TS=hh:mm:ss.fff`, UDP 514
- Hız: 9.03 msj/sn (ölçülen), koşu başına 600 mesaj (~66 sn)
- Kayıp sayımı: alınan dosyalardaki SEQ boşluklarından
- Kesinti süresi: VRRP advert'lerinin zaman damgalı yakalanmasından (`tcpdump -tttt proto 112`)

Süre hesabı gönderim hızı tahminine dayanmıyor. Mesaj kayıpları SEQ numaralarından, protokol seviyesindeki kesinti ise doğrudan VRRP trafiğinden ölçülüyor. İki bağımsız ölçüm birbirini denetliyor.

**Baseline (kontrol koşusu):** VIP devre dışıyken her node doğrudan hedeflendi.
- col-A: 300/300, boşluk yok
- col-B: 20/20, boşluk yok

Baseline'da kayıp olmaması, sonraki koşularda ölçülen kaybın hattın kendisinden değil failover'dan geldiğini garanti eder.

---

## 4. Sonuçlar

Dört senaryo ölçüldü. İlk ikisi node seviyesinde arıza, son ikisi servis seviyesinde arıza.

| | **A1**<br>planlı kapatma | **A2**<br>ani çökme | **B**<br>rsyslog öldü<br>track_script YOK | **C**<br>rsyslog öldü<br>track_script VAR |
|---|---|---|---|---|
| Gönderilen | 600 | 600 | 600 | 600 |
| col-A aldı | SEQ 1–360 | SEQ 1–369<br>+ 582–600 | SEQ 1–276 | SEQ 1–272 |
| col-B aldı | SEQ 366–600 | SEQ 408–581 | **0 mesaj** | SEQ 322–600 |
| **Kayıp** | **5** (%0.8) | **38** (%6.3) | **324** (%54) | **49** (%8.2) |
| VRRP kesintisi | **0.610 sn** | **3.610 sn** | — (geçiş olmadı) | ~3 sn |
| Toplam kesinti | 0.66 sn | ~4.2 sn | **35.9 sn** | ~5.5 sn |
| VIP taşındı mı | ✅ | ✅ | ❌ **Hayır** | ✅ |

A1 iki kez bağımsız olarak koşuldu: her ikisinde de 5 mesaj kayıp, 0.657 sn ve 0.678 sn.

### 4.1 — Node arızası: kapanma biçimi failover süresini belirliyor

A1 ve A2 aynı sonucu vermiyor ve fark protokol seviyesinde okunabiliyor.

**A1 (planlı kapatma):**
```
11:31:41.913  10.10.10.20 > prio 150
11:31:42.768  10.10.10.20 > prio 0      <- ustalığı bırakma bildirimi
11:31:43.378  10.10.10.21 > prio 100    <- col-B devraldı
```

**A2 (ani çökme, `sysrq` ile):**
```
13:15:24.148  10.10.10.20 > prio 150    <- son advert
        (sessizlik)
13:15:27.758  10.10.10.21 > prio 100    <- col-B devraldı
```

| | A1 planlı | A2 çökme |
|---|---|---|
| `prio 0` bildirimi | ✅ Var | ❌ Yok |
| BACKUP'ın beklediği süre | Yalnızca skew | Tam master-down aralığı |
| **Ölçülen** | **0.610 sn** | **3.610 sn** |
| **Teorik** | 0.609 sn<br><small>(256−100)/256</small> | 3.609 sn<br><small>3×advert_int + skew</small> |

Her iki ölçüm de teorik değerle milisaniye seviyesinde uyuşuyor.

**Pratik sonuç:** planlı bakım için node'u düzgün kapatmak, aynı işi sert kapatmaya göre kesintiyi ~6 kat azaltıyor. Failover süresi tek bir sayı olarak değil, arıza tipine bağlı bir aralık olarak raporlanmalıdır.

**Ek gözlem:** A2'de col-A 13:15:47'de geri döndü ve önceliği yüksek olduğu için VIP'i otomatik olarak geri aldı (`prio 150` advert'leri kayıtta). Failback ayrıca test edilmesine gerek kalmadan doğrulanmış oldu.

### 4.2 — Ölçülen kayıp, protokol kesintisinden biraz fazla

A2'de VRRP kesintisi 3.610 sn ölçüldü. 9.03 msj/sn hızda bu ~33 mesaja karşılık gelir; gözlenen kayıp ise 38 mesaj.

Aradaki ~5 mesaj, col-A'nın ağdan alıp diske yazamadan öldüğü buffer içeriğidir. A1'de bu etki yok, çünkü rsyslog düzgün kapanırken buffer'ı boşalttı.

Bu, disk buffer ve fsync ayarlarının neden önemli olduğuna dair somut bir veri noktası. (Konu bu fazda kapsam dışı bırakılmıştı; artık ampirik gerekçesi var — bkz. Bölüm 7.4.)

### 4.3 — Koşu B: kritik bulgu

Node sağlıklıydı, VRRP kesintisiz akıyordu, VIP yerli yerindeydi. Buna rağmen **35.9 saniye boyunca gelen her log sessizce düştü.** col-B'ye tek bir mesaj bile ulaşmadı, çünkü Keepalived açısından ortada bir arıza yoktu.

Hiçbir alarm üretilmedi, hiçbir hata kaydı oluşmadı. Böyle bir kesinti ancak "veri neden yok" sorusuyla, saatler sonra fark edilir.

Bu, node seviyesinde HA kurmanın tek başına yetersiz olduğunu gösteriyor: en olası arıza node'un ölmesi değil, üzerindeki servisin ölmesidir ve VRRP bunu görmez.

### 4.4 — Koşu C: geçişin anatomisi

| Zaman | Olay |
|---|---|
| 11:24:47.8 | col-A son mesajı aldı (rsyslog durduruldu) |
| 11:24:48 | `Script chk_syslog now returning 1` — ilk başarısız kontrol |
| 11:24:50 | `VRRP_Script failed` — ikinci başarısızlık, `fall 2` doldu |
| 11:24:50 | `Changing effective priority from 150 to 90` |
| 11:24:50–52 | col-B: `received lower priority (90) advert - discarding` ×3 |
| 11:24:53 | col-B `Entering MASTER STATE`, col-A `Entering BACKUP` |
| 11:24:53.2 | İlk mesaj col-B'ye ulaştı (SEQ 322) |

Toplam ~5.5 sn = **tespit 2 sn** (`interval 2` × `fall 2`) + **geçiş 3 sn**.

Geçiş kısmı dikkate değer: col-B, düşük öncelikli advert'i görür görmez devralmıyor; kendi master-down zamanlayıcısının dolmasını bekliyor. Üç `discarding` satırı bunun kaydı. Bu süre `advert_int` düşürülerek kısaltılabilir.

### 4.5 — Yorum

Asıl karşılaştırma B ile C arasında: **kayıp 324'ten 49'a iniyor**, yaklaşık 6.6 kat. Daha önemlisi kaybın niteliği değişiyor — B'de sınırsız ve sessiz, C'de sınırlı ve loglanmış.

C'nin kaybının A1/A2'den fazla olması beklenen bir sonuç: node arızası protokol seviyesinde anında görünürken, servis arızası ancak kontrol aralığı kadar gecikmeyle tespit edilebiliyor. Bu gecikme `interval` ve `fall` değerleriyle azaltılabilir, ancak agresif ayar yanlış pozitif riskini artırır.

---

## 5. Yan bulgular

**5.1 — `systemctl stop rsyslog` tek başına servisi durdurmuyor**

İlk Koşu B denemesi geçersiz çıktı: servis durduruldu ama `syslog.socket` onu anında geri tetikledi ve collector hiç ölmedi (598/600 mesaj kesintisiz alındı). Uyarı systemd tarafından veriliyor ancak kolayca gözden kaçıyor:

```
Stopping 'rsyslog.service', but its triggering units are still active: syslog.socket
```

Testin geçerli olması için socket'in de durdurulması ve `ss -lunp` ile portun gerçekten kapandığının doğrulanması gerekti.

**Bu bulgu track_script tasarımını doğrudan destekliyor:** kontrolün servis durumuna değil **porta** bakması gerekiyor. systemd açısından "çalışıyor" görünen bir servis gerçekte dinlemiyor olabilir; tersi de mümkün. Kullanılan kontrol bu yüzden `ss -lun 'sport = :514'` üzerine kurulu.

**5.2 — Ani çökmede log dosyası bozulabiliyor**

A2 sonrasında col-A'nın log dosyasının sonu NUL byte ile doldu; standart `grep` dosyayı ikili olarak görüp saymayı bıraktı. Analiz araçlarının bu duruma dayanıklı olması gerekiyor (`grep -a`). Üretimde de çökme sonrası log analizinde karşılaşılabilecek bir durum.

**5.3 — Gratuitous ARP sorunsuz çalıştı**

VIP taşındığında istemci tarafında ARP önbelleği kaynaklı gecikme gözlenmedi; trafik col-B'ye anında aktı. `garp_master_refresh` gibi ek ayarlara gerek kalmadı.

**5.4 — Hyper-V sanal switch'inde VLAN etiketi**

Ağ bağdaştırıcılarında VLAN tanıma varsayılan olarak etkin geldi (VLAN 2). Bu durumda node'lar birbirini görüyor ancak host ile hiç iletişim kuramıyor. Etiket kaldırılarak çözüldü. Benzer lab kurulumlarında kontrol edilmesi gereken bir nokta.

---

## 6. Faz 2A — Gerçek log kaynağı (OPNsense)

Ölçümler tamamlandıktan sonra mimariye gerçek bir ağ cihazı eklendi. Amaç sayısal ölçüm değil, **kurgunun gerçek bir syslog kaynağıyla çalıştığını göstermek.**

### 6.1 Kurulum

`fw-01`: OPNsense 26.7 (amd64), Hyper-V Generation 1, üç arayüz:

| Arayüz | Switch | Tip | Rol | Adres |
|---|---|---|---|---|
| WAN (hn0) | Default Switch | NAT | Güncelleme çıkışı | DHCP (Hyper-V NAT) |
| LAN (hn1) | LabLAN | **Private** | Korumalı ağ, DHCP burada | 192.168.1.1/24 |
| MGMT (hn2) | LabInternal | Internal | Syslog gönderimi | 10.10.10.60/24 |

Uzak syslog hedefi: **`10.10.10.50` (VIP), UDP 514.** Firewall arkasında hangi collector'ın aktif olduğunu bilmiyor; tek bir adres tanıyor.

Arayüzler statik MAC ile ayrıldı (`...AA:01:00/01/02`), böylece kurulum sırasında hangi kartın hangisi olduğu tahmine bırakılmadı.

### 6.2 Ağ izolasyonu

Lab, host makinenin bağlı olduğu fiziksel ağı etkilemeyecek şekilde kuruldu; hiçbir arayüz fiziksel ağa köprülenmedi:

- **External** tipi sanal switch kullanılmadı. OPNsense'in LAN arayüzünde DHCP sunucusu çalışıyor; External switch üzerinden fiziksel ağa yayın yapması o ağdaki cihazlara yanlış adres dağıtabilirdi.
- LAN için **Private** seçildi (Internal değil). Internal olsaydı Windows host da o ağda bulunur ve OPNsense'in DHCP'sinden varsayılan ağ geçidi alabilirdi.
- Web arayüzüne erişim gerektiğinde LabLAN geçici olarak Internal'a alındı, host'a statik `192.168.1.10` (gateway boş) verildi, iş bitince Private'a geri alındı.
- Adres çakışması kontrol edildi: OPNsense LAN'ı `192.168.1.0/24`, host'un fiziksel ağıyla çakışmıyor.

### 6.3 Doğrulama

Syslog akışı iki bağımsız yöntemle doğrulandı:

```
16:13:51  IP 10.10.10.60.33869 > 10.10.10.50.514: SYSLOG local0.info
16:13:54  IP 10.10.10.60.33869 > 10.10.10.50.514: SYSLOG auth.info
```

Paketler VIP'e gidiyor, node adresine değil. Collector tarafında da satırlar dosyaya yazıldı.

### 6.4 Gerçek kaynakla failover

col-A sert kapatıldığında OPNsense **kendi loglarında geçişi kaydetti**:

```
hostwatch: changed ethernet address host 10.10.10.50
           moved from 00:15:5d:58:46:0f to 00:15:5d:58:46:11 at hn2
kernel: arp: 10.10.10.50 moved from ...46:0f to ...46:11 on hn2
```

Yani VIP'in MAC adresi col-A'dan col-B'ye geçti ve log kaynağı bunu kendi ARP tablosunda gördü. Gratuitous ARP'ın çalıştığının bağımsız kanıtı budur — ölçüm aracından değil, cihazın kendisinden geliyor.

Firewall tarafında hiçbir ayar değişmedi; hedef hâlâ `10.10.10.50`. Kesinti ~3.8 sn ölçüldü, Koşu A2'deki 3.610 sn ile uyumlu.

### 6.5 Bulgular

**Gerçek firewall logu ölçüm için kullanılamaz.** Akan kayıtların büyük kısmı gürültü: VRRP multicast'ini engelleme satırları (OPT1'de kural yok), DVD sürücüsü donanım hataları, web arayüzünün dashboard sorguları. Kayıtlar numaralı değil, hızları düzensiz. Kaç mesajın kaybolduğunu saymak mümkün değil.

Bu, Bölüm 3'teki generator tercihinin gerekçesini doğruluyor: kayıp ölçümü numaralı kaynak gerektirir.

**Saat dilimi kayması.** OPNsense varsayılan olarak UTC ile geldi; collector'lar Europe/Istanbul'daydı. Kayıtlarda 3 saatlik fark oluştu:

```
2026-07-28T16:13:18  <- collector'a varış
Jul 28 13:13:18      <- cihazın kendi damgası
```

SIEM'e aktarımda bu, olayların zaman sırasına dizilmesini ve korelasyon kurallarını bozar. Cihaz tarafında saat dilimi düzeltildi.

**Saat dilimi değişikliği çalışan süreçlere uygulanmıyor.** Ayar kaydedildikten sonra yeniden başlatılan servisler (`filterlog`) doğru saati kullanmaya başladı, ancak açılıştan beri çalışan süreçler (`devd`) eski saat dilimiyle devam etti. Unix'te her süreç saat dilimini başlangıçta okur. Pratik sonuç: saat dilimi değişikliği sonrası doğrulama, servisler yeniden başlatılmadan yapılamaz.

---

## 7. Faz 2B — Transport, dayanıklılık ve failover ayarı

Faz 1 tek bir transport (UDP) ve tek bir yapılandırmayla çalışıyordu. Bu fazda araştırma dokümanındaki üç soru ölçüldü: **hangi transport**, **kayıp nereye kadar azaltılabilir**, **failover ne kadar hızlandırılabilir**.

### 7.1 Ölçüm altyapısındaki değişiklikler

| Araç | Eklenen |
|---|---|
| `gen.ps1` | `-KillAt` (belirtilen SEQ'te otomatik `Stop-VM -TurnOff`), `-Burst` (beklemesiz gönderim) |
| `gen-tcp.ps1` | TCP transport, `naive` / `retry` modları, istemci tarafı hata sayaçları |
| `gen-tls.ps1` | TLS transport, her bağlantıda sunucu sertifikasının Subject'ini raporlar |
| `labstate` | Koşu öncesi ön koşul kontrolü: rsyslog durumu, dinlenen portlar, VIP nerede, log boyutu |
| `bufcheck` | Diske yazılmış son SEQ ve zaman damgası (tampon kaybı ölçümü) |
| `chk_syslog.sh` | UDP 514, TCP 514 ve TLS 6514 portlarının üçünü birden kontrol eder |

`labstate` bir arıza sonrası eklendi: bir koşu, col-A'nın rsyslog'u önceki testten kapalı kaldığı için geçersiz çıktı ve fark edilmesi zaman aldı. Ön koşulların tek komutla doğrulanabilmesi, sonraki koşularda benzer hataları önledi.

`Stop-VM -TurnOff -Force` komutunun gerçekten sert kapatma yaptığı ayrıca doğrulandı: VRRP yakalamasında `prio 0` bildirimi yok, kesinti 3.610 sn. Bu, Faz 1'deki A1/A2 ayrımının komuttan değil, GUI'de yanlış menü öğesinin seçilmesinden kaynaklandığını gösteriyor.

### 7.2 Transport karşılaştırması

**Yapılandırma:** VRRPv3, `advert_int 0.5`, `interval 1`, `fall 2`, `sync="on"`. Senaryo: servis arızası (node ayakta, rsyslog durduruldu). 600 mesaj, ~9 msj/sn.

| | **UDP** | **TCP** | **TLS** |
|---|---|---|---|
| col-A aldı | SEQ 1–266 | SEQ 1–282 | SEQ 1–248 |
| col-B aldı | SEQ 292–600 | SEQ 286–600 | SEQ 252–600 |
| **Kayıp** | **25** | **3** | **3** |
| Kesinti | 2.907 sn | 3.543 sn | 3.061 sn |
| Koşu süresi | 66.6 sn | 69.7 sn | 69.2 sn |
| Baseline'a göre | ~0 | **+2.8 sn** | **+2.7 sn** |
| İstemcinin bildirdiği kayıp | — | 2 | 2 |

Her transport için önce failover'sız baseline koşuldu; üçü de 600/600 kayıpsız.

**TLS'in TCP'ye ek maliyeti ölçülemedi.** Kayıp aynı, gecikme aynı, el sıkışma bağlantı başına ~70 ms. Sürekli akan bir syslog oturumunda bu maliyet ihmal edilebilir; "TLS pahalıdır" varsayımı bu ölçümde karşılık bulmuyor.

**Kayıp farkı transport güvenilirliğinden değil, gönderenin bloke olabilmesinden geliyor.** UDP koşu süresini hiç uzatmadı — kaybı gerçek kayıp. TCP ve TLS ~2.8 sn uzattı; o saniyelerde istemci yeniden bağlanmaya çalışırken bloke kaldı ve **yeni mesaj üretmedi**. Yani 25 → 3 farkı, mesajların kurtarılması değil, üretimlerinin ertelenmesidir.

Bu ayrım pratikte belirleyici:

| Gönderen tipi | Çıkış tıkanınca | Sonuç |
|---|---|---|
| Kuyruk tutabilen (syslog forwarder, log shipper) | Bekletir, sonra gönderir | Gecikme |
| Tutamayan (canlı trafikten log üreten firewall) | Olay kendi hızında olur, yazacak yer yok | Kayıp |

Ölçümdeki generator birinci gruptadır. OPNsense gibi bir cihaz ikinci gruba yakındır. Dolayısıyla **transport seçimi, gönderen tarafındaki kuyruk yeteneğinden ayrı değerlendirilemez.**

### 7.3 TCP'nin hata bildirimi arıza tipine göre değişiyor

Aynı transport, iki farklı arıza:

| Arıza | Gerçek kayıp | İstemcinin bildirdiği |
|---|---|---|
| Servis arızası (node ayakta) | 3 | 2 |
| Ani çökme (node yok) | 69 | **1** |

Servis arızasında col-A'nın TCP yığını ayakta olduğu için gelen pakete `RST` döner; hata anında yüzeye çıkar. Çökmede karşı taraf tamamen yok olduğundan `RST` de yoktur: `Write` çağrıları işletim sisteminin gönderim tamponuna başarıyla kopyalanır ve uygulama hiçbir hata görmez. Tamponda biriken 68 mesaj sessizce kaybolmuştur.

> TCP kullanmak, kaybı fark edeceğiniz anlamına gelmez. Hata bildirimi yalnızca karşı taraf ayakta ama servis kapalıyken güvenilirdir.

Uygulama seviyesinde onay mekanizması (örneğin RELP) bu boşluğu kapatan katmandır.

### 7.4 Disk buffer ve fsync

**Ölçüm tasarımı:** failover denklemin dışında bırakıldı — generator doğrudan `10.10.10.20`'ye gönderdi, col-A `-KillAt` ile belirli bir SEQ'te sert kapatıldı. Ölçülen tek şey: **col-A'nın alıp da diske yazamadığı mesaj sayısı.** Hız 100 msj/sn hedefiyle, gerçekleşen ~61 msj/sn.

| Koşu | `sync` kapalı | `sync="on"` |
|---|---|---|
| 1 | 483 mesaj / 8.014 sn | **0** |
| 2 | 236 mesaj / 4.198 sn | **0** |
| 3 | 203 mesaj / 3.529 sn | **0** |
| Ortalama | 307 mesaj / 5.25 sn | 0 |

`sync="on"` koşularında kapatma anında gönderilen mesajın kendisi diskte bulundu; zaman damgası farkı 0–1 ms.

**Değişkenlik anlamlıdır.** `sync` kapalıyken kayıp 203–483 arasında dalgalanıyor ve ortalama pencere 5.25 sn — ext4'ün varsayılan commit aralığıyla örtüşüyor. Kaybedilecek veri, arızanın bu döngünün neresine denk geldiğine bağlı. Dolayısıyla tek bir sayı değil, **aralık** raporlanmalıdır.

**Maliyet ölçülemedi.** 20.000 mesajlık burst gönderiminde, generator bittikten sonra dosyanın tamamlanması `sync` kapalıyken 1.035 sn, açıkken 1.016 sn sürdü. Fark ölçüm çözünürlüğünün (50 ms) altında.

**Öneri:** `sync="on"` açılsın. Ölçülebilir bir maliyet olmadan, çökmede tam bir commit penceresi kadar veri kaybını ortadan kaldırıyor.

**Üç kayıt:**
1. Sonuç bu donanım ve bu hız içindir. Daha yüksek sürekli hacimde veya yavaş diskte fsync bedelini gösterebilir.
2. `Stop-VM -TurnOff` **konuk seviyesinde** güç kaybıdır; ana makine çalışmaya devam ettiği için host önbelleği hayatta kalır. Gerçek bir fiziksel elektrik kesintisinde koruma, ana makinenin depolama yığınına bağlıdır.
3. Öldürme yöntemi sonucu değiştiriyor: `sysrq` çekirdeğin kapanma yolundan geçtiği için bir kısmını boşaltma şansı bulur, `Stop-VM -TurnOff` bulmaz.

### 7.5 Failover süresini kısaltma

Kesinti iki bileşenden oluşuyor: `track_script` tespiti ve VRRP devri. İkisi ayrı ayrı ele alındı.

| Yapılandırma | Tespit | VRRP devri | Kesinti | Kayıp |
|---|---|---|---|---|
| VRRPv2, `interval 2`, `advert_int 1` | 2–4 sn | 3.610 sn | 5.5–6.7 sn | 49–59 |
| VRRPv2, `interval 1`, `advert_int 1` | ~2 sn | 3.610 sn | 4.6–5.2 sn | 40–45 |
| **VRRPv3, `interval 1`, `advert_int 0.5`** | ~2 sn | **1.805 sn** | **2.8–3.4 sn** | **24–29** |

VRRP devir süreleri teorik değerlerle birebir uyuştu:

| | Ölçülen | Teorik |
|---|---|---|
| `advert_int 1` | 3.610 sn | 3 × 1 + (256−100)/256 = 3.609 sn |
| `advert_int 0.5` | 1.805 sn | 3 × 0.5 + (156 × 0.5)/256 = 1.805 sn |

Yakalamalarda görüldüğü üzere BACKUP, kendi önceliğinden düşük advert'leri master-down sayacına dahil etmiyor; sayaç son geçerli advert'ten işliyor.

**Bedeli:** VRRPv3'e geçiş, RFC 5798 kimlik doğrulamayı kaldırdığı için `authentication` bloğunun silinmesini gerektirdi. Pratik kayıp sınırlı — VRRPv2'nin `simple` doğrulaması parolayı düz metin taşıyordu ve gerçek koruma segment izolasyonundan geliyor. Ayrıca `advert_int 0.5`, 1.5 saniyelik bir tıkanmada failover tetikler; izole segmentte sorun değil, paylaşımlı ağda yanlış pozitif riski artar.

**Yaşanan olay — sürüm geçişi kesintisizdir sanılmamalı.** Değişiklik önce col-B'ye uygulandığında col-B, col-A'nın v2 advert'lerini geçersiz sayıp attı (`wrong version. Received 2 and expect 3`) ve kendini MASTER ilan etti. Çift MASTER durumu yalnızca col-A'nın rsyslog'unun o sırada kapalı olması (ve `track_script` tarafından önceliğinin düşürülmüş olması) sayesinde oluşmadı. **VRRP sürüm değişikliği iki node'da eşzamanlı yapılmalı, bakım penceresi gerektirir.**

### 7.6 TLS ve VIP mimarisinde sertifika kimliği

Bu aşamanın asıl sorusu şifreleme değil: **istemci `10.10.10.50`'ye bağlanıyor, ama karşısına bazen col-A bazen col-B çıkıyor. Sertifika kimliği nasıl kurulur?**

Çözüm, her iki node'un sertifikasının `subjectAltName` alanına **hem kendi IP'sini hem VIP'i** koymak:

```
col-a.crt : DNS:col-a, IP:10.10.10.20, IP:10.10.10.50
col-b.crt : DNS:col-b, IP:10.10.10.21, IP:10.10.10.50
```

Her ikisi de aynı lab CA'sı tarafından imzalandı. rsyslog TLS'i 6514'te dinliyor (`streamDriver.mode="1"`), düz metin 514 karşılaştırma için açık bırakıldı.

**Doğrulama — failover sonrası sertifika kabulü.** col-A durdurulup VIP col-B'ye geçtiğinde istemci artık `CN=col-b` sertifikasını görüyor, ancak `10.10.10.50` adresine karşı doğrulama başarılı (çıkış kodu 0). Canlı koşuda da aynı davranış gözlendi:

```
HATA (250): Kurulan bir bağlantı ... iptal edildi
HATA (251): Hedef makine etkin olarak reddettiğinden bağlantı kurulamadı
[TLS] 14:24:54.319  sertifika: CN=col-b
300 gonderildi ...
```

SAN'a VIP konmasaydı failover sonrası her istemci bağlantısı sertifika hatasıyla reddedilirdi — ve bu hata **yalnızca failover anında** ortaya çıkardı, normal işleyişte hiç görünmezdi.

**Ölçüm aracının kısıtı:** `gen-tls.ps1` sunucu sertifikasını doğrulamıyor, yalnızca raporluyor. PowerShell 5.1'in altındaki .NET Framework, özel bir CA'yı güven zincirine eklemek için gereken desteğe sahip değil. Sertifika kimliğinin sıkı denetimi ayrıca `openssl s_client` ile yapıldı. Üretimde istemci doğrulaması zorunludur; bu, aracın kısıtıdır, mimarinin değil.

### 7.7 Yan bulgular

**7.7.1 — AppArmor, sertifika yolunu kısıtlıyor**

Sertifikalar `/etc/rsyslog-tls/` altındayken rsyslog "Permission denied" verdi. Dosya sahiplik ve izinleri doğruydu; sebep AppArmor'du:

```
apparmor="DENIED" operation="open" name="/etc/rsyslog-tls/col-a.crt" profile="rsyslogd"
```

Ubuntu'nun rsyslog profili yalnızca `/etc/rsyslog.d/**` okumasına izin veriyor. Sertifikalar `/etc/rsyslog.d/tls/` altına taşınarak çözüldü — profili düzenlemekten daha az bakım gerektiren yol. **Teşhis `ls -l` ile değil `dmesg` ile konur;** izin hatası dosya izni gibi görünüyor.

**7.7.2 — `timedatectl` çıktısı saat doğruluğunun kanıtı değil**

Ölçümler sırasında col-B'nin saati col-A'dan **64 dakika** geride kaldı. Buna rağmen her iki node da `System clock synchronized: yes` ve `NTP service: active` gösteriyordu.

Sebep loglarda: col-B'nin `systemd-timesyncd` servisi 12:16'da başlamış ancak NTP sunucusuna ancak 13:20:59'da ulaşabilmiş ve sıçramayı o an yapmış. `synchronized: yes` "bir kaynaktan saat aldım" demektir, "şu an doğruyum" demek değil.

SIEM bağlamında bu ciddi: iki collector arasındaki 64 dakikalık fark olay korelasyonunu bozar ve servisin kendi beyanına bakılarak fark edilemez. **Saat doğrulaması node'lar arası fark ölçülerek yapılmalıdır.**

Aynı sorunun cihaz tarafındaki örneği Madde 6.5'te (OPNsense UTC).

**7.7.3 — Ölçüm yöntemine dair iki ders**

*Düğümler arası süreler, mesajın içindeki gönderim damgasından hesaplanmalı.* Faz 1'de kesinti süreleri mesajlardaki `TS=` alanından (tek kaynak: generator'ı çalıştıran host) hesaplanıyordu; sonraki fazlarda kolaylık için varış damgalarına geçildi ve saat kayması ortaya çıkınca bu ölçümler geçersiz kaldı. Tek kaynaklı damga, node saatlerinden bağımsızdır.

*Karşılaştırılacak koşular aynı yapılandırmada alınmalı.* İlk UDP ve TCP ölçümleri `interval 2` + VRRPv2 ile, TLS ölçümü ise ayar değişikliğinden sonra alınmıştı. Tablo kurulamadan UDP ve TCP güncel ayarla tekrarlandı. Aksi halde transport farkı sanılan şey, keepalived ayarının etkisi olurdu.

*Ayrıca:* sert kapatma senaryosu transport karşılaştırması için uygun değildir — col-A'nın log dosyası her çökmede NUL byte ile bozulduğundan gerçekte kaç mesaj **aldığı** bilinemez, yalnızca diske yazabildiği bilinir. Ölçülen kayıp, failover penceresi ile koşudan koşuya değişen tampon kaybının toplamı olur. Karşılaştırmalar bu nedenle servis arızası senaryosuyla yapıldı.

---

## 8. Açık maddeler

**col-B baseline'ı:** col-B için tam 600 mesajlık bağımsız baseline yapılmadı. Tüm failover koşularında col-B kalan mesajları boşluksuz aldığı için hat sağlamlığı dolaylı olarak doğrulanmış durumda.

**Uygulama seviyesinde onay (RELP):** Madde 7.3'te gösterildiği gibi TCP'nin hata bildirimi çökme senaryosunda güvenilir değil. RELP bu boşluğu kapatan katman; ölçülmedi.

**Karşılıklı TLS (mTLS):** Bu fazda sunucu doğrulaması tek yönlü kuruldu (`authMode="anon"`). İstemci sertifikası ile karşılıklı doğrulama ölçülmedi.

**`advert_int 0.5` yanlış pozitif riski:** İzole segmentte gözlenmedi. Paylaşımlı veya yüklü bir ağda gürültü kaynaklı gereksiz failover riski ayrıca değerlendirilmeli.

---

## 9. IPVS kararı

Bu koşuların tamamı **tek aktif collector** modeli üzerine kurulu: biri VIP'i taşır, diğeri bekler. IPVS yük dağıtımı içindir ve bu modelde devrede değildir.

Karar için gereken veri artık elde: tek node'un tek başına yeterli olup olmadığı ingestion hacmiyle ilgili bir sorudur, HA ile değil. Hacim tahmini netleştiğinde IPVS gerekliliği ayrıca değerlendirilebilir.

---

## 10. Kapsam dışında bırakılanlar

- Azure Arc, AMA, Microsoft Sentinel entegrasyonu
- CEF normalizasyonu ve tablo/maliyet karşılaştırması
- RELP ve karşılıklı TLS
- HAProxy

*(TLS syslog ve disk buffer testleri Faz 2B'de tamamlandı — Bölüm 7.4 ve 7.6.)*

---

## 11. Sonraki adımlar

**Faz 2C — normalizasyon ve maliyet (Azure gerektirmez)**
1. OPNsense loglarını CEF'e çevirmek
2. `CommonSecurityLog` ile `Syslog` tablolarının boyut/maliyet farkını ölçmek — Sentinel maliyet kararının girdisi

**Faz 2D — Sentinel (Azure tenant gerektirir)**
3. col-A ve col-B'yi Azure Arc ile kaydetmek, AMA + DCR kurmak
4. Ingestion hacmini ve maliyetini ölçmek

**Sonraki fazlara bırakılanlar**
5. RELP ile uygulama seviyesinde onay (Madde 7.3)
6. Karşılıklı TLS (mTLS)
7. Gerçek çökme senaryosunda fiziksel güç kaybı etkisi (Madde 7.4, kayıt 2)

---

## Ek: Ölçüm araçları

| Araç | İşlev |
|---|---|
| `gen.ps1` | Windows host'ta çalışan generator; numaralı SEQ ve gönderim damgasıyla UDP syslog üretir. `-KillAt` ile belirtilen SEQ'te otomatik sert kapatma, `-Burst` ile beklemesiz gönderim |
| `seqcheck` | Alınan dosyayı okur: toplam satır, benzersiz SEQ, ilk/son SEQ, ilk/son varış zamanı ve SEQ boşlukları |
| `labreset` | Log dosyasını inode'u koruyarak sıfırlar (koşular arası temiz başlangıç) |
| `gen-tcp.ps1` | TCP transport; `naive` / `retry` modları, istemci hata sayaçları |
| `gen-tls.ps1` | TLS transport; her bağlantıda sunucu sertifikasının Subject'ini raporlar |
| `labstate` | Koşu öncesi ön koşul kontrolü: servis, portlar, VIP konumu, log boyutu |
| `bufcheck` | Diske yazılmış son SEQ ve damgası — tampon kaybı ölçümü |
| `chk_syslog.sh` | track_script kontrolü: UDP 514, TCP 514 ve TLS 6514 |
