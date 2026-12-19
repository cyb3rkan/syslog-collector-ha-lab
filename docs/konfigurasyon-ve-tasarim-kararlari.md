# Syslog Collector HA Lab — Konfigürasyon ve Tasarım Kararları

**Tarih:** 28 Temmuz 2026
**İlgili doküman:** [Keepalived HA Lab Raporu](keepalived-ha-lab-raporu.md) (ölçüm sonuçları)

Bu doküman lab'da yapılan yapılandırmaları, her birinin amacını, değerlendirilen alternatifleri ve neden seçilmediklerini içerir. Ölçüm sonuçları ayrı dokümanda.

> Not: Bu doküman Faz 1 (VRRPv2, `advert_int 1`, `interval 2`) kararlarını anlatır. Faz 2B'de yapılandırma VRRPv3 / `advert_int 0.5` / `interval 1` olarak güncellendi; gerekçesi ve ölçümü raporun 7.5 bölümünde. Repodaki `configs/` klasörü son hali içerir.

---

## 1. Genel yaklaşım

**Amaç:** Firewall/switch loglarını toplayan collector katmanında tek hata noktası (SPOF) bırakmayan bir yapının çalıştığını göstermek ve failover davranışını ölçmek.

**Yöntem tercihi:** Sistemi kurup "çalışıyor" demek yerine, arıza senaryolarını tek tek üretip **kaybı sayısal olarak ölçmek.** Gerekçe: HA yapılarının çoğu mutlu senaryoda çalışır; ayırt edici olan hangi arızada ne kadar veri kaybedildiğidir. Ölçülmeyen bir HA iddiası doğrulanamaz.

Bu tercih sonraki bütün kararları etkiledi — özellikle log kaynağı seçimini (Bölüm 5).

---

## 2. Sanallaştırma ve altyapı

### 2.1 Hipervizör: Hyper-V

| | |
|---|---|
| **Seçilen** | Hyper-V (Windows üzerinde yerleşik) |
| **Alternatifler** | GNS3 + QEMU, VirtualBox, VMware Workstation |
| **Gerekçe** | Hyper-V zaten etkin. GNS3 daha zengin ağ topolojisi kurmaya izin verir ama bu lab'ın topolojisi tek segmentten ibaret; ek katman kazanç sağlamıyor. Ayrıca Hyper-V etkinken diğer hipervizörler iç içe sanallaştırma sorunları çıkarıyor. |

### 2.2 İşletim sistemi: Ubuntu 24.04 LTS

| | |
|---|---|
| **Seçilen** | Ubuntu 24.04.4 LTS |
| **Alternatifler** | Ubuntu 26.04, Debian, RHEL/Rocky |
| **Gerekçe** | 26.04 denendi ve **Azure Monitor Agent desteklemiyor.** Sonraki fazda Sentinel entegrasyonu planlandığı için desteklenen bir sürümde kalmak zorunlu. Debian/RHEL de çalışırdı; Ubuntu LTS, AMA ve rsyslog dokümantasyonunun en iyi kapsandığı seçenek. |

### 2.3 VM nesli

| VM | Nesil | Gerekçe |
|---|---|---|
| col-A, col-B (Ubuntu) | **Generation 2** | Modern UEFI. Güvenli Önyükleme şablonunun **"Microsoft UEFI Certificate Authority"** olarak ayarlanması şart — varsayılan "Microsoft Windows" şablonuyla Ubuntu boot etmiyor. |
| fw-01 (OPNsense/FreeBSD) | **Generation 1** | FreeBSD önyükleyicisi Microsoft'un UEFI sertifikasıyla imzalı değil. Gen 2'de Güvenli Önyüklemeyi kapatmak gerekirdi; Gen 1 bu adımı tamamen ortadan kaldırıyor. |

### 2.4 Sanal switch tipleri

Hyper-V'de üç tip var ve seçim güvenlik açısından kritik:

| Tip | Fiziksel ağa köprülenir | Host'ta kart oluşturur |
|---|---|---|
| Private | Hayır | Hayır |
| Internal | Hayır | Evet |
| External | **Evet** | Evet |

