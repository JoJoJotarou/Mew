# Third-Party Notices & Licenses

Mew is free software licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE) for the full license text and [https://github.com/JoJoJotarou/Mew](https://github.com/JoJoJotarou/Mew) for the complete source code.

This document lists all third-party components and Swift package dependencies bundled with or distributed inside Mew.

## Summary

| Component | Version | License | Source |
| --- | --- | --- | --- |
| Mew | — | GPL-3.0 | https://github.com/JoJoJotarou/Mew |
| mihomo | `v1.19.34` | GPL-3.0 | https://github.com/MetaCubeX/mihomo/tree/v1.19.34 |
| meta-rules-dat | `f378ba89c314450fab523fbe913850b54902d8ab` | GPL-3.0 / CC BY-SA 4.0 (MaxMind GeoLite2) | https://github.com/MetaCubeX/meta-rules-dat/tree/f378ba89c314450fab523fbe913850b54902d8ab |
| Natural Earth | `1:50m Land (v5.1.2)` | Public Domain | https://www.naturalearthdata.com/ |
| Sparkle | `2.10.0` | MIT | https://github.com/sparkle-project/Sparkle/tree/2.10.0 |
| Yams | `6.3.0` | MIT | https://github.com/jpsim/Yams/tree/6.3.0 |
| KeyboardShortcuts | `3.1.0` | MIT | https://github.com/sindresorhus/KeyboardShortcuts/tree/3.1.0 |

---

## Bundled Core & Data Components

### mihomo (`v1.19.34`)

- **License:** GNU General Public License v3.0 (GPL-3.0)
- **Copyright:** Copyright (C) MetaCubeX and contributors
- **Source:** https://github.com/MetaCubeX/mihomo/tree/v1.19.34
- **Distribution Note:** Mew bundles an unmodified upstream `mihomo` binary (re-signed for macOS distribution only) and communicates with it as a separate helper process. The full GPL-3.0 license text is included in [LICENSE](LICENSE) and inside the application bundle (`GPL-3.0.txt`).

### meta-rules-dat (`f378ba89c314450fab523fbe913850b54902d8ab`)

- **License:** GPL-3.0 (`MetaCubeX/meta-rules-dat`) and upstream data licenses including CC BY-SA 4.0 for GeoLite2 data created by MaxMind (<https://www.maxmind.com>) and V2Ray `domain-list-community`
- **Source:** https://github.com/MetaCubeX/meta-rules-dat/tree/f378ba89c314450fab523fbe913850b54902d8ab
- **Distribution Note:** Bundled GeoIP (`geoip.metadb`, `geoip.dat`) and GeoSite (`geosite.dat`) databases used by the mihomo core. Includes GeoLite2 data created by MaxMind, available from https://www.maxmind.com.

### Natural Earth (`1:50m Land`, `v5.1.2`)

- **License:** Public Domain
- **Source:** https://www.naturalearthdata.com/
- **Distribution Note:** Derived offline dot-matrix world land mask (`world-land.bin`) used by the flight-arc traffic chart.

---

## Swift Package Dependencies

### Sparkle (`2.10.0`)

- **License:** MIT License
- **Copyright:** Copyright (c) Andy Matuschak and Sparkle Project contributors
- **Source:** https://github.com/sparkle-project/Sparkle/tree/2.10.0

### Yams (`6.3.0`)

- **License:** MIT License
- **Copyright:** Copyright (c) JP Simard
- **Source:** https://github.com/jpsim/Yams/tree/6.3.0

### KeyboardShortcuts (`3.1.0`)

- **License:** MIT License
- **Copyright:** Copyright (c) Sindre Sorhus
- **Source:** https://github.com/sindresorhus/KeyboardShortcuts/tree/3.1.0

---

## MIT License Text (Applies to Sparkle, Yams, and KeyboardShortcuts)

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
