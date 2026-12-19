# SIEM Maliyet Optimizasyonu ve Hacim Patlaması Senaryosu

**Tarih:** 29 Temmuz 2026
**Durum:** Araştırma notu ve proje çerçevesi — maliyet tarafı ölçülmedi. Aşama A–C için ilk lab denemeleri en sondaki ekte (deneysel).
**İlgili çalışma:** [Keepalived HA lab raporu](keepalived-ha-lab-raporu.md), [collector otomasyon raporu](collector-otomasyon-raporu.md)

---

## 1. Problem

İki ayrı ama bağlantılı soru var.

**1.1 Genel maliyet optimizasyonu.** Bulut tabanlı bir SIEM'de fatura büyük ölçüde ingestion hacmine bağlı. Tespit kapsamını daraltmadan hacmi nasıl düşürürsün?

**1.2 Hacim patlaması.** Günde ortalama 10 GB log üreten bir cihaz aniden 100 GB üretmeye başlıyor. Sebep ya bir yazılım arızası (sonsuz döngüye giren bir süreç) ya da bir siber saldırı. Fazladan 90 GB'ı **kaybetmeden**, ama SIEM'e de **yüksek maliyet yansıtmadan** forensic analiz nasıl yapılır?

(10 GB / 100 GB rakamları senaryonun varsayımıdır, ölçüm değildir.)

İkinci soru, bulut SIEM'lerde EDoS (Economic Denial of Sustainability) sınıfına giren bir riski tarif ediyor: saldırgan sistemi düşürmez, **faturayı** yükseltir. Hizmeti kesmek yerine bütçeyi tüketerek aynı sonuca ulaşır.

---

## 2. Maliyet modelinin anatomisi

Ödenen kalemler tek bir "GB başına fiyat"tan ibaret değil:

| Kalem | Ne zaman oluşur |
|---|---|
| Ingestion | Veri çalışma alanına yazılırken, GB başına |
| Saklama | Etkileşimli saklama süresi dolduktan sonra, GB-ay başına |
| Sorgu / arama işi | Ucuz katmanlarda sorgu, **taranan** veri hacmine göre ücretlendirilir |
| Geri yükleme | Soğuk katmandan sıcak katmana çekilen veri için |

Bu yapının doğrudan sonucu: **ucuz katmana atmak, sorunu tamamen çözmez.** Ucuz katmanda saklamak ucuzdur, ama o veriyi sık sorgularsan tarama ücreti birikir. Yani optimizasyon, "her şeyi ucuza at" değil, **erişim sıklığına göre yerleştir**.

### 2.1 Katmanlar

| Katman | Kullanım | Kısıt |
|---|---|---|
| **Analytics** | Gerçek zamanlı tespit, zamanlanmış kurallar, panolar | En pahalı |
| **Basic** | Etkileşimli sorgu, olay araştırması | Zamanlanmış analitik kural çalıştırılamaz; sorgu penceresi sınırlı |
| **Auxiliary / Data lake** | Uzun süreli saklama, forensic, uyumluluk | Etkileşimli sorgu yok; asenkron arama işleri gerekir; alarm kurulamaz |

Bir tablonun katmanı, o tablonun **bir tespit kuralı tarafından kullanılıp kullanılmadığına** göre belirlenir. Aktif bir kural tarafından okunan tablo Analytics'te kalmak zorundadır.

---

## 3. Optimizasyon kaldıraçları

Etki sırasına göre:

### 3.1 Kaynakta filtreleme
En ucuz GB, hiç gönderilmeyendir. Firewall/switch tarafında ve collector üzerinde, güvenlik değeri olmayan olaylar daha yola çıkmadan elenir. Bu lab'da collector katmanı zaten elimizde — rsyslog kuralları bu filtrelemeyi SIEM'e ulaşmadan yapabilir.

**Ayrıca:** collector otomasyon çalışmasında gözlendiği üzere, alarm akışının veri akışına karışması (labwatch alarmlarının ölçüm dosyasına düşmesi) hem hacmi hem de maliyet hesabını bozar. Alarm ve veri akışları ayrı hedeflere yazılmalıdır.

