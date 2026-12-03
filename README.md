# MailFilter

A native macOS app and bundled MailKit extension that keeps Apple Mail Inboxes focused using **on-device Apple Intelligence** (`FoundationModels`) — with **zero cloud AI calls**, **zero OAuth**, and **zero stored mail passwords**.

> Inspired by [**Mail Triage**](https://github.com/bigdoodr/MailTriage), built by my colleague [Casey Scruggs (@bigdoodr)](https://github.com/bigdoodr).

![Activity View](docs/screenshots/activity.png)

## Features

- **100% On-Device Filtering:** Uses macOS `FoundationModels` (`SystemLanguageModel`) locally on Apple Silicon (with an optional local-only Ollama fallback) to evaluate incoming email against your plain-English rules.
- **Instant MailKit Extension:** Receives real-time new-mail notifications from Apple Mail via a sandboxed App Group drop-box (`MailFilterExtension.appex`) with automatic background safety-net checks.
- **Safe & Reversible:** Starts in **Training Mode (Dry Run)**, protects replied threads and Contacts (`KnownSenders`), caps automatic retries, and restores any filtered message back to Inbox in one click.
- **Per-Sender Smart Notes & Nuanced Domains:** Teach Apple Intelligence custom per-sender rules (`Why?` / `Teach Why`) or mark entire work/school domains under **Nuanced Domains** so MailFilter always inspects both Subject and Body before filtering.
- **AI Insights & Learning Proof:** Tracks deterministic rule hits vs. on-device AI calls and your override agreement rate over the last 7 days.
- **Prominent Error & Status Alerts:** Surfaces Apple Mail timeouts or offline errors cleanly with one-click **Retry Now** and **Log** access.

| AI Insights | Prominent Alerts |
|---|---|
| ![AI Insights](docs/screenshots/insights.png) | ![Prominent Alerts](docs/screenshots/alerts.png) |

## Requirements

- macOS 26.0 or later (Apple Silicon)
- Apple Intelligence enabled in **System Settings → Apple Intelligence & Siri**
- Apple Mail (`Mail.app`) configured with your accounts

## Installation

1. Download the latest `MailFilter-<version>.pkg` from [GitHub Releases](https://github.com/kfattic/MailFilter-Public/releases/latest).
2. Run the installer, then open **MailFilter** from `/Applications`.
3. Enable **MailFilter** under **Mail → Settings → Extensions**.
4. Keep **Training Mode (Dry Run)** on for a few days while you train it with **Keep & Allow** and **Filter**.

Automatic updates are delivered from GitHub Releases via Sparkle 2 (`Check for Updates…`).

## Building from Source

```bash
swift test --disable-sandbox
bash scripts/build.sh
```

For signed & notarized builds with Sparkle enabled, pass `TEAM_ID`, `SIGNING_IDENTITY`, `NOTARY_PROFILE`, and `SPARKLE_PUBLIC_KEY` to `scripts/build.sh --notarize`.

## License

MIT License — see [LICENSE](LICENSE).
