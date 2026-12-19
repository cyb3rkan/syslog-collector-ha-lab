#!/bin/bash
# Lab icin kendi CA'si ve her collector icin sunucu sertifikasi uretir.
# Uretilen anahtar ve sertifikalar bu repoya EKLENMEZ (.gitignore).
#
# Onemli tasarim noktasi: her sertifikanin SAN alaninda hem node IP'si hem VIP var.
# Boylece failover sonrasi istemci CN=col-b sertifikasini gordugunde de
# 10.10.10.50 adresi icin dogrulama basarili olur.
set -euo pipefail
OUT=${1:-./tls-out}
mkdir -p "$OUT"; cd "$OUT"

# CA
openssl genrsa -out lab-ca.key 2048
openssl req -x509 -new -nodes -key lab-ca.key -sha256 -days 365 -subj "/CN=LabCA" -out lab-ca.crt

make_node() {   # make_node <ad> <node-ip>
    local n=$1 ip=$2
    openssl genrsa -out "$n.key" 2048
    openssl req -new -key "$n.key" -subj "/CN=$n" -out "$n.csr"
    cat > "$n.ext" <<EXT
subjectAltName = DNS:$n, IP:$ip, IP:10.10.10.50
extendedKeyUsage = serverAuth
EXT
    openssl x509 -req -in "$n.csr" -CA lab-ca.crt -CAkey lab-ca.key -CAcreateserial \
        -out "$n.crt" -days 365 -sha256 -extfile "$n.ext"
}

make_node col-a 10.10.10.20
make_node col-b 10.10.10.21
echo "Uretildi: $(pwd)"
