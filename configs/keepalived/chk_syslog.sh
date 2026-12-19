#!/bin/bash
# /usr/local/bin/chk_syslog.sh
# Servis adina degil dinlenen portlara bakar: systemd servisi "active" gorunse de
# portlar kapaliysa collector olu sayilir.
ss -lun 'sport = :514'  | grep -q ':514'  || exit 1
ss -lnt 'sport = :514'  | grep -q ':514'  || exit 1
ss -lnt 'sport = :6514' | grep -q ':6514' || exit 1
exit 0
