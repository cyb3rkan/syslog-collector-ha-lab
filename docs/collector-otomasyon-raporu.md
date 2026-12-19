# Collector Servis Otomasyonu — Tasarım, Doğrulama ve Ölçüm

**Tarih:** 29 Temmuz 2026
**Kapsam:** Syslog collector katmanında servis arızalarının otomatik tespiti, koşullu onarımı ve alarmlanması
**İlgili çalışma:** [Keepalived HA lab raporu](keepalived-ha-lab-raporu.md) (aynı lab ortamı, aynı ölçüm araçları)

---

## 1. Problem

Hedef: makine çökmediğinde ancak rsyslog (ileride AMA) servisi hata verdiğinde servisi otomatik olarak yeniden başlatan, yaygın hatalara göre otomatik aksiyon alan bir otomasyon scripti.

Tasarıma başlarken şu soru soruldu: her hatada yeniden başlatmak, asıl sorunu maskeleyip veri kaybını sürekli hale getirmez mi?

Bu sorunun cevabı tasarım ilkesini belirledi: **her durumda alarm üretilir; amaç sistemi çalışır halde tutmaktır.** Yeniden başlatmayla çözülemeyecek durumlar KRİTİK seviyede alarmlanır, otomatik çözülebilecekler ORTA seviyede kalır.

Bu, tasarımın iki eksenini belirledi: **alarm koşulsuz, aksiyon koşullu.**

---

## 2. Katman ayrımı

Sistemde artık iki bağımsız savunma katmanı var ve karıştırılmamalıdır:

| Katman | Bileşen | Periyot | Görevi |
|---|---|---|---|
| **Devretme** | Keepalived `track_script` | 1 sn | Arızalı node'u trafikten çıkarır (VIP'i taşır) |
| **Onarma** | `labwatch` | 30 sn | Arızalı servisi ayağa kaldırır, yedekliliği geri getirir |

Devretme katmanı hızlı olmak zorundadır çünkü kesinti süresini o belirler. Onarma katmanı hızlı olmak zorunda değildir çünkü trafik zaten yedeğe taşınmıştır; onun işi **yedeksiz kalma süresini** kısaltmaktır.

Bu ayrım, `labwatch`'ın 30 saniyelik periyodunu makul kılar.

---

## 3. Tasarım kararları

### 3.1 Engelleyici kontroller

Script, herhangi bir onarım denemesinden **önce**, yeniden başlatmanın çözemeyeceği kusurları arar. Biri varsa KRİTİK alarm üretir ve **aksiyonu bloke eder**.

| Kontrol | Neden restart çözmez |
|---|---|
| `/var/log` doluluk ≥ %90 | Yer açılmadan yazma başarısız olmaya devam eder |
| `rsyslogd -N1` başarısız | Hatalı yapılandırmayla servis açılmaz |
| `received.log` sahibi `syslog` değil | `omfile` yazamaz, eylem askıya alınır |
| Son 5 dk içinde rsyslogd için AppArmor DENIED | Erişim politikası düzeltilmeden tekrarlar |
| Sertifika 7 gün içinde doluyor / okunamıyor | Yeniden başlatma sertifika tarihini değiştirmez |

Bu listenin tamamı, HA lab çalışması sırasında **fiilen yaşanmış** arızalardan çıkarıldı. Örneğin `log_owner` kontrolü, `truncate` ile oluşturulan dosyanın root sahipliğinde kalması sonucu `omfile` eyleminin sessizce askıya alınması olayının karşılığıdır; AppArmor kontrolü ise TLS sertifikalarının profil dışı bir dizinde tutulması sorununun.

### 3.2 Sağlık kontrolleri

Restart ile çözülebilen durumlar ORTA seviyede alarmlanır ve otomatik müdahale edilir:

| Kontrol | Aksiyon |
|---|---|
| `rsyslog` aktif değil | `systemctl start syslog.socket` + `restart rsyslog.service` |
| UDP 514 / TCP 514 / TLS 6514 dinlenmiyor | Aynı |
| Son 2 dk içinde `omfile suspended` kaydı | Aynı |
| `keepalived` aktif değil | `restart keepalived` |

