# Security & Privacy

SmartSticky is a local-first macOS app. It does not include telemetry, accounts, cloud sync, or update checks.

## Secrets

- Never commit API keys, `.env` files, signing certificates, provisioning profiles, or exported keychains.
- The app stores the AI API key in the macOS Keychain. It is not written to `state.json`, logs, or this repository.
- 状态文件 `~/Library/Application Support/SmartSticky/state.json` is plaintext JSON (mode 0600). It can contain note bodies and Excel snapshots. Treat it as personal data.
- A shared release must not contain any `state.json`, `Library/Application Support`, Keychain items, or account information.

## Reporting

If you find a vulnerability, please open a private security advisory on GitHub (Security → Advisories) rather than filing a public issue with exploit details.

## Network and AI behavior

- `@AI` / `#AI` and the legacy advanced `✨` entry are the only features that intentionally send data to an AI endpoint.
- `@AI` requires an explicit Return key press on a line starting with `@AI` or `#AI`. It sends the current note text and the request to the configured OpenAI-compatible endpoint.
- Calculation results are computed locally (mathjs). `@AI` calculation requests return a formula, which is validated locally; open-ended requests return text, which should not be treated as verified facts.
- The app never writes to Excel.

## Supported versions

Security fixes are currently provided on a best-effort basis for the latest `0.2.x` release.
