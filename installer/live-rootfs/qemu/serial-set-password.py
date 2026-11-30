#!/usr/bin/env python3
"""serial-set-password.py — дождаться root-shell на ttyS0 и задать пароль root.

Используется в acceptance-тесте live-установщика:
  ./serial-set-password.py /out/serial.sock '<пароль>'

Скрипт ждёт приглашение '# ', выполняет `passwd root`, вводит пароль дважды
и проверяет сообщение об успехе.  Всё, что пришло с serial, пишется в
<socket>.log.
"""
import os
import select
import socket
import sys
import time

path = sys.argv[1]
password = sys.argv[2] if len(sys.argv) > 2 else "testpass123"
logpath = path + ".console.log"

sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
for _ in range(120):
    try:
        sock.connect(path)
        break
    except (FileNotFoundError, ConnectionRefusedError):
        time.sleep(1)
else:
    sys.exit("serial socket %s не появился" % path)

log = open(logpath, "wb", buffering=0)
buf = b""


def pump(timeout=1.0):
    global buf
    r, _, _ = select.select([sock], [], [], timeout)
    if not r:
        return b""
    try:
        data = sock.recv(4096)
    except OSError:
        return b""
    if not data:
        return b""
    buf += data
    log.write(data)
    return data


def wait_for(needle, timeout=300):
    end = time.time() + timeout
    while time.time() < end:
        if needle in buf:
            return True
        pump(1.0)
    return False


def send(text):
    sock.sendall(text.encode() + b"\n")


def drain(seconds=2.0):
    end = time.time() + seconds
    while time.time() < end:
        pump(0.5)


# getty с login-wrapper: при los_tv_serial_shell=1 shell запускается после
# ввода любого имени (getty спрашивает login). Отправляем "root" сразу:
# приглашение могло быть напечатано до подключения к serial-сокету.
try:
    sock.sendall(b"root\n")
except OSError:
    pass
sent_login = False
end = time.time() + 600
while time.time() < end:
    if b"# " in buf:
        break
    if not sent_login and b"login:" in buf:
        sock.sendall(b"root\n")
        sent_login = True
    pump(1.0)
else:
    sys.exit("не дождался root-shell на ttyS0 (см. %s)" % logpath)

drain(1)
send("passwd root")
if not wait_for(b"New password:", 30):
    sys.exit("passwd: нет приглашения New password (см. %s)" % logpath)
send(password)
if not wait_for(b"Retype new password:", 30):
    sys.exit("passwd: нет приглашения Retype (см. %s)" % logpath)
send(password)
if not wait_for(b"password updated successfully", 60):
    sys.exit("passwd: нет подтверждения (см. %s)" % logpath)

drain(1)
send("id")
drain(2)
print("OK: пароль root задан через serial (%s)" % logpath)