Socket'in de başlatılması bilinçlidir: `systemd`'de `syslog.socket` servisi tetiklediği için yalnızca servisi durdurmak yetmez, yalnızca servisi başlatmak da bazı durumlarda eksik kalır.

### 3.3 Flap koruması

Aynı pencerede tekrarlayan müdahale, arızayı gizleyerek veri kaybını kalıcı hale getirebilir. Bu nedenle:

- Varsayılan: **1 saat içinde en fazla 3 müdahale**
- Limit aşılırsa müdahale durur, alarm KRİTİK'e yükselir: `flapping ... otomatik mudahale DURDURULDU, elle inceleme gerekli`

Bu, "sorunu maskelemesin" endişesinin doğrudan karşılığıdır: script sonsuza kadar yeniden başlatıp arızayı gizleyemez.

### 3.4 Alarmın taşınması

Alarm iki bağımsız yola yazılır:

1. **journald** (`logger -t labwatch`) — rsyslog ölü olsa bile çalışır, çünkü journald ayrı bir süreçtir
2. **Komşu node** — UDP ile doğrudan komşunun node IP'sine

İkincisi kritik bir tasarım kararıdır: bir collector'ın kendi arızasını kendi collector'ına yazması güvenilmezdir. Alarm, arızanın etkilemediği bir yere ulaşmalıdır.

VIP'e değil komşunun **kendi IP'sine** gönderilir — VIP arıza anında zaten karşı tarafa geçmiş olabilir veya hâlâ arızalı node'da olabilir; ikisi de alarmın kaybolmasına yol açar.

### 3.5 Kademeli devreye alma

Script `DRYRUN=1` ile kuruldu: tespit eder, alarm üretir, **müdahale etmez**. Otomatik müdahale ancak tespitin doğruluğu ve yanlış pozitif üretmediği doğrulandıktan sonra açıldı.

Bir sağlık denetçisini ilk sürümünden itibaren müdahale yetkisiyle çalıştırmak, denetlemesi gereken riskin kendisini üretir.

---

## 4. Uygulama

| Bileşen | Konum |
|---|---|
| Script | `/usr/local/bin/labwatch` |
| Ayarlar | `/etc/default/labwatch` |
| Durum (restart sayacı) | `/var/lib/labwatch/restarts` |
| Bağımsız log | `/var/log/lab/labwatch.log` |
| Zamanlayıcı | `labwatch.timer` (30 sn), `labwatch.service` (oneshot) |

Ayar dosyası:

```
LABWATCH_PEER=10.10.10.21     # komşu node IP'si (col-B'de 10.10.10.20)
LABWATCH_DRYRUN=0             # 1 = yalnızca raporla
LABWATCH_MAX_RESTARTS=3
LABWATCH_WINDOW=3600
LABWATCH_DISK_LIMIT=90
LABWATCH_CERT_DAYS=7
```

Alarm satır biçimi ayrıştırılabilir tutuldu, ileride SIEM tarafında kural yazmayı kolaylaştırır:

```
2026-07-29T15:54:26+03:00 host=col-a sev=ORTA code=restart_ok msg="..."
```

---

## 5. Doğrulama

### 5.1 Sağlıklı durumda sessizlik

Her iki node'da `exit=0`, yalnızca bilgi satırı:

```
host=col-a sev=BILGI code=ok msg="saglikli, rol=aktif"
host=col-B sev=BILGI code=ok msg="saglikli, rol=yedek"
```

### 5.2 Arıza tespiti (DRYRUN=1)

`rsyslog` durdurulduğunda:

```
sev=ORTA code=svc_down    msg="rsyslog aktif degil"
sev=ORTA code=port_down   msg="udp/514 dinlenmiyor"
sev=ORTA code=port_down   msg="tcp/514 dinlenmiyor"
sev=ORTA code=port_down   msg="tcp/6514 dinlenmiyor"
sev=ORTA code=dryrun      msg="DRYRUN=1 - mudahale edilmedi"
```

### 5.3 Alarmın komşuya ulaşması

col-A'nın collector'ı kapalıyken üretilen alarmlar **col-B'nin** collector'ında görüldü:

```
<27>labwatch: ... host=col-a sev=ORTA code=svc_down msg="rsyslog aktif degil"
```

