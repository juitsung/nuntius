#!/usr/bin/env python3
"""Generate QR codes for registering Nuntius.

Install:  pip3 install "qrcode[pil]"
Usage:    python3 shared/tools/make_qr.py --user 1001 --pass PASSWORD --domain pbx.example.com --name "John Smith"
          python3 shared/tools/make_qr.py --csv extensions.csv     # Columns: user,pass,name[,domain,port,transport,stun,blf,vm]

Saves PNG files to the qr/ folder. Each QR code contains the extension password, so protect it like a
password and don't post printed copies in public.
"""
import argparse, csv, os
from urllib.parse import urlencode

import qrcode


def payload(user, pw, domain, port=None, transport="udp", name=None, stun=None, blf=None, vm=None,
            scheme="nuntius"):
    q = {"v": 1, "user": user, "pass": pw, "domain": domain, "transport": transport}
    if port: q["port"] = port
    if name: q["name"] = name
    if stun: q["stun"] = stun
    if blf: q["blf"] = blf
    if vm: q["vm"] = vm
    return f"{scheme}://provision?" + urlencode(q)


def write(user, data, outdir="qr"):
    os.makedirs(outdir, exist_ok=True)
    path = os.path.join(outdir, f"ext_{user}.png")
    qrcode.make(data).save(path)
    print(f"{path}  ←  {data.replace(data.split('pass=')[1].split('&')[0], '****')}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--user"); ap.add_argument("--pass", dest="pw")
    ap.add_argument("--domain", default="pbx.example.com")
    ap.add_argument("--port"); ap.add_argument("--transport", default="udp")
    ap.add_argument("--name"); ap.add_argument("--csv")
    ap.add_argument("--blf", help="extension status (BLF) list, e.g., 196,198 or 196:Reception,198:Warehouse")
    ap.add_argument("--vm", help="voicemail number (default *97; only needed if your PBX uses a different number)")
    ap.add_argument("--stun", help="STUN server, e.g., stun.l.google.com:19302 (only needed when connecting from outside the network)")
    # 舊版 App 不認得 nuntius://，需改用舊 scheme；不指定名稱時為所有版本都支援的 etxphone
    # Older app versions can't read nuntius:// and need a legacy scheme; without a name it is etxphone, which every version reads
    ap.add_argument("--legacy-scheme", nargs="?", const="etxphone", choices=["redez", "etxphone"],
                    help="generate a legacy link (redez:// or etxphone://, default etxphone) for older versions of the app")
    a = ap.parse_args()
    scheme = a.legacy_scheme or "nuntius"
    if a.csv:
        with open(a.csv, newline="", encoding="utf-8") as f:
            for r in csv.DictReader(f):
                write(r["user"], payload(r["user"], r["pass"], r.get("domain") or a.domain,
                                         r.get("port"), r.get("transport") or "udp", r.get("name"),
                                         r.get("stun") or a.stun, r.get("blf") or a.blf,
                                         r.get("vm") or a.vm, scheme))
    elif a.user and a.pw:
        write(a.user, payload(a.user, a.pw, a.domain, a.port, a.transport, a.name, a.stun, a.blf, a.vm, scheme))
    else:
        ap.error("provide --user and --pass, or --csv")


if __name__ == "__main__":
    main()