| Ağ | Seçilen | Alternatif | Gerekçe |
|---|---|---|---|
| `LabInternal` (10.10.10.0/24) | **Internal** | Private | Ölçüm generator'ı Windows host'ta çalışıyor ve VIP'e log basması gerekiyor. Private olsaydı host bu ağda bulunmazdı. |
| `LabLAN` (OPNsense LAN) | **Private** | Internal | OPNsense bu arayüzde DHCP sunucusu çalıştırıyor. Internal olsaydı Windows host da o ağda bulunur ve OPNsense'ten IP **ve varsayılan ağ geçidi** alabilirdi; host'un internet trafiği firewall üzerinden yönlenirdi. |
| — | **External kullanılmadı** | — | Bkz. Bölüm 6. |

Web arayüzüne erişim gerektiğinde `LabLAN` geçici olarak Internal'a alındı, host'a statik `192.168.1.10` (ağ geçidi boş) verildi, iş bitince Private'a geri alındı.

### 2.5 Disk düzeni: LVM kullanılmadı

| | |
|---|---|
| **Seçilen** | Düz UFS/ext4, LVM yok |
| **Alternatif** | LVM (Ubuntu installer'ın varsayılanı) |
| **Gerekçe** | Bu lab'da disk büyütme senaryosu yok. LVM, klonlama sırasında volume group ve UUID çakışması riski ekliyor; karşılığında bir kazanç sağlamıyor. |

### 2.6 Klonlama yöntemi

| | |
|---|---|
| **Seçilen** | Hyper-V **Export → Import ("Copy, create new unique ID")**, iki kez |
| **Alternatifler** | VHDX dosyasını kopyalayıp yeni VM'e bağlamak; her node'u sıfırdan kurmak |
| **Gerekçe** | VHDX kopyalama, VM'de checkpoint varken tehlikeli: sistem aslında bir AVHDX zincirinden çalışır, taban VHDX kopyalanırsa checkpoint sonrası yapılan değişiklikler kaybolur. Export/Import bu zinciri kendisi çözüyor. Sıfırdan iki kurulum ise gereksiz zaman kaybı ve iki node arasında istenmeyen farklara yol açar. |

Import sırasında **"Copy the virtual machine (create a new unique ID)"** seçildi; "Register" ve "Restore" seçenekleri aynı VM kimliğini kullanır ve iki klonu aynı diske bağlar.

### 2.7 Klon kimliklerinin ayrıştırılması

Klonlama sonrası dört öğe elle ayrıştırıldı:

| Öğe | Yöntem | Neden gerekli |
|---|---|---|
| `machine-id` | `truncate -s 0 /etc/machine-id` (silme değil) | DHCP istemcisi kiralama kimliğini bundan türetiyor. İki klon aynı ID'yi taşırsa DHCP sunucusu aynı IP'yi vermeye çalışır. Dosya silinirse bazı servisler açılışta takılıyor; boş bırakılınca systemd yenisini üretiyor. |
| SSH host anahtarları | `rm /etc/ssh/ssh_host_*`, sonra `ssh-keygen -A` | Aynı host anahtarını taşıyan iki sunucu, istemci tarafında kimlik doğrulamayı anlamsız kılar. |
| Hostname | `hostnamectl` + `/etc/hosts` | Log kayıtlarında kaynağın ayırt edilebilmesi için. |
| IP | Netplan (aşağıda) | — |

### 2.8 Ağ yapılandırması: tek netplan dosyası, cloud-init devre dışı

| | |
|---|---|
| **Seçilen** | Tek dosya `/etc/netplan/01-lab.yaml`; cloud-init ağ yönetimi kapalı |
| **Alternatifler** | Varsayılan `50-cloud-init.yaml` üzerine ikinci dosya eklemek |
| **Gerekçe** | Birden fazla netplan dosyası çakışıyor ve hangisinin kazandığı belirsiz. Ayrıca cloud-init her açılışta `50-cloud-init.yaml`'ı yeniden üretip statik ayarları eziyor. `network: {config: disabled}` ile bu davranış kapatıldı. |

**İkinci NIC'te ağ geçidi tanımlanmadı.** Her node'da iki arayüz var: `eth0` (internet, DHCP) ve `eth1` (izole lab segmenti, statik). `eth1`'e ağ geçidi yazılsaydı varsayılan rota bozulur ve internet erişimi kesilirdi. Doğrulama olarak `ip route`'ta tek bir `default` satırı ve onun `dev eth0` üzerinde olması kontrol edildi.

`optional: true` kullanıldı: adres alamayan bir arayüz yüzünden açılışın 2 dakika beklemesini önlüyor.

---

## 3. Collector yapılandırması

### 3.1 Yazılım: rsyslog

| | |
|---|---|
| **Seçilen** | rsyslog 8.2312.0 |
| **Alternatifler** | syslog-ng, Fluent Bit, Vector |
| **Gerekçe** | Ubuntu'da yerleşik geliyor ve Microsoft'un AMA ile syslog toplama dokümantasyonu rsyslog/syslog-ng üzerinden yazılmış. syslog-ng de uygun olurdu; ek kurulum gerektirdiği ve bu fazda ayırt edici bir özelliğine ihtiyaç duyulmadığı için tercih edilmedi. Fluent Bit/Vector daha modern ama Sentinel'in belgelenmiş yolu dışında. |

### 3.2 Transport: UDP 514 (Faz 1'de)

| | |
|---|---|
| **Seçilen** | UDP 514 |
| **Alternatifler** | TCP 514, TLS (6514) |
| **Gerekçe** | Ağ cihazlarının varsayılanı ve en yaygın senaryo. Ayrıca UDP'de kayıp **sessizdir**, yani ölçmek istediğimiz olguyu en saf haliyle gösterir. TCP ve TLS sonraki faza (2B) planlandı ve aynı ölçüm tezgâhıyla karşılaştırmalı olarak koşuldu. |

### 3.3 Girdinin kendi ruleset'ine bağlanması

```
module(load="imudp")
ruleset(name="labcollector") {
    action(type="omfile" file="/var/log/lab/received.log" template="LabRaw")
    stop
}
input(type="imudp" port="514" ruleset="labcollector")
```

| | |
|---|---|
| **Seçilen** | `input(... ruleset="labcollector")` |
| **Alternatif** | Property filtresi: `if ($inputname == "imudp") then { ... }` |
| **Gerekçe** | Önce property filtresi denendi ve **çalışmadı**: `$inputname` alanının dolu gelip gelmesi rsyslog sürümüne bağlı. Boş geldiğinde koşul hiç eşleşmiyor ve mesajlar sessizce varsayılan kurallara düşüyor. Ruleset bağlama, girdinin hangi kurallardan geçeceğini yapılandırma seviyesinde belirliyor; çalışma zamanı alanına bağımlılığı yok. |

`stop` yönergesi, lab mesajlarının `/var/log/syslog`'a da yazılmasını engelliyor — ölçüm dosyasının temiz kalması için.

### 3.4 Şablon: ham mesaj

```
template(name="LabRaw" type="string"
         string="%timegenerated:::date-rfc3339% %rawmsg%\n")
```

| | |
|---|---|
| **Seçilen** | `%rawmsg%` (ayrıştırılmamış) + varış zaman damgası |
| **Alternatif** | `%msg%` (ayrıştırılmış gövde), yapılandırılmış JSON çıktı |
| **Gerekçe** | `%msg%` kullanmak, rsyslog'un mesajı RFC3164/RFC5424 kurallarına göre doğru ayrıştırmasına bağımlı. Generator'ın ürettiği mesajlar bu formatlara tam uymadığında ayrıştırıcı gövdeyi bozabiliyor ve ölçüm bundan etkilenirdi. `%rawmsg%` ayrıştırmayı tamamen devre dışı bırakıyor. Başa eklenen `timegenerated`, mesajın node'a **varış** anını veriyor. |

(Sonraki fazda şablona `src=%fromhost-ip%` eklendi; bkz. `configs/rsyslog/10-lab-collector.conf`.)

### 3.5 Ayrı çıktı dosyası

Loglar `/var/log/syslog` yerine `/var/log/lab/received.log` dosyasına yazılıyor. Gerekçe: ölçüm verisinin sistem loglarıyla karışmaması. Dosya sahipliği `syslog:adm` olmak zorunda — rsyslog yetkilerini `syslog` kullanıcısına düşürerek çalışıyor ve root'a ait bir dosyaya yazamıyor (bu, kurulum sırasında karşılaşılan bir hatanın kaynağıydı; `omfile` eylemi askıya alınıyor ve hiçbir yere yazılmıyordu).

---

## 4. HA katmanı

### 4.1 Ana yaklaşım: Keepalived VRRP

| | |
|---|---|
| **Seçilen** | Keepalived 2.2.8, VRRPv2, tek VIP |
| **Alternatifler** | (a) İki bağımsız collector'a paralel gönderim, (b) HAProxy, (c) DNS round-robin, (d) donanım yük dengeleyici |
| **Gerekçe** | Aşağıda ayrıntılı. |

**(a) İki bağımsız collector'a paralel gönderim** — araştırma dokümanındaki ilk yaklaşım. Cihaz aynı logu iki hedefe birden gönderir; biri düşerse diğeri almaya devam eder.

- *Avantajı:* failover süresi sıfır, kayıp yok.
- *Neden seçilmedi:* her log iki kez toplanır, yani **Sentinel ingestion maliyeti iki katına çıkar.** Ayrıca çoğaltma ve tekilleştirme sorumluluğunu SIEM tarafına taşır. Bir de bütün ağ cihazlarının çok hedefli syslog desteklemesi gerekir; hepsi desteklemez.
- *Not:* maliyet kısıtı olmayan ortamlarda bu yaklaşım daha dayanıklıdır. Karşılaştırmanın sayısal tarafı ölçüm raporunda: VIP yaklaşımının maliyeti planlı kapatmada 5, çökmede 38 mesaj.

**(b) HAProxy** — L4 yük dengeleyici olarak collector'ların önüne konabilir.

- *Neden seçilmedi:* HAProxy'nin kendisi tek hata noktası olur; onu da HA yapmak için yine Keepalived gerekir. Yani Keepalived'i ortadan kaldırmıyor, üstüne bir katman ekliyor. Ayrıca HAProxy'nin UDP desteği sınırlı; syslog'un yaygın transportu UDP.
- *Ne zaman anlamlı:* birden fazla collector'a **eşzamanlı** yük dağıtımı gerektiğinde. Bu lab'ın modeli tek aktif collector.

**(c) DNS round-robin** — cihazlara hedef olarak bir isim verilir, isim iki adrese çözülür.

- *Neden seçilmedi:* Ağ cihazlarının çoğu syslog hedefini **başlangıçta bir kez** çözer ve önbelleğe alır; sağlıksız bir node'dan otomatik olarak dönmez. Sağlık kontrolü de yoktur.

**(d) Donanım yük dengeleyici** — bu fazda erişilebilir değil, ayrıca sorunun ölçeği bunu gerektirmiyor.

### 4.2 VIP'in ayrı bir üçüncü adres olması

| | |
|---|---|
| **Seçilen** | VIP `10.10.10.50`, node'lar `10.10.10.20` / `.21` |
| **Alternatif** | Yedek node'un, arıza anında birincinin IP'sini üstlenmesi |
| **Gerekçe** | Node'ların kendi sabit adresleri yönetim (SSH, izleme, sağlık kontrolü) için her zaman erişilebilir kalmalı. Adres devralma modelinde arıza anında iki node aynı adrese sahip olma riski taşır ve hangi node'a bağlandığını bilemezsin. Ayrı VIP, "servis adresi" ile "makine adresi" kavramlarını birbirinden ayırıyor. |

### 4.3 virtual_router_id seçimi

`virtual_router_id 51` seçilmeden önce segmentte tarama yapıldı:

```
tcpdump -i eth1 -n '(proto 112 or udp port 1985) and not host <kendi node'larımız>'
→ 0 packets captured
```

VRRP (protokol 112) ve HSRP (UDP 1985) birlikte tarandı; aynı segmentte çakışan bir sanal yönlendirici grubu olmadığı doğrulandı. Aynı vrid'i kullanan iki ayrı çift birbirinin VIP'ini kapar ve teşhisi zor bir arızaya yol açar.

### 4.4 Multicast vs unicast_peer

| | |
|---|---|
| **Seçilen** | Varsayılan multicast (`224.0.0.18`) |
| **Alternatif** | `unicast_peer` ile noktadan noktaya advert |
| **Gerekçe** | Multicast'in bu segmentte çalıştığı `tcpdump proto 112` ile **doğrulandı**; advert'ler düzenli akıyor. `unicast_peer` yalnızca multicast'in filtrelendiği ortamlarda gerekli (bazı bulut ağları ve multicast'i süzen switch yapılandırmaları). Gereksiz yere unicast'e geçmek, peer listesini elle yönetmek demek — node eklendiğinde her node'un config'i güncellenmeli. |