Alarm, arızalı node'un kendi log yoluna bağımlı olmadan taşındı.

### 5.4 Engelleyici kontrol — tasarımın asıl testi

Aynı anda hem onarılabilir bir arıza (servis kapalı) hem de restart'ın çözemeyeceği bir kusur (log dosyası sahipliği bozuk) yaratıldı:

```
sev=KRITIK code=log_owner      msg="received.log sahibi 'root', 'syslog' olmali - omfile yazamaz"
sev=ORTA   code=svc_down       msg="rsyslog aktif degil"
sev=ORTA   code=port_down      msg="udp/514 dinlenmiyor"
sev=ORTA   code=port_down      msg="tcp/514 dinlenmiyor"
sev=ORTA   code=port_down      msg="tcp/6514 dinlenmiyor"
sev=KRITIK code=action_blocked msg="ariza var fakat engelleyici kosul mevcut - otomatik mudahale YAPILMADI"
```

Müdahale yapılmadı, alarm KRİTİK'e yükseldi, `dryrun` satırı üretilmedi (engelleyici kontrol ondan önce devreye girdi). Kusur giderildikten sonra `exit=0`.

---

## 6. Ölçüm: otomatik iyileştirmenin bedeli

**Senaryo:** generator VIP'e 600 mesaj (~9 msj/sn), 235. mesaj civarında col-A'nın rsyslog'u durduruldu.
**Yapılandırma:** VRRPv3, `advert_int 0.5`, `track_script interval 1 / fall 2 / rise 2`, `sync="on"`.

| | **İyileştirme kapalı** | **İyileştirme açık** |
|---|---|---|
| col-A aldı | SEQ 1–237 | SEQ 1–235 **ve** 422–600 |
| col-B aldı | SEQ 265–600 | SEQ 262–421 |
| Failover kaybı | 27 | 26 |
| **Failback kaybı** | — | **0** |
| **Toplam kayıp** | **27** | **26** |
| Yedeksiz kalınan süre | koşu boyunca (elle onarıma kadar) | **~21 sn** |

Zaman çizelgesi (iyileştirme açık):

| Saat | Olay |
|---|---|
| 15:54:09 | rsyslog durduruldu, col-A'nın yazdığı son mesaj SEQ 235 |
| 15:54:12 | col-B devraldı, SEQ 262'den itibaren almaya başladı |
| 15:54:26 | `labwatch`: `svc_down` → `restart_ok (1. mudahale)` |
| 15:54:30 | col-A VIP'i geri aldı, SEQ 422'den devam — **boşluksuz** |

**Otomatik iyileştirmenin ölçülebilir bir ek kaybı yok** (26 karşısında 27; fark, tespit penceresinin doğal değişkenliği içinde). Buna karşılık yedeklilik, insan müdahalesi beklenmeden 21 saniyede geri geldi.

---

## 7. Bulgu: failover ile failback simetrik değil

Ölçümün en dikkate değer sonucu, dönüş yönünde **hiç kayıp olmamasıdır.** col-B'nin son mesajı SEQ 421, col-A'nın devraldıktan sonraki ilk mesajı SEQ 422.

| | Failover (col-A → col-B) | Failback (col-B → col-A) |
|---|---|---|
| Devralan node'un collector'ı | Çalışıyor | Çalışıyor |
| **Devreden node'un collector'ı** | **Ölü** | **Çalışıyor** |
| Arızanın tespiti gerekiyor mu | Evet (~2 sn) | Hayır |
| VRRP master-down zamanlayıcısı | Evet (~1.8 sn) | Hayır — öncelik yükselince anında devralınır |
| Ölçülen kayıp | 26 mesaj | **0** |

Arıza yönündeki kayıp, arızayı **fark etme** süresinden doğar. Dönüş yönünde fark edilecek bir arıza yoktur: `labwatch` servisi onarır, `track_script` portları görüp önceliği yükseltir, VIP planlı biçimde devreder ve gratuitous ARP trafiği anında yönlendirir. Her iki uçta da çalışan bir collector bulunduğu için boşluk oluşmaz.

**Pratik sonucu:** `nopreempt` yapılandırmasına gerek yoktur. "Otomatik iyileştirme, bir kesinti yerine iki kesinti üretir" varsayımı bu ölçümde doğrulanmadı.