### 3.2 Ingestion sırasında dönüştürme
Veri yazılmadan önce sütun budama ve satır filtreleme. Gereksiz sütunları düşürmek, satır sayısını azaltmadan hacmi düşürür. Kritik nokta: sorgu ile filtrelemek maliyeti düşürmez, çünkü ücret veri yazılırken alınmıştır.

### 3.3 Tablo bazında katman ataması
Her tablo tek tek değerlendirilir. Yüksek hacimli, düşük tespit değerli kaynaklar (firewall akış logları, DNS sorguları, proxy) soğuk katmana; kimlik, uç nokta ve tehdit istihbaratı verisi Analytics'te.

Melez desen: aynı kaynağın **özet/seçili** kısmı Analytics'e, **tam ham** hali soğuk katmana.

### 3.4 Özetleme
Tespit için ham kayıt gerekmeyen durumlarda, collector veya SIEM tarafında toplulaştırılmış özet üretilir. "Şu IP'den saatte kaç başarısız giriş" bilgisi, o saatteki her denemenin ham kaydından çok daha küçüktür ve çoğu tespit kuralı için yeterlidir.

### 3.5 Taahhüt katmanı
Belirli bir günlük hacmin üzerinde, sabit taahhüt fiyatlandırması kullandıkça-öde modelinden ucuzdur. Bu bir hacim azaltma yöntemi değil, birim fiyat indirimidir; önce 3.1–3.4 uygulanmalı, taahhüt **kalan** hacme göre seçilmelidir.

---

## 4. Hacim patlaması senaryosu

### 4.1 Neden "günlük üst sınır" yanlış cevap

Microsoft'un kendi dokümantasyonu, günlük üst sınırın maliyet düşürme aracı olarak kullanılmamasını, yalnızca beklenmedik artışlara karşı emniyet supabı olarak görülmesini söylüyor. Sınıra ulaşıldığında **veri toplama durur**.

Senaryomuzda bu, tam olarak istemediğimiz sonucu üretir: 90 GB'lık fazlalık ya kaybolur ya da o gün içindeki *diğer tüm* kaynaklar da susar. Üstelik hacim patlaması bir saldırıdan kaynaklanıyorsa, körleşme tam da saldırı anında gerçekleşir.

Üst sınır yine de yapılandırılmalıdır — ama **son savunma hattı** olarak, birincil mekanizma olarak değil.

### 4.2 Ayırt etmek: arıza mı, saldırı mı?

Bu ayrım cevabı belirler, çünkü iki durum **zıt** müdahale gerektirir:

| | Arıza (döngüye giren süreç) | Saldırı |
|---|---|---|
| Log içeriği | Tekrarlayan, düşük çeşitlilik | Çeşitli, yeni kaynak IP'leri, yeni desenler |
| Doğru müdahale | Kaynağı sustur, fazlalığı **atmak makul** | Kaynağı **asla susturma**, hepsini sakla |
| Forensic değeri | Düşük | Yüksek |

Otomatik bir "hacim aşımında kaynağı kes" kuralı, saldırı durumunda saldırganın işini görür. Bu yüzden hacim eşiği aşıldığında sistemin ilk yapması gereken şey **kesmek değil, sınıflandırmak** olmalıdır.

Ayırt etmeye yarayan sinyaller — collector katmanında hesaplanabilir:
- Benzersiz kaynak IP / toplam kayıt oranı
- Mesaj gövdesi çeşitliliği (tekrar eden şablon oranı)
- Facility/severity dağılımının normalden sapması
- Artışın profili: bir anda dik sıçrama (arıza) mı, kademeli tırmanış (tarama/saldırı) mı

### 4.3 Önerilen mimari — collector katmanı merkezli

Bu senaryonun çözümü SIEM tarafında değil, **collector katmanında** kuruluyor. Bu lab'da o katman zaten var.

```
firewall ──► VIP (collector çifti)
                 │
                 ├─► [1] güvenlik değeri yüksek alt küme ──► SIEM Analytics
                 │        (hız sınırlı, öngörülebilir hacim)
                 │
                 ├─► [2] tam ham akış ──► yerel disk kuyruğu / nesne depolama
                 │        (ucuz, indekssiz, forensic için)
                 │
                 └─► [3] hacim/çeşitlilik ölçümü ──► anomali alarmı
```

