# Third-party notices

islet is licensed under the Apache License, Version 2.0 (see [LICENSE](LICENSE)).
It is built with, and the app ships, the third-party software listed here. This
file names each component, its version and license, and reproduces the copyright
and license notices that those licenses ask to be passed on.

Versions are the ones pinned in `Package.resolved`. When a dependency changes,
update this file in the same change.

1. [Summary](#1-summary)
2. [Swift packages](#2-swift-packages)
3. [Inside GhosttyKit (prebuilt libghostty)](#3-inside-ghosttykit-prebuilt-libghostty)
4. [Fonts](#4-fonts)
5. [Recognition models](#5-recognition-models)
6. [Not bundled: installed separately on the host](#6-not-bundled-installed-separately-on-the-host)
7. [License texts](#7-license-texts)

## 1. Summary

| Component | Version | License | Where it ends up |
|---|---|---|---|
| [SwiftNIO](https://github.com/apple/swift-nio) | 2.106.1 | Apache-2.0 | Islet.app, islet-probe |
| [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) | 0.15.5 | Apache-2.0 | Islet.app, islet-probe |
| [Swift Crypto](https://github.com/apple/swift-crypto) | 5.4.0 | Apache-2.0 | Islet.app, islet-hostd, islet-probe |
| [Swift Atomics](https://github.com/apple/swift-atomics) | 1.3.1 | Apache-2.0 with Runtime Library Exception | Islet.app, islet-probe (through SwiftNIO) |
| [Swift Collections](https://github.com/apple/swift-collections) | 1.7.8 | Apache-2.0 with Runtime Library Exception | Islet.app, islet-probe (through SwiftNIO) |
| [Swift System](https://github.com/apple/swift-system) | 1.9.1 | Apache-2.0 with Runtime Library Exception | resolved as a SwiftNIO dependency, not linked |
| [Swift ASN.1](https://github.com/apple/swift-asn1) | 1.8.1 | Apache-2.0 | resolved as a Swift Crypto dependency, not linked |
| [libghostty-spm](https://github.com/Lakr233/libghostty-spm) | 2.2.2026121401 | MIT | Islet.app (code and resource bundle) |
| [DisplayLink](https://github.com/Lakr233/DisplayLink) | 3.0.2 | MIT | Islet.app (through libghostty-spm) |
| [Ghostty](https://github.com/ghostty-org/ghostty) | commit `e92100b9874c` | MIT | Islet.app (inside GhosttyKit) |
| [FreeType](https://freetype.org) | 2.13.2 | FreeType License (FTL) | Islet.app (inside GhosttyKit) |
| [zlib](https://zlib.net) | 1.3.1 | Zlib | Islet.app (inside GhosttyKit) |
| [libpng](http://www.libpng.org/pub/png/libpng.html) | 1.6.43 | libpng License v2 | Islet.app (inside GhosttyKit) |
| [Oniguruma](https://github.com/kkos/oniguruma) | 6.9.9 | BSD-2-Clause | Islet.app (inside GhosttyKit) |
| [Wuffs](https://github.com/google/wuffs) | 0.4.0-alpha.10 | Apache-2.0 (dual Apache-2.0 / MIT) | Islet.app (inside GhosttyKit) |
| [simdutf](https://github.com/simdutf/simdutf) | 9.0.0 | Apache-2.0 (dual Apache-2.0 / MIT) | Islet.app (inside GhosttyKit) |
| [Highway](https://github.com/google/highway) | 1.2.0 | Apache-2.0 (dual Apache-2.0 / BSD-3-Clause) | Islet.app (inside GhosttyKit) |
| [stb_image](https://github.com/nothings/stb) | 2.28 | MIT (dual MIT / public domain) | Islet.app (inside GhosttyKit) |
| [libxev](https://github.com/mitchellh/libxev) | commit `819ffa180ca2` | MIT | Islet.app (inside GhosttyKit) |
| [libvaxis](https://github.com/rockorager/libvaxis) | 0.6.0, commit `0620b34e091d` | MIT | Islet.app (inside GhosttyKit) |
| [z2d](https://github.com/vancluever/z2d) | 0.13.2, commit `8787d71bac42` | MPL-2.0 | Islet.app (inside GhosttyKit) |
| [zig-objc](https://github.com/mitchellh/zig-objc) | commit `3352c12a868f` | MIT | Islet.app (inside GhosttyKit) |
| [uucode](https://github.com/jacobsandlund/uucode) | 0.2.0, commit `1fb73433bba5` | MIT and Unicode-3.0 | Islet.app (inside GhosttyKit) |
| [Zig](https://github.com/ziglang/zig) standard library and runtime | (the compiler that built libghostty) | MIT | Islet.app (inside GhosttyKit) |
| [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) | 2.304 | OFL-1.1 | Islet.app (embedded in GhosttyKit) |
| [Symbols Nerd Font](https://github.com/ryanoasis/nerd-fonts) | Nerd Fonts 3.4.0 | MIT | Islet.app (embedded in GhosttyKit) |
| [Kawkab Mono](https://github.com/aiaf/kawkab-mono) | 0.501 | OFL-1.1 | Islet.app (embedded in GhosttyKit) |
| [Inconsolata](https://github.com/cyrealtype/Inconsolata) | (as embedded by Ghostty) | OFL-1.1 | Islet.app (embedded in GhosttyKit) |
| [bash-preexec](https://github.com/rcaloras/bash-preexec) | (as vendored by libghostty-spm) | MIT | Islet.app (GhosttyKit resource bundle) |
| [Commit Mono](https://github.com/eigilnikolajsen/commit-mono) | 1.143 | OFL-1.1 | Islet.app (`Support/Fonts`) |

Build tools that are not shipped (Xcode, the Swift toolchain, Swift Package
Manager) are not listed.

## 2. Swift packages

Fetched by Swift Package Manager at the versions in `Package.resolved`. The
license and notice for each package were checked against the `LICENSE.txt` /
`NOTICE.txt` (or `LICENSE`) in the package at the pinned revision.

- **SwiftNIO** 2.106.1 (revision `ba59188d8fe2`), Apache-2.0. Its NOTICE file is
  reproduced in [6.2](#62-notice-files-of-apache-20-packages).
- **SwiftNIO SSH** 0.15.5 (revision `e5c5ca7f3a57`), Apache-2.0. No NOTICE file.
- **Swift Crypto** 5.4.0 (revision `df01f95c89b1`), Apache-2.0. On Apple
  platforms `Crypto` forwards to the system CryptoKit; the bundled BoringSSL
  sources are not compiled for macOS. Its NOTICE file is reproduced in
  [6.2](#62-notice-files-of-apache-20-packages).
- **Swift Atomics** 1.3.1 (revision `0442cb5a3f98`) and **Swift Collections**
  1.7.8 (revision `c423e344e9d8`): Apache-2.0 with the Swift Runtime Library
  Exception ([6.3](#63-runtime-library-exception)). Linked because SwiftNIO uses them.
- **Swift System** 1.9.1 and **Swift ASN.1** 1.8.1: resolved because SwiftNIO and
  Swift Crypto declare them, but none of islet's products link the modules that
  use them (no object files for them in a release build).
- **libghostty-spm** 2.2.2026121401 (revision `acf74c66c945`), MIT,
  Copyright (c) 2026 @Lakr233. Provides the `GhosttyKit` binary target
  (section 3), the `GhosttyTerminal` Swift wrapper and the
  `GhosttyKit_GhosttyTerminal.bundle` resource bundle that `scripts/bundle.sh`
  copies into the app (localized strings, terminfo entries, and bash/zsh
  shell-integration scripts written for libghostty-spm under MIT). The bundle
  also contains `bash-preexec.sh` (MIT, Copyright (c) 2017 Ryan Caloras and
  contributors) with its license file next to it.
- **DisplayLink** 3.0.2 (revision `dbe72cc026be`), MIT, Copyright (c) 2024 Lakr Aream.

The resource bundles `swift-crypto_Crypto.bundle` and `swift-nio_NIOPosix.bundle`
that `scripts/bundle.sh` also copies into the app contain only the packages'
privacy manifests (`PrivacyInfo.xcprivacy`).

## 3. Inside GhosttyKit (prebuilt libghostty)

libghostty-spm downloads `GhosttyKit.xcframework` from its GitHub release
`upstream.e92100b9874c`; the checksum is pinned in libghostty-spm's
`Package.swift`. It is a static library built from Ghostty commit
`e92100b9874c33aa8a1d6b27304a19758ca42e04` with a patch from libghostty-spm (the
patch ships inside the xcframework at `Headers/Licenses/ghostty/source.patch`).
The library is linked into the app.

The xcframework's own notice manifest (`Headers/Licenses/manifest.json`) lists
only Ghostty and libghostty-spm. The other components below were identified
from the object files and symbols in the macOS slice of `libghostty.a` and from
Ghostty's `build.zig.zon` files at that commit, which pin each dependency by URL
and content hash; the license files were read from those exact packages.

| Component | What it is | License | Notice |
|---|---|---|---|
| Ghostty | terminal emulator core | MIT | [6.4](#64-mit-license) |
| FreeType 2.13.2 | font rasterizer | FTL, chosen from FTL / GPLv2 | [6.5](#65-freetype) |
| zlib 1.3.1 | compression library | Zlib | [6.6](#66-zlib) |
| libpng 1.6.43 | PNG library | libpng License v2 | [6.7](#67-libpng) |
| Oniguruma 6.9.9 | regular expression library | BSD-2-Clause | [6.8](#68-oniguruma) |
| Wuffs 0.4.0-alpha.10 | file format decoders | Apache-2.0 (dual with MIT) | [LICENSE](LICENSE) |
| simdutf 9.0.0 | Unicode transcoding | Apache-2.0 (dual with MIT) | [LICENSE](LICENSE) |
| Highway 1.2.0 | SIMD library | Apache-2.0 (dual with BSD-3-Clause) | [LICENSE](LICENSE) |
| stb_image 2.28 | image loader | MIT (dual with public domain) | [6.4](#64-mit-license) |
| libxev | event loop library | MIT | [6.4](#64-mit-license) |
| libvaxis 0.6.0 | terminal UI library | MIT | [6.4](#64-mit-license) |
| z2d 0.13.2 | 2D graphics library | MPL-2.0 | [6.9](#69-z2d-mpl-20) |
| zig-objc | Objective-C runtime bindings | MIT | [6.4](#64-mit-license) |
| uucode 0.2.0 | Unicode data library | MIT and Unicode-3.0 | [6.4](#64-mit-license), [6.10](#610-unicode-data-uucode) |
| Zig standard library and runtime | language runtime | MIT | [6.4](#64-mit-license) |

Fonts embedded in the library (their names and copyright strings appear in
`libghostty.a`; Ghostty's `src/font/res/README.md` lists their licenses):

- **JetBrains Mono** 2.304 (variable regular and italic), OFL-1.1,
  Copyright 2020 The JetBrains Mono Project Authors (https://github.com/JetBrains/JetBrainsMono).
- **Symbols Nerd Font**, from the Nerd Fonts 3.4.0 symbols-only archive, MIT
  (license file of that archive: Copyright (c) 2014 Ryan L McIntyre; the font's
  own copyright string: Copyright (c) 2016, Ryan McIntyre).
- **Kawkab Mono** 0.501, OFL-1.1, Copyright (c) 2015, Abdullah Arif
  (abdullah.a@gmail.com). Copyright 2010, 2012, 2014 Adobe Systems Incorporated
  (http://www.adobe.com/), with Reserved Font Name 'Source'. All Rights
  Reserved. Source is a trademark of Adobe Systems Incorporated in the United
  States and/or other countries.
- **Inconsolata**, OFL-1.1, Copyright 2006 The Inconsolata Project Authors
  (https://github.com/cyrealtype/Inconsolata).

The OFL text is in [6.11](#611-sil-open-font-license-11).

## 4. Fonts

Shipped in `Support/Fonts` and copied into the app by `scripts/bundle.sh`. The
copyright line and license of each come from the font files' own metadata (name
table entries 0, 13 and 14) and match the license files next to them. None of
them declares a Reserved Font Name.

| File | Font | Version | Copyright | License |
|---|---|---|---|---|
| `CommitMono-400-Regular.otf`, `-400-Italic`, `-700-Regular`, `-700-Italic`, `CommitMonoV143-VF.ttf` | Commit Mono | 1.143 | Copyright 2023 Commit Mono authors (https://github.com/eigilnikolajsen/commit-mono) | OFL-1.1, `CommitMono-LICENSE.txt` |

The Commit Mono repository also has an MIT `LICENSE` next to its `LICENSE-FONT`.
The font files themselves state OFL-1.1 in their metadata, and the license file
shipped next to them is OFL-1.1.

## 5. Recognition models

"Play with It" on the home page uses three models from Google's
[MediaPipe](https://github.com/google-ai-edge/mediapipe), licensed under the
Apache License 2.0 according to their model cards. They are in
`Sources/IsletPlay/Resources` and are copied into the app.

| File | MediaPipe model | Model card |
|---|---|---|
| `HandJoints.mlmodelc` | Hand landmark (full) | [Hand Tracking](https://storage.googleapis.com/mediapipe-assets/Model%20Card%20Hand%20Tracking%20(Lite_Full)%20with%20Fairness%20Oct%202021.pdf) |
| `FacePoints.mlmodelc` | Face landmark | [Face Mesh V2](https://storage.googleapis.com/mediapipe-assets/Model%20Card%20MediaPipe%20Face%20Mesh%20V2.pdf) |
| `FaceLooks.mlmodelc` | Face blendshapes | [Blendshape V2](https://storage.googleapis.com/mediapipe-assets/Model%20Card%20Blendshape%20V2.pdf) |

Changes: converted from TensorFlow Lite to Core ML; the weights are unchanged.
None of MediaPipe's own software is included.

## 6. Not bundled: installed separately on the host

These are not part of islet and are not shipped with it. The user installs them
on the Mac that runs the sessions.

- **herdr-core** (`hc`), https://github.com/herdrdev/herdr-core, Apache-2.0.
  Keeps the terminal sessions running on the host; islet talks to it over SSH or
  through islet-hostd.
- **Claude Code**, by Anthropic, under Anthropic's own terms.
- **Tailscale** (only for direct connections), under Tailscale's own terms.

## 7. License texts

### 6.1 Apache License 2.0

The full text is in [LICENSE](LICENSE) (identical to
https://www.apache.org/licenses/LICENSE-2.0.txt). It applies to SwiftNIO,
SwiftNIO SSH, Swift Crypto, Swift Atomics, Swift Collections, Swift System,
Swift ASN.1, and, as the license chosen from their dual licenses, Wuffs,
simdutf and Highway.

### 6.2 NOTICE files of Apache-2.0 packages

SwiftNIO (`NOTICE.txt`):

```text
                            The SwiftNIO Project
                            ====================

Please visit the SwiftNIO web site for more information:

  * https://github.com/apple/swift-nio

Copyright 2017, 2018 The SwiftNIO Project

The SwiftNIO Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

Also, please refer to each LICENSE.<component>.txt file, which is located in
the 'license' directory of the distribution file, for the license terms of the
components that this product depends on.

-------------------------------------------------------------------------------

This product is heavily influenced by Netty.

  * LICENSE (Apache License 2.0):
    * https://github.com/netty/netty/blob/4.1/LICENSE.txt
  * HOMEPAGE:
    * https://netty.io

---

This product contains NodeJS's llhttp.

  * LICENSE (MIT):
    * https://github.com/nodejs/llhttp/blob/1e1c5b43326494e97cf8244ff57475eb72a1b62c/LICENSE-MIT
  * HOMEPAGE:
    * https://github.com/nodejs/llhttp

---

This product contains "cpp_magic.h" from Thomas Nixon & Jonathan Heathcote's uSHET

  * LICENSE (MIT):
    * https://github.com/18sg/uSHET/blob/c09e0acafd86720efe42dc15c63e0cc228244c32/lib/cpp_magic.h
  * HOMEPAGE:
    * https://github.com/18sg/uSHET

---

This product contains "sha1.c" and "sha1.h" from FreeBSD (Copyright (C) 1995, 1996, 1997, and 1998 WIDE Project)

  * LICENSE (BSD-3):
    * https://opensource.org/licenses/BSD-3-Clause
  * HOMEPAGE:
    * https://github.com/freebsd/freebsd-src

---

This product contains a derivation of Fabian Fett's 'Base64.swift'.

  * LICENSE (Apache License 2.0):
    * https://github.com/swift-extras/swift-extras-base64/blob/b8af49699d59ad065b801715a5009619100245ca/LICENSE
  * HOMEPAGE:
    * https://github.com/fabianfett/swift-base64-kit

---

This product contains a derivation of "XCTest+AsyncAwait.swift" & "StructuredConcurrencyHelpers" from AsyncHTTPClient.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/swift-server/async-http-client

---

This product contains a derivation of "_TinyArray.swift" from SwiftCertificates.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-certificates

---

This product contains a derivation of the mocking infrastructure from Swift System.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-system

---

This product contains a derivation of "TokenBucket.swift" from Swift Package Manager.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/swiftlang/swift-package-manager
```

Swift Crypto (`NOTICE.txt`):

```text
                            The SwiftCrypto Project
                            =======================

Please visit the SwiftCrypto web site for more information:

  * https://github.com/apple/swift-crypto

Copyright 2019 The SwiftCrypto Project

The SwiftCrypto Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

Also, please refer to each LICENSE.<component>.txt file, which is located in
the 'license' directory of the distribution file, for the license terms of the
components that this product depends on.

-------------------------------------------------------------------------------

This product contains test vectors from Google's wycheproof project.

  * LICENSE (Apache License 2.0):
    * https://github.com/C2SP/wycheproof/blob/31387e2cd596587c859c611027b6a44d2e2b65ff/LICENSE
  * HOMEPAGE:
    * https://github.com/google/wycheproof

---

This product contains a derivation of various files from SwiftNIO.

  * LICENSE (Apache License 2.0):
    * https://www.apache.org/licenses/LICENSE-2.0
  * HOMEPAGE:
    * https://github.com/apple/swift-nio
```

### 6.3 Runtime Library Exception

From the `LICENSE.txt` of Swift Atomics, Swift Collections and Swift System:

```text
## Runtime Library Exception to the Apache 2.0 License: ##


    As an exception, if you use this Software to compile your source code and
    portions of this Software are embedded into the binary product as a result,
    you may redistribute such product without providing attribution as would
    otherwise be required by Sections 4(a), 4(b) and 4(d) of the License.
```

### 6.4 MIT License

These components are under the MIT License. Copyright notices:

- libghostty-spm: Copyright (c) 2026 @Lakr233
- libghostty-spm shell integration scripts (bash, zsh): Copyright (c) 2026 @Lakr233
- DisplayLink: Copyright (c) 2024 Lakr Aream
- Ghostty: Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors
- libxev: Copyright (c) 2023 Mitchell Hashimoto
- zig-objc: Copyright (c) 2023 Mitchell Hashimoto
- libvaxis: Copyright (c) 2023 Tim Culverhouse
- uucode: Copyright (c) 2026 Jacob Sandlund
- Zig standard library and runtime: Copyright (c) Zig contributors
- Symbols Nerd Font (Nerd Fonts symbols-only archive): Copyright (c) 2014 Ryan L McIntyre
- stb_image (used under its MIT alternative): Copyright (c) 2017 Sean Barrett

The MIT License text (wording as in each component's license file):

```text
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

bash-preexec, as vendored by libghostty-spm (`LICENSE-bash-preexec.md`):

```text
bash-preexec.sh is vendored from https://github.com/rcaloras/bash-preexec
under the following license.

The MIT License

Copyright (c) 2017 Ryan Caloras and contributors (see https://github.com/rcaloras/bash-preexec)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

stb_image, from the end of `stb_image.h` (islet uses it under alternative A):

```text
ALTERNATIVE A - MIT License
Copyright (c) 2017 Sean Barrett
Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:
The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.
THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
------------------------------------------------------------------------------
```

### 6.5 FreeType

FreeType 2.13.2 is used under the FreeType License (FTL), which asks for this
credit:

> Portions of this software are copyright © 2023 The FreeType Project
> (www.freetype.org). All rights reserved.

The year is the one in the copyright header of FreeType 2.13.2
(`include/freetype/freetype.h`: 1996-2023). The full FTL (`docs/FTL.TXT` of
FreeType 2.13.2):

```text
                    The FreeType Project LICENSE
                    ----------------------------

                            2006-Jan-27

                    Copyright 1996-2002, 2006 by
          David Turner, Robert Wilhelm, and Werner Lemberg



Introduction
============

  The FreeType  Project is distributed in  several archive packages;
  some of them may contain, in addition to the FreeType font engine,
  various tools and  contributions which rely on, or  relate to, the
  FreeType Project.

  This  license applies  to all  files found  in such  packages, and
  which do not  fall under their own explicit  license.  The license
  affects  thus  the  FreeType   font  engine,  the  test  programs,
  documentation and makefiles, at the very least.

  This  license   was  inspired  by  the  BSD,   Artistic,  and  IJG
  (Independent JPEG  Group) licenses, which  all encourage inclusion
  and  use of  free  software in  commercial  and freeware  products
  alike.  As a consequence, its main points are that:

    o We don't promise that this software works. However, we will be
      interested in any kind of bug reports. (`as is' distribution)

    o You can  use this software for whatever you  want, in parts or
      full form, without having to pay us. (`royalty-free' usage)

    o You may not pretend that  you wrote this software.  If you use
      it, or  only parts of it,  in a program,  you must acknowledge
      somewhere  in  your  documentation  that  you  have  used  the
      FreeType code. (`credits')

  We  specifically  permit  and  encourage  the  inclusion  of  this
  software, with  or without modifications,  in commercial products.
  We  disclaim  all warranties  covering  The  FreeType Project  and
  assume no liability related to The FreeType Project.


  Finally,  many  people  asked  us  for  a  preferred  form  for  a
  credit/disclaimer to use in compliance with this license.  We thus
  encourage you to use the following text:

   """
    Portions of this software are copyright © <year> The FreeType
    Project (www.freetype.org).  All rights reserved.
   """

  Please replace <year> with the value from the FreeType version you
  actually use.


Legal Terms
===========

0. Definitions
--------------

  Throughout this license,  the terms `package', `FreeType Project',
  and  `FreeType  archive' refer  to  the  set  of files  originally
  distributed  by the  authors  (David Turner,  Robert Wilhelm,  and
  Werner Lemberg) as the `FreeType Project', be they named as alpha,
  beta or final release.

  `You' refers to  the licensee, or person using  the project, where
  `using' is a generic term including compiling the project's source
  code as  well as linking it  to form a  `program' or `executable'.
  This  program is  referred to  as  `a program  using the  FreeType
  engine'.

  This  license applies  to all  files distributed  in  the original
  FreeType  Project,   including  all  source   code,  binaries  and
  documentation,  unless  otherwise  stated   in  the  file  in  its
  original, unmodified form as  distributed in the original archive.
  If you are  unsure whether or not a particular  file is covered by
  this license, you must contact us to verify this.

  The FreeType  Project is copyright (C) 1996-2000  by David Turner,
  Robert Wilhelm, and Werner Lemberg.  All rights reserved except as
  specified below.

1. No Warranty
--------------

  THE FREETYPE PROJECT  IS PROVIDED `AS IS' WITHOUT  WARRANTY OF ANY
  KIND, EITHER  EXPRESS OR IMPLIED,  INCLUDING, BUT NOT  LIMITED TO,
  WARRANTIES  OF  MERCHANTABILITY   AND  FITNESS  FOR  A  PARTICULAR
  PURPOSE.  IN NO EVENT WILL ANY OF THE AUTHORS OR COPYRIGHT HOLDERS
  BE LIABLE  FOR ANY DAMAGES CAUSED  BY THE USE OR  THE INABILITY TO
  USE, OF THE FREETYPE PROJECT.

2. Redistribution
-----------------

  This  license  grants  a  worldwide, royalty-free,  perpetual  and
  irrevocable right  and license to use,  execute, perform, compile,
  display,  copy,   create  derivative  works   of,  distribute  and
  sublicense the  FreeType Project (in  both source and  object code
  forms)  and  derivative works  thereof  for  any  purpose; and  to
  authorize others  to exercise  some or all  of the  rights granted
  herein, subject to the following conditions:

    o Redistribution of  source code  must retain this  license file
      (`FTL.TXT') unaltered; any  additions, deletions or changes to
      the original  files must be clearly  indicated in accompanying
      documentation.   The  copyright   notices  of  the  unaltered,
      original  files must  be  preserved in  all  copies of  source
      files.

    o Redistribution in binary form must provide a  disclaimer  that
      states  that  the software is based in part of the work of the
      FreeType Team,  in  the  distribution  documentation.  We also
      encourage you to put an URL to the FreeType web page  in  your
      documentation, though this isn't mandatory.

  These conditions  apply to any  software derived from or  based on
  the FreeType Project,  not just the unmodified files.   If you use
  our work, you  must acknowledge us.  However, no  fee need be paid
  to us.

3. Advertising
--------------

  Neither the  FreeType authors and  contributors nor you  shall use
  the name of the  other for commercial, advertising, or promotional
  purposes without specific prior written permission.

  We suggest,  but do not require, that  you use one or  more of the
  following phrases to refer  to this software in your documentation
  or advertising  materials: `FreeType Project',  `FreeType Engine',
  `FreeType library', or `FreeType Distribution'.

  As  you have  not signed  this license,  you are  not  required to
  accept  it.   However,  as  the FreeType  Project  is  copyrighted
  material, only  this license, or  another one contracted  with the
  authors, grants you  the right to use, distribute,  and modify it.
  Therefore,  by  using,  distributing,  or modifying  the  FreeType
  Project, you indicate that you understand and accept all the terms
  of this license.

4. Contacts
-----------

  There are two mailing lists related to FreeType:

    o freetype@nongnu.org

      Discusses general use and applications of FreeType, as well as
      future and  wanted additions to the  library and distribution.
      If  you are looking  for support,  start in  this list  if you
      haven't found anything to help you in the documentation.

    o freetype-devel@nongnu.org

      Discusses bugs,  as well  as engine internals,  design issues,
      specific licenses, porting, etc.

  Our home page can be found at

    https://www.freetype.org


--- end of FTL.TXT ---
```

The BDF and PCF drivers that are compiled in carry their own licenses
(`src/bdf/README`, `src/pcf/README` in FreeType 2.13.2):

BDF driver:

```text
Copyright (C) 2001-2002 by Francesco Zappa Nardelli

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

*** Portions of the driver (that is, bdflib.c and bdf.h):

Copyright 2000 Computing Research Labs, New Mexico State University
Copyright 2001-2002, 2011 Francesco Zappa Nardelli

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
THE COMPUTING RESEARCH LAB OR NEW MEXICO STATE UNIVERSITY BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT
OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR
THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

PCF driver:

```text
Copyright (C) 2000 by Francesco Zappa Nardelli

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

### 6.6 zlib

```text
Copyright notice:

 (C) 1995-2022 Jean-loup Gailly and Mark Adler

  This software is provided 'as-is', without any express or implied
  warranty.  In no event will the authors be held liable for any damages
  arising from the use of this software.

  Permission is granted to anyone to use this software for any purpose,
  including commercial applications, and to alter it and redistribute it
  freely, subject to the following restrictions:

  1. The origin of this software must not be misrepresented; you must not
     claim that you wrote the original software. If you use this software
     in a product, an acknowledgment in the product documentation would be
     appreciated but is not required.
  2. Altered source versions must be plainly marked as such, and must not be
     misrepresented as being the original software.
  3. This notice may not be removed or altered from any source distribution.

  Jean-loup Gailly        Mark Adler
  jloup@gzip.org          madler@alumni.caltech.edu
```

### 6.7 libpng

```text
COPYRIGHT NOTICE, DISCLAIMER, and LICENSE
=========================================

PNG Reference Library License version 2
---------------------------------------

 * Copyright (c) 1995-2024 The PNG Reference Library Authors.
 * Copyright (c) 2018-2024 Cosmin Truta.
 * Copyright (c) 2000-2002, 2004, 2006-2018 Glenn Randers-Pehrson.
 * Copyright (c) 1996-1997 Andreas Dilger.
 * Copyright (c) 1995-1996 Guy Eric Schalnat, Group 42, Inc.

The software is supplied "as is", without warranty of any kind,
express or implied, including, without limitation, the warranties
of merchantability, fitness for a particular purpose, title, and
non-infringement.  In no event shall the Copyright owners, or
anyone distributing the software, be liable for any damages or
other liability, whether in contract, tort or otherwise, arising
from, out of, or in connection with the software, or the use or
other dealings in the software, even if advised of the possibility
of such damage.

Permission is hereby granted to use, copy, modify, and distribute
this software, or portions hereof, for any purpose, without fee,
subject to the following restrictions:

 1. The origin of this software must not be misrepresented; you
    must not claim that you wrote the original software.  If you
    use this software in a product, an acknowledgment in the product
    documentation would be appreciated, but is not required.

 2. Altered source versions must be plainly marked as such, and must
    not be misrepresented as being the original software.

 3. This Copyright notice may not be removed or altered from any
    source or altered source distribution.


PNG Reference Library License version 1 (for libpng 0.5 through 1.6.35)
-----------------------------------------------------------------------

libpng versions 1.0.7, July 1, 2000, through 1.6.35, July 15, 2018 are
Copyright (c) 2000-2002, 2004, 2006-2018 Glenn Randers-Pehrson, are
derived from libpng-1.0.6, and are distributed according to the same
disclaimer and license as libpng-1.0.6 with the following individuals
added to the list of Contributing Authors:

    Simon-Pierre Cadieux
    Eric S. Raymond
    Mans Rullgard
    Cosmin Truta
    Gilles Vollant
    James Yu
    Mandar Sahastrabuddhe
    Google Inc.
    Vadim Barkov

and with the following additions to the disclaimer:

    There is no warranty against interference with your enjoyment of
    the library or against infringement.  There is no warranty that our
    efforts or the library will fulfill any of your particular purposes
    or needs.  This library is provided with all faults, and the entire
    risk of satisfactory quality, performance, accuracy, and effort is
    with the user.

Some files in the "contrib" directory and some configure-generated
files that are distributed with libpng have other copyright owners, and
are released under other open source licenses.

libpng versions 0.97, January 1998, through 1.0.6, March 20, 2000, are
Copyright (c) 1998-2000 Glenn Randers-Pehrson, are derived from
libpng-0.96, and are distributed according to the same disclaimer and
license as libpng-0.96, with the following individuals added to the
list of Contributing Authors:

    Tom Lane
    Glenn Randers-Pehrson
    Willem van Schaik

libpng versions 0.89, June 1996, through 0.96, May 1997, are
Copyright (c) 1996-1997 Andreas Dilger, are derived from libpng-0.88,
and are distributed according to the same disclaimer and license as
libpng-0.88, with the following individuals added to the list of
Contributing Authors:

    John Bowler
    Kevin Bracey
    Sam Bushell
    Magnus Holmgren
    Greg Roelofs
    Tom Tanner

Some files in the "scripts" directory have other copyright owners,
but are released under this license.

libpng versions 0.5, May 1995, through 0.88, January 1996, are
Copyright (c) 1995-1996 Guy Eric Schalnat, Group 42, Inc.

For the purposes of this copyright and license, "Contributing Authors"
is defined as the following set of individuals:

    Andreas Dilger
    Dave Martindale
    Guy Eric Schalnat
    Paul Schmidt
    Tim Wegner

The PNG Reference Library is supplied "AS IS".  The Contributing
Authors and Group 42, Inc. disclaim all warranties, expressed or
implied, including, without limitation, the warranties of
merchantability and of fitness for any purpose.  The Contributing
Authors and Group 42, Inc. assume no liability for direct, indirect,
incidental, special, exemplary, or consequential damages, which may
result from the use of the PNG Reference Library, even if advised of
the possibility of such damage.

Permission is hereby granted to use, copy, modify, and distribute this
source code, or portions hereof, for any purpose, without fee, subject
to the following restrictions:

 1. The origin of this source code must not be misrepresented.

 2. Altered versions must be plainly marked as such and must not
    be misrepresented as being the original source.

 3. This Copyright notice may not be removed or altered from any
    source or altered source distribution.

The Contributing Authors and Group 42, Inc. specifically permit,
without fee, and encourage the use of this source code as a component
to supporting the PNG file format in commercial products.  If you use
this source code in a product, acknowledgment is not required but would
be appreciated.
```

### 6.8 Oniguruma

```text
Oniguruma LICENSE
-----------------

Copyright (c) 2002-2021  K.Kosako  <kkosako0@gmail.com>
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE AUTHOR AND CONTRIBUTORS ``AS IS'' AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY
OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
SUCH DAMAGE.
```

### 6.9 z2d (MPL-2.0)

z2d is distributed under the Mozilla Public License 2.0. Its source code is
available at https://github.com/vancluever/z2d (commit
`8787d71bac42d9aab00428ccb37a4fd453418761`, the version libghostty was built
with). The full license is at https://mozilla.org/MPL/2.0/. Notice from z2d's
`LICENSE` file:

```text
Copyright © 2024-2026 Chris Marchesi

This Source Code is subject to the terms of the Mozilla Public License, v.2.0.
You should have received a copy of the MPL along with this library in the file
COPYING. If a copy of the MPL was not distributed with this file, You can
```

### 6.10 Unicode data (uucode)

uucode includes data derived from the Unicode Character Database and a UTF-8
decoder by Bjoern Hoehrmann. Notices from
https://github.com/jacobsandlund/uucode/tree/1fb73433bba5d93366c57f23ff2e9d7939746500/licenses:

```text
https://www.unicode.org/license.txt

UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2025 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```

```text
From https://bjoern.hoehrmann.de/utf-8/decoder/dfa/

Copyright (c) 2008-2009 Bjoern Hoehrmann <bjoern@hoehrmann.de>

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

### 6.11 SIL Open Font License 1.1

Applies to JetBrains Mono, Kawkab Mono, Inconsolata and Commit Mono. The
copyright lines are listed in sections 3 and 4.

```text
-----------------------------------------------------------
SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007
-----------------------------------------------------------

PREAMBLE
The goals of the Open Font License (OFL) are to stimulate worldwide
development of collaborative font projects, to support the font creation
efforts of academic and linguistic communities, and to provide a free and
open framework in which fonts may be shared and improved in partnership
with others.

The OFL allows the licensed fonts to be used, studied, modified and
redistributed freely as long as they are not sold by themselves. The
fonts, including any derivative works, can be bundled, embedded,
redistributed and/or sold with any software provided that any reserved
names are not used by derivative works. The fonts and derivatives,
however, cannot be released under any other type of license. The
requirement for fonts to remain under this license does not apply
to any document created using the fonts or their derivatives.

DEFINITIONS
"Font Software" refers to the set of files released by the Copyright
Holder(s) under this license and clearly marked as such. This may
include source files, build scripts and documentation.

"Reserved Font Name" refers to any names specified as such after the
copyright statement(s).

"Original Version" refers to the collection of Font Software components as
distributed by the Copyright Holder(s).

"Modified Version" refers to any derivative made by adding to, deleting,
or substituting -- in part or in whole -- any of the components of the
Original Version, by changing formats or by porting the Font Software to a
new environment.

"Author" refers to any designer, engineer, programmer, technical
writer or other person who contributed to the Font Software.

PERMISSION & CONDITIONS
Permission is hereby granted, free of charge, to any person obtaining
a copy of the Font Software, to use, study, copy, merge, embed, modify,
redistribute, and sell modified and unmodified copies of the Font
Software, subject to the following conditions:

1) Neither the Font Software nor any of its individual components,
in Original or Modified Versions, may be sold by itself.

2) Original or Modified Versions of the Font Software may be bundled,
redistributed and/or sold with any software, provided that each copy
contains the above copyright notice and this license. These can be
included either as stand-alone text files, human-readable headers or
in the appropriate machine-readable metadata fields within text or
binary files as long as those fields can be easily viewed by the user.

3) No Modified Version of the Font Software may use the Reserved Font
Name(s) unless explicit written permission is granted by the corresponding
Copyright Holder. This restriction only applies to the primary font name as
presented to the users.

4) The name(s) of the Copyright Holder(s) or the Author(s) of the Font
Software shall not be used to promote, endorse or advertise any
Modified Version, except to acknowledge the contribution(s) of the
Copyright Holder(s) and the Author(s) or with their explicit written
permission.

5) The Font Software, modified or unmodified, in part or in whole,
must be distributed entirely under this license, and must not be
distributed under any other license. The requirement for fonts to
remain under this license does not apply to any document created
using the Font Software.

TERMINATION
This license becomes null and void if any of the above conditions are
not met.

DISCLAIMER
THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL THE
COPYRIGHT HOLDER BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL
DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM
OTHER DEALINGS IN THE FONT SOFTWARE.
```
