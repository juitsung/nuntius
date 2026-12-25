# 第三方元件聲明 / Third-Party Notices

Nuntius — Copyright (C) 2026 洪易科技股份有限公司

Nuntius 本身以 GPL-2.0-or-later 授權（見 [LICENSE](LICENSE)）。以下是 App 內含的第三方元件，全部來自 PJSIP 2.17 原始碼。
Nuntius itself is licensed under GPL-2.0-or-later (see [LICENSE](LICENSE)). The third-party components in the app are listed below; all come from the PJSIP 2.17 source.

| 元件 Component | 版本 Version | 授權 License |
|---|---|---|
| PJSIP (pjproject) | 2.17 | GPL-2.0-or-later |
| GSM 06.10 | 1.0.12 | TU-Berlin-2.0 |
| libresample | 1.7 | LGPL-2.1 |
| G.722、MD5、SHA-1、CRC-32（pjproject 內含 bundled） | 2.17 | Public domain |

建置腳本已停用、不在 App 內 / Disabled by the build script and not shipped：SRTP、OpenSSL、WebRTC AEC、Speex、Opus、iLBC、G.722.1、SILK、bcg729、Lyra、OpenH264、libyuv、FFmpeg、VPX、SDL、opencore-amr。

系統框架、系統字型與圖示（例如 Apple SF Symbols）由作業系統提供，未隨專案散布。
System frameworks, fonts and icons (e.g. Apple SF Symbols) come with the operating system and are not distributed with this project.

---

## 著作權聲明全文 / Full notices

### PJSIP (pjproject)

```text
Copyright (C) 2008-2026 Teluu Inc. (http://www.teluu.com)
Copyright (C) 2003-2008 Benny Prijono <benny@prijono.org>

This program is free software; you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation; either version 2 of the License, or (at your option) any later version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

Nuntius builds PJSIP from the unmodified upstream source with its own build scripts and config_site.h settings.
```

### GSM 06.10

```text
Copyright 1992, 1993, 1994 by Jutta Degener and Carsten Bormann,
Technische Universitaet Berlin

Any use of this software is permitted provided that this notice is not
removed and that neither the authors nor the Technische Universitaet Berlin
are deemed to have made any representations as to the suitability of this
software for any purpose nor are held responsible for any defects of
this software.  THERE IS ABSOLUTELY NO WARRANTY FOR THIS SOFTWARE.

As a matter of courtesy, the authors request to be informed about uses
this software has found, about bugs in this software, and about any
improvements that may be of general interest.

Berlin, 28.11.1994
Jutta Degener
Carsten Bormann

                                 oOo

Since the original terms of 15 years ago maybe do not make our
intentions completely clear given today's refined usage of the legal
terms, we append this additional permission:

      Permission to use, copy, modify, and distribute this software
      for any purpose with or without fee is hereby granted,
      provided that this notice is not removed and that neither
      the authors nor the Technische Universitaet Berlin are
      deemed to have made any representations as to the suitability
      of this software for any purpose nor are held responsible
      for any defects of this software.  THERE IS ABSOLUTELY NO
      WARRANTY FOR THIS SOFTWARE.

Berkeley/Bremen, 05.04.2009
Jutta Degener
Carsten Bormann
```

### libresample

```text
Digital Audio Resampling Home Page: http://www-ccrma.stanford.edu/~jos/resample/
Written by Julius O. Smith III (CCRMA, Stanford University), translated to C by Christopher Lee Fraley; modified by the PJMEDIA authors.

The resample program is free software distributed in accordance with the Lesser GNU Public License (LGPL). There is NO warranty; not even for MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

The full LGPL-2.1 text is in third_party/resample/COPYING of the pjproject source. As section 3 of the LGPL permits, this copy is distributed under the GNU GPL together with the rest of the app.
```

### G.722 / MD5 / SHA-1 / CRC-32

```text
G.722: based on the implementation found in the Carnegie Mellon Speech Group Software depository. No copyright was claimed in the original source code. PJMEDIA's version is Copyright (C) Teluu Inc. and Benny Prijono, GPL-2.0-or-later.

MD5: based on code written by Colin Plumb in 1993, public domain.

SHA-1: by Steve Reid, modified by James H. Brown and Benny Prijono, public domain.

CRC-32: partly taken from the Crypto++ library (Wei Dai), public domain.
```
