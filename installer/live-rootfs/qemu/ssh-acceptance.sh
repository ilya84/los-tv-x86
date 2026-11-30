#!/bin/bash
# ssh-acceptance.sh — проверка handoff §6a в загруженной live-системе:
#   до `passwd` ssh/sftp/scp не пускают, после — пускают.
#
#   ./ssh-acceptance.sh /out/dir [port] [password]
#
# Предварительно: direct-boot.sh (serial socket + hostfwd 2222) и
# serial-set-password.py (этот скрипт вызывает его сам).
set -uo pipefail
OUT=${1:?outdir}
PORT=${2:-2222}
PASS=${3:-testpass123}
SERIAL="$OUT/serial.sock"
HERE=$(cd "$(dirname "$0")" && pwd)
ASK="$OUT/askpass.sh"
printf '#!/bin/sh\nprintf "%%s\\n" %q\n' "$PASS" >"$ASK"
chmod 700 "$ASK"

FAIL=0
ok()  { echo "  PASS  $*"; }
bad() { echo "  FAIL  $*"; FAIL=$((FAIL+1)); }

ssh_pass() {
    SSH_ASKPASS="$ASK" SSH_ASKPASS_REQUIRE=force DISPLAY=:0 \
    timeout 35 setsid -w ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o PreferredAuthentications=password -o PubkeyAuthentication=no \
        -o NumberOfPasswordPrompts=1 -o ConnectTimeout=10 -o LogLevel=ERROR \
        -p "$PORT" root@127.0.0.1 "$@" 2>&1
}
scp_pass() {
    SSH_ASKPASS="$ASK" SSH_ASKPASS_REQUIRE=force DISPLAY=:0 \
    timeout 45 setsid -w scp -q -P "$PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o PreferredAuthentications=password -o PubkeyAuthentication=no -o LogLevel=ERROR "$@"
}
sftp_pass() {
    printf 'ls -l /tmp\nbye\n' | \
    SSH_ASKPASS="$ASK" SSH_ASKPASS_REQUIRE=force DISPLAY=:0 timeout 45 setsid -w sftp -q -P "$PORT" \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o PreferredAuthentications=password -o PubkeyAuthentication=no -o BatchMode=no -o LogLevel=ERROR root@127.0.0.1
}

echo "== ждём sshd (до passwd)"
up=0
for _ in $(seq 1 180); do
    out=$(ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
              -o ConnectTimeout=5 -p "$PORT" root@127.0.0.1 true 2>&1 || true)
    case "$out" in
        *"Permission denied"*) up=1; break ;;
    esac
    sleep 2
done
[ "$up" = 1 ] && ok "sshd отвечает (banner auth)" || { bad "sshd не поднялся"; exit 1; }

echo "== до passwd доступ должен быть закрыт"
out=$(ssh_pass true 2>&1 || true)
if printf '%s' "$out" | grep -q 'Permission denied'; then
    ok "ssh: до passwd отказ"
else
    bad "ssh: до passwd пустило ($out)"
fi
if scp_pass "$HERE/ssh-acceptance.sh" "root@127.0.0.1:/tmp/pre-scp" >/dev/null 2>&1; then
    bad "scp: до passwd пустило"
else
    ok "scp: до passwd отказ"
fi

echo "== задаю пароль root через serial"
python3 "$HERE/serial-set-password.py" "$SERIAL" "$PASS" || { bad "serial: не удалось задать пароль"; exit 1; }

echo "== после passwd доступ должен открыться"
if ssh_pass true >/dev/null; then
    ok "ssh: после passwd пускает"
else
    bad "ssh: после passwd не пускает"
fi
if out=$(ssh_pass 'id -u'); then
    [ "$(echo "$out" | tr -d '\r' | tail -1)" = "0" ] && ok "ssh: root uid=0" || bad "ssh: неожиданный id ($out)"
else
    bad "ssh: id не выполнился"
fi

tmp=$(mktemp); echo "los-tv scp $(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$tmp"
sum_local=$(md5sum "$tmp" | cut -d' ' -f1)
if scp_pass "$tmp" "root@127.0.0.1:/tmp/los-tv-scp-test"; then
    sum_remote=$(ssh_pass 'md5sum /tmp/los-tv-scp-test' 2>/dev/null | tr -d '\r' | grep -oE '^[0-9a-f]{32}' | head -1)
    [ "$sum_local" = "$sum_remote" ] && ok "scp: файл доставлен, md5 совпал" \
        || bad "scp: md5 не совпал ($sum_local vs $sum_remote)"
else
    bad "scp: не удалось скопировать"
fi
rm -f "$tmp"

if out=$(sftp_pass 2>&1); then
    echo "$out" | grep -q 'los-tv-scp-test' && ok "sftp: листинг /tmp работает" || bad "sftp: нет файла в листинге"
else
    bad "sftp: не подключился"
fi

if [ "$FAIL" -eq 0 ]; then
    echo "RESULT: PASS (§6a: до passwd закрыто, после — ssh/scp/sftp работают)"
else
    echo "RESULT: FAIL ($FAIL)"
    exit 1
fi