### 4.5 Öncelik değerleri ve preemption

| | |
|---|---|
| **Seçilen** | col-A 150 (MASTER), col-B 100 (BACKUP), preemption açık |
| **Alternatif** | Eşit öncelik veya `nopreempt` |
| **Gerekçe** | col-A birincil olarak tanımlı; arızadan sonra geri geldiğinde VIP'i geri alması **isteniyor**, çünkü hangi node'un aktif olduğunu tahmin edilebilir tutmak izleme ve hata ayıklamayı kolaylaştırıyor. `nopreempt` gereksiz geri dönüşleri engeller ve bazı ortamlarda tercih edilir; ancak o durumda aktif node'un hangisi olduğu arıza geçmişine bağlı hale gelir. |

Öncelik farkının 50 olması bilinçli: `weight -60` uygulandığında (aşağıda) col-A'nın önceliği 90'a düşerek col-B'nin 100'ünün **altına** iniyor. Fark daha küçük seçilseydi ağırlık düşüşü yetersiz kalırdı.

### 4.6 advert_int = 1 saniye

| | |
|---|---|
| **Seçilen** | 1 saniye (Faz 1) |
| **Alternatifler** | Daha kısa (VRRPv3 ile alt saniye), daha uzun |
| **Gerekçe** | Master-down süresi `3 × advert_int + skew` formülüyle belirleniyor; 1 saniye ~3.6 saniyelik bir tespit süresi veriyor. Daha kısa değerler failover'ı hızlandırır ama geçici ağ tıkanıklıklarında yanlış failover riskini artırır. VRRPv2 tam sayı saniye kabul ediyor; alt saniye için VRRPv3'e geçmek gerekir. Ölçülen değerler teorik formülle milisaniye seviyesinde uyuştuğu için bu parametrenin etkisi artık hesaplanabilir durumda. |

