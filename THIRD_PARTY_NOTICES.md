# Third-party notices

CrabForge is licensed under LGPL-3.0-only (see [LICENSE](LICENSE) and [COPYING](COPYING)).
This file covers the Goose builds (release tags `goose-v*`). The executables contain the
third-party code listed below, compiled in. Full licence texts are in the
[`licenses/`](licenses) folder, which the release workflow copies into every package next to
this file.

## Code included in the CrabForge sources

### bcpack-rs

`core/ttpf/bcpack_bc7.goose` and `core/ttpf/bcpack_bc7_tables.goose` are a Goose port of the
BC7 block rebuild and its constant control/dictionary tables from
https://github.com/Ahmet-Dedeler/bcpack-rs (Copyright (c) 2026 Ahmet Dedeler), a clean-room
BCPack decoder that contains no game data, carried over from the C# edition's `BcPackBc7.cs`
and `Bc7.json`. The tables describe the BC7 block format and were fitted from decoded block
streams; they are not extracted assets. Used under the MIT License
([licenses/bcpack-rs-LICENSE-MIT.txt](licenses/bcpack-rs-LICENSE-MIT.txt)) or the Apache License
2.0 ([licenses/bcpack-rs-LICENSE-APACHE.txt](licenses/bcpack-rs-LICENSE-APACHE.txt)), at your option.

### Microsoft silicon-rans

`core/ttpf/bcpack_models.goose` holds the five rANS model tables (`base_table`,
`freq_table`, `rf_table`, `rs_table`, `rn_table`, 9 x 16 x 10 entries each) of
`mdu_minirans.v` from https://github.com/microsoft/silicon-rans. They were carried over
unchanged from the C# edition, where the 7,200 values were compared one by one with the
upstream file. Used under the MIT License ([licenses/silicon-rans-LICENSE.txt](licenses/silicon-rans-LICENSE.txt)):

```
MIT License

    Copyright (c) Microsoft Corporation.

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
    SOFTWARE
```

### BCnEncoder.NET

`core/ttpf/bcn.goose` (the BC1 to BC7 and BC6H block decoders) and
`core/ttpf/bptc_tables.goose` (the BC7/BC6H partition and anchor tables) are a port of the
decoders of BCnEncoder.NET 2.2.1 (https://github.com/Nominom/BCnEncoder.NET), which the C#
edition used as a library. BCnEncoder.NET is dual-licensed MIT OR Unlicense; it is used under
the Unlicense, and the MIT text is included as well
([licenses/BCnEncoder-LICENSE-MIT.txt](licenses/BCnEncoder-LICENSE-MIT.txt), Copyright 2020
Nomi Lakkala).

### Fonts, embedded in the GUI executable

| Font | Version | Licence | Copyright | Text |
|---|---|---|---|---|
| Inter (Regular, SemiBold) | 4.1 | SIL Open Font License 1.1 | © 2016 The Inter Project Authors | [licence](licenses/Inter-OFL-1.1.txt) |
| JetBrains Mono (Regular) | 2.304 | SIL Open Font License 1.1 | © 2020 The JetBrains Mono Project Authors | [licence](licenses/JetBrainsMono-OFL-1.1.txt) |
| Lucide icons (`lucide.ttf`) | lucide-static, 2026 | ISC | © 2026 Lucide Icons and Contributors | [licence](licenses/Lucide-LICENSE.txt) |

The font files are in `gui/fonts/` with their licences beside them.

## Components compiled into the executables

| Component | Version | In | Licence | Copyright | Text |
|---|---|---|---|---|---|
| Goose runtime (the C the Goose compiler emits around every program) | aardappel/goose `96bc6e2` | GUI, CLI, probe | Apache-2.0 | The Goose authors (https://github.com/aardappel/goose) | [licence](licenses/Goose-LICENSE.txt) |
| goose_gfx package (the `gfx`, `ui` and `audio` layers) | v2, as pinned by Goose `96bc6e2` | GUI | Apache-2.0 | The goose_gfx authors (https://github.com/aardappel/goose_gfx) | [licence](licenses/Goose-LICENSE.txt) |
| SDL (windowing, input, GPU, audio device, file dialogs) | 3.4.16, static | GUI | zlib | © 1997-2026 Sam Lantinga | [licence](licenses/SDL-LICENSE.txt) |
| Nuklear (immediate-mode widgets), with the stb libraries and the ProggyClean font it embeds | master, 36 commits after 4.13.3 | GUI | MIT or public domain (Unlicense); stb: MIT or public domain; ProggyClean: MIT | © 2017 Micha Mettke; stb: © 2017 Sean Barrett; ProggyClean: © 2004, 2005 Tristan Grimmer | [licence](licenses/Nuklear-LICENSE.txt) |
| libopus (Opus decoding of AWC audio) | Windows: 1.5.x from vcpkg, as `opus.dll` in the package. Linux: the system's `libopus.so.0`, not bundled | GUI, CLI | BSD-3-Clause | © 2001-2023 Xiph.Org, Skype Limited, Octasic, Jean-Marc Valin, Timothy B. Terriberry, CSIRO, Gregory Maxwell, Mark Borgerding, Erik de Castro Lopo, Mozilla, Amazon | [licence](licenses/opus-COPYING.txt) |

## Not distributed

TinyCC, which the Goose compiler embeds to run programs in-process during development, is not
part of any CrabForge executable. Test fixtures are synthetic. The C# edition's packages
(.NET, Avalonia, SkiaSharp, NAudio, SharpZipLib, Concentus and the rest) are listed in the
`THIRD_PARTY_NOTICES.md` of the C# edition's branch, `legacy`.