**[1] Seçici ve hız sınırlı gönderim.** Collector, SIEM'e giden akışa üst sınır uygular. Patlama anında SIEM'e giden hacim öngörülebilir kalır.

**[2] Tam ham akış kaybedilmez.** Fazlalık yerel diske veya ucuz nesne depolamaya yazılır. Ham syslog sıkıştırılabilir bir formattır; ne kadar küçüldüğü ölçülmedi (Aşama E). Bu, "kaybetmeden ama pahalıya sokmadan" sorusunun asıl cevabıdır.

**[3] Anomali collector'da tespit edilir.** SIEM'in faturasına yansımadan, kaynağa en yakın noktada. Collector zaten mesajları sayıyor — hacim ve çeşitlilik metriği üretmek ek maliyet gerektirmiyor.

Bu tasarımın avantajı, karar noktasının **ücretin oluştuğu yerden önce** olmasıdır. SIEM tarafında yapılan her filtreleme, ücret ödendikten sonra yapılır.

### 4.4 Forensic analiz yolu

Fazlalık ham olarak elde tutulduktan sonra üç seçenek var, maliyet sırasına göre:

1. **Yerinde analiz.** Ham syslog, collector üzerinde veya bir analiz makinesinde standart araçlarla taranabilir. SIEM'e hiç girmez, ingestion maliyeti sıfırdır. Zaman aralığı ve IOC belliyse en ucuz yol budur.

2. **Soğuk katmana yükleyip arama işi.** Ham veri Auxiliary/data lake katmanına yazılır, asenkron arama işleriyle sorgulanır. Ücret taranan hacme göre oluşur; hedefli sorgularda makul kalır.

3. **Geri yükleme.** Yalnızca **daraltılmış** zaman aralığı Analytics katmanına geri yüklenir ve tam KQL ile incelenir. Geri yüklenen tablo `_RST` sonekiyle oluşur ve iş bitince silinmelidir.

Pratik akış: önce (1) veya (2) ile olayın zaman penceresini daralt, sonra yalnızca o pencereyi (3) ile sıcak katmana çek. 90 GB'ın tamamını Analytics'e sokmak hiçbir aşamada gerekmez.

---

## 5. Projeleştirme — lab'da nasıl gösterilir

Mevcut lab bu senaryoyu ölçmeye uygun. Önerilen aşamalar:

| Aşama | İçerik | Çıktı |
|---|---|---|
| A | Hacim/çeşitlilik metriği üreten collector eklentisi | Dakikalık hacim, benzersiz kaynak oranı, tekrar oranı |
| B | Anomali tespiti: temel çizgiye göre sapma | Eşik aşımında alarm, `labwatch` deseniyle uyumlu |
| C | Sınıflandırma: arıza mı saldırı mı | Karar tablosu ve doğruluk ölçümü |
| D | Hız sınırlama + tam akışın diske ayrılması | Patlama sırasında SIEM'e giden hacim ölçülür |
| E | Sıkıştırma oranı ölçümü | Ham syslog gerçekte kaç GB yer kaplıyor |
| F | Forensic tatbikatı | Bilinen bir IOC'yi ham arşivden bulma süresi |

`gen.ps1` zaten `-Burst` moduyla ani hacim üretebiliyor; patlama senaryosunu üretmek için ek araç gerekmiyor. Sınıflandırma testinde iki farklı yük üretilmesi gerekir: tekrarlayan tek desen (arıza) ve çeşitli kaynaklardan gelen değişken içerik (saldırı). Bunlar için `gen-varied.ps1` ve `gen-scan.ps1` eklendi.

---

## 6. Doğrulanması gerekenler

**Fiyat rakamları.** Araştırmada bulunan kaynaklar arasında ciddi tutarsızlık var (Auxiliary katmanı için GB başına 0.19–0.50 USD, Analytics için 2.46–4.30 USD aralığında farklı değerler). Bunlar kaynaklardan derlenmiş değerlerdir, ölçüm değildir; bölgeye ve tarihe göre değiştiği için resmî fiyatlandırma sayfasından, kullanılacak bölge için doğrulanmalıdır. Bu dokümanda kararlar **oranlar** üzerinden kuruldu, mutlak rakamlar üzerinden değil.