### 4.7 track_script: neden port kontrolü

```bash
#!/bin/bash
ss -lun 'sport = :514' | grep -q ':514'
```

| | |
|---|---|
| **Seçilen** | Portun dinlenip dinlenmediğini kontrol etmek |
| **Alternatifler** | (a) `systemctl is-active rsyslog`, (b) süreç varlığı (`pgrep rsyslogd`), (c) uçtan uca test mesajı gönderip dosyada aramak |
| **Gerekçe** | Aşağıda. |

**(a) `systemctl is-active`** — lab sırasında bu yaklaşımın **yetersiz olduğu deneysel olarak görüldü.** `systemctl stop rsyslog` komutu servisi durdurdu, ancak `syslog.socket` birimi onu anında yeniden tetikledi:

```
Stopping 'rsyslog.service', but its triggering units are still active: syslog.socket
```

Collector kesintisiz çalışmaya devam etti. Tersi de mümkündür: servis "active" görünürken belirli bir girdi modülü yüklenememiş olabilir. Servis durumu, servisin **işini yapıp yapmadığını** göstermiyor.

**(b) Süreç varlığı** — aynı zaafın daha zayıf hali. Süreç ayakta ama dinlemiyor olabilir.

**(c) Uçtan uca test mesajı** — en güçlü kontrol olurdu: test mesajı gönderip dosyada görünmesini beklemek, yazma yolunu da doğrular. Seçilmedi çünkü (i) ölçüm dosyasına yapay kayıtlar karışır ve kayıp sayımını bozar, (ii) her kontrolde disk yazması gerektirir, (iii) zaman aşımı yönetimi karmaşıklaşır. Üretimde ayrı bir kontrol dosyasıyla değerlendirilebilir.

