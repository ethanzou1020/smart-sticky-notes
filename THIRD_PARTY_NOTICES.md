# Third-party notices

SmartSticky is distributed under the MIT License (see [LICENSE](LICENSE)). It uses the following third-party components; their license texts are also kept in `Sources/SmartStickyCore/Resources/licenses/` and are copied into packaged app bundles.

| Component | Version | License | Copyright / notes |
|---|---|---|---|
| mathjs | 15.3.0 | Apache-2.0 | Copyright (C) 2013–2026 Jos de Jong and contributors. See `mathjs.LICENSE.txt`, `mathjs.bundle.LICENSE.txt`, `mathjs.NOTICE.txt`. |
| KeyboardShortcuts | 1.10.0 | MIT | Copyright (c) Sindre Sorhus. See `KeyboardShortcuts.LICENSE.txt`. |
| CoreXLSX | 0.14.2 | Apache-2.0 | See `CoreXLSX.LICENSE.txt`. |
| XMLCoder | 0.14.0 | MIT | See `XMLCoder.LICENSE.txt`. |
| ZIPFoundation | 0.9.21 | MIT | See `ZIPFoundation.LICENSE.txt`. |

Notices:

- `mathjs.browser.js` is bundled from the upstream `mathjs` package; `engine.js` is SmartSticky's own evaluation adapter and is not part of mathjs.
- Swift package versions are pinned in `Package.swift` and `Package.resolved`.
- No Apple sample code, closed-source calculator engine, or third-party sticky-note application source is included.
- The project was developed independently for personal use; the names of third-party products are used only for identification.

If you redistribute a build of this project, keep these notice files and the license texts together with the binary.