**Katman isimlendirmesi geçiş halinde.** Auxiliary Logs, Basic Logs, arşiv ve yeni data lake katmanı arasındaki ilişki son dönemde değişti; bazı kaynaklar bu terimleri birbirinin yerine kullanıyor. Ayrıca mevcut bir çalışma alanı data lake'e geçtiğinde arama işi, sorgu ve uzun süreli saklama faturalandırmasının yeni ölçümlere taşındığı belirtiliyor — bu, maliyeti artırabilir. Gerçek bir Azure ortamında doğrulanmalı.

**Ham veri sıkıştırma oranı.** Fazlalığın gerçekte ne kadar yer kapladığı ölçülmedi. Aşama E bunu üretecek.

**Ücretsiz tablolar.** Bazı tabloların ingestion ücretine tabi olmadığı belirtiliyor; hangi kayıtların faturalandığı `_IsBillable` alanından okunabiliyor. Kendi ortamında hangi tabloların bu kapsamda olduğu kontrol edilmeli.

---

## 7. Sonraki adım

Aşama A ve B, Azure erişimi gerektirmiyor ve mevcut lab'da doğrudan yapılabilir. Aşama D ve E de yerel. Yalnızca gerçek maliyet doğrulaması Azure ortamına bağlı.

Öneri: A–E arasını lab'da tamamlayıp ölçümlerle desteklenmiş bir tasarım çıkarmak, Azure ortamında ise yalnızca fiyat doğrulaması ve gerçek ingestion testi yapmak.

---

## Ek: Aşama A–C ilk lab denemeleri (deneysel)

`scripts/collector/labmetrics` dakikalık hacim, benzersiz kaynak ve şablon tekrar oranını hesaplayıp temel çizgiye göre ORTA / KRİTİK sınıflandırması yapar. Sonuçlar ön denemedir, doğruluk ölçümü değildir.

| Deneme | Yük | Sonuç | Değerlendirme |
|---|---|---|---|
| Temel çizgi | Normal akış | Medyan 550 msj/dk | — |
| Arıza benzeri | `gen.ps1 -Burst 20000` | ORTA (arıza benzeri) | Doğru |
| Çeşitli içerik | `gen-varied.ps1` | KRİTİK, tekrar eden şablon oranı %3 | Doğru |
| Tarama (v1) | `gen-scan.ps1` | ORTA | **Yanlış** — v1 kaynak IP'yi paketin geldiği adresten okuyordu; tarama tek bir göndericiden geldiği için çeşitlilik görünmedi |
| Tarama (v2) | `gen-scan.ps1` | — | **Doğrulanmadı.** v2 kaynak IP'leri mesaj gövdesinden çıkarıyor; test sonucu alınmadı |

Bu nedenle `labmetrics` repoda **deneysel** olarak işaretlidir.

---

## Kaynaklar

- Azure Monitor — günlük üst sınır: https://learn.microsoft.com/en-us/azure/azure-monitor/logs/daily-cap
- Azure Monitor — maliyet hesaplama: https://learn.microsoft.com/en-us/azure/azure-monitor/logs/cost-logs
- Microsoft Sentinel — büyük veri kümelerinde arama ve geri yükleme: https://learn.microsoft.com/en-us/azure/sentinel/investigate-large-datasets
- Microsoft Sentinel — data lake genel bakış: https://learn.microsoft.com/en-us/azure/sentinel/datalake/sentinel-lake-overview
- Microsoft Sentinel fiyatlandırma: https://www.microsoft.com/en-us/security/pricing/microsoft-sentinel/
- Auxiliary Logs genel kullanıma sunulması ve fiyat değişikliği: https://techcommunity.microsoft.com/blog/azureobservabilityblog/general-availability-of-auxiliary-logs-and-reduced-pricing/4439460
- Ingestion maliyet sıçraması tespiti (anomali tabanlı playbook): https://techcommunity.microsoft.com/blog/microsoftsentinelblog/ingestion-cost-spike-detection-playbook/2591301