Port kontrolü, karmaşıklık ve güvenilirlik arasında makul denge sağlıyor. **Sınırı bilinçli olarak kabul edildi:** rsyslog dinliyor ama diske yazamıyorsa bu kontrol arızayı görmez.

### 4.8 weight -60 vs FAULT durumu

| | |
|---|---|
| **Seçilen** | `weight -60` (öncelik düşürme) |
| **Alternatif** | Ağırlıksız `track_script` — başarısızlıkta node FAULT durumuna geçer |
| **Gerekçe** | Ağırlık kullanımı, geçişi **öncelik aritmetiği** üzerinden yürütüyor: 150 − 60 = 90 < 100. Bu iki avantaj sağlıyor: (i) davranış hesaplanabilir ve config okunarak öngörülebilir, (ii) `rise` eşiği sağlandığında öncelik kendiliğinden geri yükseliyor ve **otomatik failback** çalışıyor. FAULT durumu daha keskin bir kesme sağlar ama geri dönüş davranışı daha az esnektir. |

### 4.9 fall 2 / rise 2 / interval 2

| | |
|---|---|
| **Seçilen** | 2 saniyede bir kontrol, 2 ardışık başarısızlıkta düşür, 2 ardışık başarıda yükselt (Faz 1) |
| **Alternatifler** | `fall 1` (ilk hatada tepki), daha uzun interval |
| **Gerekçe** | `fall 1`, tek bir geçici hatada (yük altında yavaş yanıt, kısa süreli kilitlenme) gereksiz failover tetikler. `fall 2`, en kötü ihtimalle 4 saniyelik tespit gecikmesi karşılığında bu riski azaltıyor. `rise 2` aynı mantığı geri dönüş için uyguluyor — servis bir kez cevap verdi diye VIP'i geri almak, kararsız bir servis varsa gidip gelmelere (flapping) yol açar. Ölçülen tespit süresi 2 saniye çıktı. |

