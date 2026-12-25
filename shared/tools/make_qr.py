#!/usr/bin/env python3
"""產生 Nuntius 註冊用 QR Code。

安裝：  pip3 install "qrcode[pil]"
用法：  python3 shared/tools/make_qr.py --user 1001 --pass 密碼 --domain pbx.example.com --name 王小明
        python3 shared/tools/make_qr.py --csv extensions.csv     # 欄位：user,pass,name[,domain,port,transport,stun,blf,vm]

輸出 PNG 到 qr/ 資料夾。QR 內含分機密碼，請當作密碼一樣保管，列印後勿公開張貼。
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
    ap.add_argument("--blf", help="分機狀態（BLF）清單，例如 196,198 或 196:櫃台,198:倉庫")
    ap.add_argument("--vm", help="語音信箱號碼（預設 *97，PBX 撥號規則不同時才需要）")
    ap.add_argument("--stun", help="STUN 伺服器，例如 stun.l.google.com:19302（外網使用時才需要）")
    # 舊版 App 不認得 nuntius://，需改用舊 scheme；不指定名稱時為所有版本都支援的 etxphone
    # Older app versions can't read nuntius:// and need a legacy scheme; without a name it is etxphone, which every version reads
    ap.add_argument("--legacy-scheme", nargs="?", const="etxphone", choices=["redez", "etxphone"],
                    help="產生舊格式連結（redez:// 或 etxphone://，預設 etxphone），給舊版 App 使用")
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
        ap.error("請提供 --user 與 --pass，或 --csv")


if __name__ == "__main__":
    main()
