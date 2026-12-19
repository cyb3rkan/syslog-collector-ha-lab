# rsyslog notlari

Kurulum (iki node'da):

```bash
sudo apt install rsyslog-gnutls
sudo mkdir -p /var/log/lab
sudo install -o syslog -g adm -m 640 /dev/null /var/log/lab/received.log
sudo install -o syslog -g adm -m 640 /dev/null /var/log/lab/alarms.log
sudo cp 10-lab-collector.conf /etc/rsyslog.d/
sudo rsyslogd -N1
sudo systemctl restart rsyslog
```

Dikkat edilecekler (lab'da yasanan sorunlar):

- `received.log` root'a aitse omfile kendini askiya alir ve sessizce yazmayi birakir. Dosya `syslog:adm` olmali.
- Log dosyasini silip yeniden olusturmak yerine `truncate -s 0` ile sifirlayin. Silinirse rsyslog acik tuttugu eski inode'a yazmaya devam eder, yeni dosya bos kalir.
- `systemctl stop rsyslog` tek basina yetmez; `syslog.socket` servisi geri tetikler. Testte `systemctl stop syslog.socket rsyslog.service` kullanin.
- Sert kapatmadan sonra dosyada NUL byte kalabilir; `grep -a` kullanin.
- Ilk surumdeki `$inputname` filtresi calismadi; girisleri ruleset'e baglamak hem daha temiz hem dogru calisti.