### 4.10 IPVS kullanılmadı

Bu fazın modeli **tek aktif collector**: biri VIP'i taşır, diğeri bekler. IPVS yük dağıtımı için tasarlanmış bir katman ve bu modelde işlevi yok.

Karar tamamen kapatılmadı: birden fazla collector'a eşzamanlı dağıtım gerekip gerekmediği, HA sorusundan bağımsız olarak **ingestion hacmiyle** ilgili. Hacim tahmini netleştiğinde yeniden değerlendirilebilir.

### 4.11 Script güvenliği

`enable_script_security` ve `script_user root` tanımlandı. Keepalived, root olmayan bir kullanıcının yazabildiği dizindeki scriptleri çalıştırmayı reddediyor; script `/usr/local/bin` altında ve `root:root` sahipliğinde, `755` izinli.

---

## 5. Ölçüm altyapısı

### 5.1 Log kaynağı: numaralı generator

| | |
|---|---|
| **Seçilen** | Artan `SEQ` numarası ve gönderim zaman damgası taşıyan özel bir üretici |
| **Alternatifler** | Gerçek firewall logu, `logger` komutu, hazır syslog yük test araçları |
| **Gerekçe** | Aşağıda. |

Kayıp ölçmenin ön koşulu, hangi mesajın eksik olduğunu bilmektir. Gerçek cihaz logu bunu vermez: akış düzensizdir, hız değişkendir, mesajlar numaralı değildir. Bu, Faz 2A'da OPNsense eklendiğinde **gözlemle de doğrulandı** — akan kayıtların büyük kısmı gürültüydü (donanım hataları, arayüz sorguları, engellenmiş multicast) ve sayılabilir bir yapıya sahip değildi.