---

## 8. Öneriler

1. **Otomatik iyileştirme açık kalsın.** Ek kayıp ölçülemedi; yedeklilik dakikalar yerine saniyeler içinde geri geliyor.
2. **Engelleyici kontrol listesi yaşayan bir belge olmalı.** Her yeni arıza tipi, ilk kez elle teşhis edildikten sonra listeye eklenmelidir. Mevcut beş maddenin tamamı bu şekilde ortaya çıktı.
3. **Alarm akışı veri akışından ayrılmalı.** Ölçüm sırasında `labwatch` alarmları collector'ın veri dosyasına karıştı (165 satır / 160 benzersiz mesaj). Üretimde alarmlar ayrı bir hedefe yazılmalıdır; aksi halde alarm hacmi ingestion hacmiyle karışır ve maliyet hesabını bozar. (Repodaki son rsyslog yapılandırması `labwatch` alarmlarını `alarms.log` dosyasına ayırır.)
4. **Flap eşiği ortama göre ayarlanmalı.** 1 saatte 3 müdahale lab için makul; üretimde arıza sıklığı ve bakım pencereleri dikkate alınarak gözden geçirilmelidir.

---

## 9. Açık maddeler

**AMA tarafı.** Azure Monitor Agent bu labda kurulu değil. Aynı desen doğrudan genişletilebilir: `azuremonitoragent` servisinin durumu ORTA seviye/otomatik onarım, DCR yapılandırma hatası ve kimlik doğrulama sorunları KRİTİK/engelleyici sınıfına girer.

**Split-brain tespiti.** İki node'un aynı anda VIP'i taşıması yerel olarak güvenilir biçimde tespit edilemiyor; her node kendini tek MASTER sanar. Üçüncü bir gözlem noktası veya node'lar arası durum paylaşımı gerekir. Bu fazda uygulanmadı.

**Node'lar arası saat sapması.** HA lab çalışmasında iki collector arasında 64 dakikalık sapma gözlendi ve `timedatectl` bunu "senkronize" olarak raporladı. Sapmanın node'lar arası ölçülerek denetlenmesi `labwatch`'a eklenmeli; şu an yok.

**Alarm iletimi güvenilirliği.** Komşuya alarm UDP ile gönderiliyor, teslim garantisi yok. Her iki node aynı anda arızalanırsa alarm yalnızca yerel journald'da kalır. Harici bir hedefe (e-posta, webhook, Sentinel) iletim yapılandırılmadı.

**Yetki.** Script root olarak çalışıyor. Üretimde yalnızca gerekli servisleri yönetebilecek sınırlı bir yetki tanımı (`sudoers` kuralı veya systemd `PolicyKit`) tercih edilmelidir.

---

## Ek: kontrol matrisi

| Kod | Seviye | Aksiyon | Kaynak |
|---|---|---|---|
| `disk_full` | KRİTİK | Bloke | `/var/log` doluluk ≥ eşik |
| `config_invalid` | KRİTİK | Bloke | `rsyslogd -N1` |
| `log_owner` | KRİTİK | Bloke | `stat` sahiplik |
| `apparmor` | KRİTİK | Bloke | `dmesg` DENIED kaydı |
| `cert_expiring` | KRİTİK | Bloke | `openssl x509 -checkend` |
| `action_blocked` | KRİTİK | — | Arıza + engelleyici koşul birlikte |
| `flapping` | KRİTİK | Durdur | Pencere içi müdahale sayısı |
| `restart_failed` | KRİTİK | — | Müdahale sonrası sağlıksız |
| `svc_down` | ORTA | Restart | `systemctl is-active` |
| `port_down` | ORTA | Restart | `ss` dinleyici kontrolü |
| `omfile_suspended` | ORTA | Restart | `journalctl` son 2 dk |
| `keepalived_down` | ORTA | Restart | `systemctl is-active` |
| `peer_unreachable` | ORTA | — | Komşu 514/tcp yanıtsız |
| `restart_ok` | ORTA | — | Müdahale başarılı |
| `dryrun` | ORTA | — | DRYRUN=1, müdahale atlandı |
| `ok` | BİLGİ | — | Bulgu yok |
