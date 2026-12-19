# TLS (6514/tcp)

1. `sertifika-uret.sh` ile CA ve iki sunucu sertifikasini uretin.
2. Her node'a kendi dosyalarini kopyalayin (ornek: `scp lab-ca.crt col-b.crt col-b.key user@10.10.10.21:/tmp/`).
3. Node uzerinde:

```bash
sudo apt install rsyslog-gnutls
sudo mkdir -p /etc/rsyslog.d/tls
sudo cp /tmp/lab-ca.crt /tmp/col-a.crt /tmp/col-a.key /etc/rsyslog.d/tls/
sudo chown root:syslog /etc/rsyslog.d/tls/*
sudo chmod 640 /etc/rsyslog.d/tls/*
sudo systemctl restart rsyslog
```

Dizin `/etc/rsyslog.d/tls` olmali. Ilk denemede `/etc/rsyslog-tls` kullanildi ve
rsyslog "Permission denied" verdi; sebep dosya izinleri degil AppArmor'du
(`dmesg` icinde `apparmor="DENIED"`).

## Dogrulama

```bash
# Basarili olmali (exit=0)
openssl s_client -connect 10.10.10.50:6514 -CAfile lab-ca.crt \
  -verify_ip 10.10.10.50 -verify_return_error </dev/null; echo "exit=$?"

# Negatif test: SAN'da olmayan IP ile dogrulama basarisiz olmali
openssl s_client -connect 10.10.10.50:6514 -CAfile lab-ca.crt \
  -verify_ip 10.10.10.99 -verify_return_error </dev/null; echo "exit=$?"
```

Sonucu cikis kodundan okuyun. `Verify return code: 0 (ok)` satiri isim/IP
eslesme hatalarini yansitmayabiliyor.

Lab'da `authMode="anon"` kullanildi (istemci sunucuyu dogruluyor, sunucu istemciyi
dogrulamiyor). Uretimde istemci sertifikasi ile karsilikli dogrulama dusunulmeli.