Her mesaj kendi **gönderim zaman damgasını** taşıyor. Böylece kesinti süresi "kayıp sayısı ÷ varsayılan hız" tahminiyle değil, kaybolan aralığın uçlarındaki gerçek damgalardan hesaplanıyor. Gönderim hızındaki dalgalanma ölçümü etkilemiyor.

Hazır yük test araçları hacim üretir ama sıra takibi sunmaz.

### 5.2 İki bağımsız ölçüm yöntemi

Sonuçlar birbirinden bağımsız iki kaynaktan doğrulandı:

| Yöntem | Ne ölçüyor |
|---|---|
| SEQ boşluk analizi | Uygulama seviyesinde kaç mesaj kayboldu |
| `tcpdump -tttt proto 112` | Protokol seviyesinde geçiş ne kadar sürdü |

Bu ayrım kritik çıktı: bir senaryoda uygulama kaybı (38 mesaj ≈ 4.2 sn), protokol kesintisinden (3.61 sn) fazlaydı. Aradaki fark, collector'ın alıp da diske yazamadan öldüğü tampon içeriğiydi. Tek bir ölçüm yöntemiyle bu ayrım görülemezdi.

### 5.3 Kontrol koşusu (baseline)

Her arıza senaryosundan önce, VIP devre dışıyken node'lar doğrudan hedeflenerek kayıpsız iletim doğrulandı. Gerekçe: baseline'da kayıp varsa, sonraki ölçümlerde görülen kaybın failover'dan mı yoksa hattın kendisinden mi geldiği ayırt edilemez.

### 5.4 Sıfırlama aracı

Koşular arasında log dosyası `truncate` ile **yerinde** sıfırlanıyor, silinip yeniden oluşturulmuyor. Gerekçe: rsyslog dosyayı açık tutuyor; dosya silinirse elindeki tanıtıcı silinmiş inode'a bakmaya devam eder, mesajlar oraya yazılır ve yeni dosya boş görünür. Hata da üretmez. (Aynı mekanizma, logrotate'in `copytruncate` yerine `create` kullanması durumunda üretimde de karşımıza çıkar.)

---

## 6. Ağ izolasyonu (host ve fiziksel ağ)

Lab, host makinenin bağlı olduğu fiziksel ağı hiçbir şekilde etkilemeyecek biçimde tasarlandı; ağ izolasyonu tasarımın ayrı bir başlığı olarak ele alındı.

**External sanal switch kullanılmadı.** Hyper-V'de yalnızca External tipi fiziksel NIC'e köprülenir. OPNsense'in LAN arayüzünde DHCP sunucusu çalışıyor; External bir switch üzerinden fiziksel ağa yayın yapması, o ağdaki cihazlara IP dağıtmasına ve kesintiye yol açardı.

**Host'ta önceden var olan bir External switch** varsa lab VM'lerinin hiçbiri ona bağlanmamalı; yeni adaptör eklenirken switch seçiminin her seferinde kontrol edilmesi gereken bir risk noktası olarak not edildi.

**Adres çakışması kontrol edildi:** OPNsense LAN'ı `192.168.1.0/24`, host'un fiziksel ağıyla çakışmıyor. Çakışsaydı host'ta rota çakışması oluşur ve fiziksel ağdaki kaynaklara erişim bozulurdu.

**Dış dünyaya tek temas noktası** her VM'in `Default Switch` üzerindeki NAT arayüzü — paket yönetimi ve güncelleme için giden bağlantı. Bu, köprüleme değil; içeriden dışarıya yönlü ve yayın trafiği geçirmiyor.

Kurgu, gerekirse OPNsense VM'i tek adımda kaldırılabilecek şekilde bağımsız tutuldu.

---

## 7. OPNsense entegrasyonu (Faz 2A)

### 7.1 Router değil, log kaynağı

| | |
|---|---|
| **Seçilen** | OPNsense yalnızca syslog üreten bir cihaz olarak konumlandırıldı |
| **Alternatif** | Tam işlevli ağ geçidi: WAN–LAN yönlendirme, NAT, kural yazımı, gerçek trafik logu |
| **Gerekçe** | Ölçüm zaten generator ile yapılıyor; gerçek trafik logu ölçüme katkı sağlamıyor. Tam yönlendirici kurgusu arayüz atama, NAT ve kural yönetimi gerektiriyor ve daha önceki denemede önemli zaman kaybına yol açmıştı. Cihazın kendi sistem, kimlik doğrulama ve firewall logları, syslog akışını ve failover davranışını göstermek için yeterli. |

### 7.2 Üç arayüz

| Arayüz | Switch | Rol |
|---|---|---|
| WAN (hn0) | Default Switch (NAT) | Paket güncellemeleri |
| LAN (hn1) | LabLAN (Private) | Korumalı ağ, DHCP burada |
| MGMT (hn2) | LabInternal (Internal) | `10.10.10.60`, syslog gönderimi |

Yönetim/syslog trafiğinin ayrı bir arayüzde olması bilinçli: log akışı, korumalı ağın trafiğinden bağımsız bir yolda ilerliyor.

### 7.3 Statik MAC adresleriyle arayüz eşleme

| | |
|---|---|
| **Seçilen** | Her adaptöre elle MAC atandı (`...AA:01:00 / :01 / :02`) |
| **Alternatifler** | Dinamik MAC + OPNsense'in otomatik algılaması (`a` seçeneği) |
| **Gerekçe** | Otomatik algılama, kablonun fiziksel olarak takılıp çıkarılmasını isteyerek çalışır; sanal ortamda güvenilir değil. Dinamik MAC'ler VM ilk başlatılana kadar atanmıyor ve rastgele değerler karşılaştırmayı zorlaştırıyor. Sıralı statik MAC'lerle, kurulum ekranındaki arayüz listesi doğrudan okunabilir hale geldi. |

### 7.4 Syslog hedefi olarak VIP

Hedef `10.10.10.50` (VIP), node adreslerinden biri değil. Bütün mimarinin amacı bu: cihaz tek bir adres tanır, arkasındaki aktif collector'ın hangisi olduğuyla ilgilenmez, failover sırasında hiçbir yapılandırma değişikliği gerekmez.

Doğrulandı: col-A kapatıldığında OPNsense kendi loglarına VIP'in MAC adresinin değiştiğini yazdı (`hostwatch: changed ethernet address host 10.10.10.50 moved from ... to ...`), akış kesintisiz col-B'ye devam etti.

---

## 8. Bilinçli olarak kapsam dışı bırakılanlar (Faz 1 itibarıyla)

| Konu | Neden bu fazda değil |
|---|---|
| TCP / TLS transport | Sonraki fazda aynı ölçüm tezgâhıyla UDP ile karşılaştırmalı olarak koşuldu (rapor 7.2) |
| Disk buffer / kuyruk ayarları | Faz 1'de tampon kaybı **ölçüldü** (~5 mesaj); Faz 2B'de fsync ile ele alındı (rapor 7.4) |
| CEF normalizasyonu | Maliyet kararıyla bağlantılı (`CommonSecurityLog` Basic katmanını destekliyor, `Syslog` desteklemiyor); gerçek log kaynağı devreye girdikten sonra anlamlı |
| Azure Arc + AMA + Sentinel | Azure ortamı gerektiriyor |
| HAProxy | Bkz. 4.1(b) — Keepalived'in yerine geçmiyor, üstüne katman ekliyor |
| IPVS | Bkz. 4.10 — tek aktif collector modelinde işlevi yok |

---

## 9. Özet

Kararların ortak mantığı üç ilkeye dayanıyor:

1. **Ölçülebilirlik.** Log kaynağından sıfırlama aracına kadar her seçim, kaybın sayılabilir kalmasına göre yapıldı.
2. **Değişken sayısını azaltmak.** LVM'siz disk, tek netplan dosyası, ayrıştırılmamış şablon, router olmayan firewall — her biri hata ayıklamada bir belirsizlik kaynağını ortadan kaldırıyor.
3. **Host ve fiziksel ağa sıfır etki.** Köprülenmiş arayüz yok; her ağ segmenti host sınırının içinde.

Ölçüm sonuçları ve dört senaryonun karşılaştırması ayrı dokümanda.
