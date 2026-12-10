<p align="center">
  <img src="Assets/icon-256.png" width="120" alt="UmamiKit icon">
</p>

<h1 align="center">UmamiKit</h1>

<p align="center">
  <i>Minimal, privacy-first product analytics for Apple platforms: no cookies, no advertising IDs,
  backed by Umami, self-hosted or <a href="https://docs.umami.is/docs/cloud">in the cloud</a>.</i>
</p>

<p align="center">
  <a href="https://github.com/wtydev/UmamiKit/releases"><img src="https://img.shields.io/github/v/release/wtydev/UmamiKit?sort=semver" alt="Release"></a>
  <a href="https://github.com/wtydev/UmamiKit/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/wtydev/UmamiKit/ci.yml?branch=main&label=build" alt="Build"></a>
  <a href="https://swift.org"><img src="https://img.shields.io/badge/swift-6.0-orange" alt="Swift 6.0"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License"></a>
</p>

<p align="center">
  <a href="#-install">Install</a> ·
  <a href="#-quick-start">Quick start</a> ·
  <a href="#-privacy">Privacy</a> ·
  <a href="#-how-it-works">How it works</a> ·
  <a href="#-self-hosting">Self-hosting</a>
</p>

UmamiKit sends product events from your Apple-platform apps to [Umami](https://umami.is) v2 or v3.
It is **tracker-only**: no admin API, no dashboard, no accounts, no advertising identifiers,
no cookies, no disk cache. Zero dependencies, Swift 6 strict concurrency, about 1,200 lines.

## ✨ Features

| | |
| --- | --- |
| ⚡ **One call per moment** | `track()` is synchronous and never blocks a frame. |
| 📦 **Batched and quiet** | Flushes every 5 seconds, when a batch fills, or when the app backgrounds. |
| 🕵️ **Pseudonymous** | One random UUID per install. No IDFA, no IDFV, nothing about the device. |
| 🛡️ **Leak-resistant** | Unknown keys, long strings and contact-detail shapes are dropped. Only an allowlist is sent. |
| 🧪 **Debug stays out of prod** | Debug builds use only the debug website ID, release builds only the production one. |
| 🔇 **No-op when unconfigured** | No `if analyticsEnabled` branches at call sites. |
| ☁️ **Self-hosted or Cloud** | Uses `/api/batch` when available and falls back to `/api/send` on Umami Cloud. |

## 📱 Requirements

| Platform | Minimum |
| --- | --- |
| iOS | 16 |
| macOS | 13 |
| tvOS | 16 |
| watchOS | 9 |
| visionOS | 1 |

Swift 6.0 or later, and Umami v2 or v3 (self-hosted or [Umami Cloud](https://docs.umami.is/docs/cloud)).

## 📦 Install

In Xcode: **File → Add Package Dependencies** and enter `https://github.com/wtydev/UmamiKit`.

Or in `Package.swift`:

```swift
.package(url: "https://github.com/wtydev/UmamiKit.git", from: "0.2.1")
```

The package ships a `PrivacyInfo.xcprivacy` that Xcode merges into your app's privacy report
(see [Privacy](#-privacy)).

## 🚀 Quick start

### 1. Configure `Info.plist`

```xml
<key>UmamiEndpointURL</key>       <string>https://metrics.example.com</string>
<key>UmamiWebsiteID</key>         <string>00000000-0000-0000-0000-000000000000</string>
<key>UmamiDebugWebsiteID</key>    <string>11111111-1111-1111-1111-111111111111</string>
<key>UmamiHostname</key>          <string>myapp.example.com</string>
```

| Key | Required | Notes |
| --- | :---: | --- |
| `UmamiEndpointURL` | ✅ | HTTPS. Plain HTTP only in Debug, only for localhost. |
| `UmamiWebsiteID` | ✅ | Production website UUID from Umami. |
| `UmamiDebugWebsiteID` | Debug | Without it, Debug builds send nothing, which is the point. |
| `UmamiHostname` | | How the app appears in Umami. Defaults to the bundle identifier. |
| `UmamiAnonymousIDEnabled` | | Set `false` to send no identifier at all. |
| `UmamiAdditionalPropertyKeys` | | Array of strings added to the default property allowlist. |

> ☁️ **Umami Cloud:** set `UmamiEndpointURL` to `https://cloud.umami.is` and use the website UUID
> from the Cloud dashboard. Cloud has no `/api/batch`, so the client switches to `/api/send`
> after the first send. Nothing else changes.

### 2. Track events

```swift
import UmamiKit

// Once, during app startup.
UmamiClient.shared.startBackgroundFlushObserver()

// Anywhere, any thread, no await.
UmamiClient.shared.track(.onboardingStarted, url: "/onboarding")

UmamiClient.shared.trackPaywallStep(.paywallPlanSelected, properties: [
    "plan": "yearly",
    "hasTrial": true,
])

UmamiClient.shared.track("feature_used", url: "/library", properties: [
    "feature": "export",
    "count": 3,
])
```

`track` returns `false` when the event was rejected (bad name or URL) or analytics is
unconfigured. It is `@discardableResult`, so most call sites ignore it.

### 3. Flush on background

On iOS, tvOS and visionOS, `startBackgroundFlushObserver()` flushes inside a background task and is
safe to call more than once. On macOS and watchOS, flush yourself:

```swift
.onChange(of: scenePhase) { _, phase in
    if phase == .background {
        Task { await UmamiClient.shared.flush() }
    }
}
```

### 🐛 Debug diagnostics

In Debug builds, rejected events, dropped properties, bot verdicts and server-side batch failures
are printed with a `[UmamiKit]` prefix. Release builds are silent. Set `diagnosticHandler` on
`UmamiConfiguration` to route them elsewhere.

## 🔒 Privacy

### Property rules

Only these keys are forwarded by default:

```
source step plan product trialDays hasTrial screen feature status
success count index entryPoint category duration isFirstRun
```

- Values may be strings, integers, doubles or booleans.
- Strings over 64 characters are dropped, not truncated (truncating free text still leaks its start).
- Values containing `@`, a newline, or seven or more digits are dropped as likely contact details.
- Event names max 50 characters, URLs max 500, matching Umami's own column limits.

Add your own keys with the `UmamiAdditionalPropertyKeys` Info.plist array (used by
`UmamiClient.shared`), or with a custom configuration:

```swift
let configuration = UmamiConfiguration(
    endpoint: URL(string: "https://metrics.example.com")!,
    websiteID: "00000000-0000-0000-0000-000000000000",
    hostname: "myapp.example.com",
    allowedPropertyKeys: UmamiDefaults.allowedPropertyKeys.union(["tier"])
)!

let analytics = UmamiClient(configuration: configuration)
analytics.track("settings_changed", url: "/settings", properties: ["tier": "pro"])
```

### Anonymous identifier

On first use the SDK creates one random UUID per install and stores it in `UserDefaults` under
`UmamiKit.anonymousID`. It is sent as `id`, which Umami stores as `distinctId` to group an
install's events. Without it, Umami falls back to IP plus user agent, so every phone behind the
same carrier NAT collapses into one session and funnel numbers stop meaning anything.

- ✅ Not the advertising identifier, not the vendor identifier, not derived from hardware.
- ✅ Uninstalling clears it; a reinstall looks like a new install.
- ✅ Never shared between apps, never used across websites.
- ⚙️ Disable with `identifierPolicy: .none` or `UmamiAnonymousIDEnabled = false`.

A Keychain-backed `UmamiIdentifierStore` makes it survive reinstalls. That is a deliberate opt-in,
because it makes the identifier more durable than the app itself.

### App Store privacy answers

| Question | Answer |
| --- | --- |
| App Tracking Transparency | **Not required.** No IDFA, no cross-app or cross-site tracking. |
| Product Interaction | Analytics, not linked to you, not used for tracking |
| Identifiers → User ID | Analytics, not linked to you, not used for tracking |
| Location → Coarse Location | Analytics, not linked to you, not used for tracking |

Umami looks up the request's IP to country, region and city, so coarse location is collected even
though the SDK never reads the device's location. Umami does not store the IP itself. The
identifier is an app-generated UUID; filing it under **Device ID** is also defensible. With Umami
Cloud, events go to Umami's infrastructure instead of yours, with identical payloads and answers.

## 🔧 How it works

### What it sends

One `POST {endpoint}/api/batch` with an array of envelopes (or, where batch is unavailable, one
`POST {endpoint}/api/send` per envelope):

```json
[
  {
    "type": "event",
    "payload": {
      "website": "00000000-0000-0000-0000-000000000000",
      "hostname": "myapp.example.com",
      "url": "/paywall",
      "title": "Paywall",
      "name": "paywall_viewed",
      "data": { "source": "onboarding", "hasTrial": true },
      "language": "en-US",
      "id": "6f1c2a5e-7d3b-4c48-9a21-0e5f8b7c1d42"
    }
  }
]
```

`name` makes it a custom event. `url` is the virtual in-app screen, so Umami's **Pages**,
**Events** and **Funnels** reports work with no extra server work.

### Delivery behavior

| Situation | What happens |
| --- | --- |
| Normal | Events queue in memory, flush every 5 s, when `maxBatchSize` is reached, or on `flush()`. |
| `/api/batch` missing (`404`/`405`, or an HTML page with a `200`) | Switch to `/api/send`, one envelope per request, for the rest of the session. |
| `/api/send` also answers with a non-Umami page (captive portal) | Keep the events and retry. |
| Offline, timeout, `5xx`, `408`, `425`, `429` | Keep the batch and retry with backoff (flush interval, doubling up to 1 minute). |
| Other `4xx` | Drop the batch: Umami rejected the payload itself. |
| `{"beep":"boop"}` | Umami flagged the request as a bot and discarded it. The batch is dropped and a Debug diagnostic is logged. |
| Queue full | Oldest events are dropped (`maxQueueSize`, default 200). |
| App killed before a flush | Those events are lost. Nothing is persisted, by design. |

Umami's `x-umami-cache` session token is captured from the reply and kept in memory for the run of
the app, so a network change mid-funnel does not split the session.

### Standard events

`UmamiEventName` keeps every app reporting the same funnel:

```
onboarding_started, onboarding_step_completed, onboarding_completed,
paywall_viewed, paywall_plan_selected, paywall_purchase_tapped, paywall_dismissed,
trial_started, purchase_completed, purchase_cancelled, purchase_failed,
restore_completed, feature_used
```

A funnel to create in Umami:

```
onboarding_started → onboarding_completed → paywall_viewed → trial_started → purchase_completed
```

## 🏠 Self-hosting

Any box with Docker works. See [deploy/README.md](deploy/README.md) for a compose file, Caddy TLS,
a hardened bootstrap script, nightly `pg_dump`, provider comparison, and restore steps.

```bash
scp -r deploy analytics:/root/
ssh analytics 'bash /root/deploy/bootstrap.sh'
```

## ⚠️ Limitations

- Tracker only. No stats queries, report generation, or website management.
- No offline replay, by design.
- macOS and watchOS have no background observer; call `flush()` yourself.
- Session identity still includes IP and user agent on Umami's side, so a device that changes
  network starts a new session, though it keeps its `distinctId`.

## 🧑‍💻 Development

```bash
swift build
swift test
```

40 tests cover the wire format, the allowlist and value heuristics, batching, queue bounds, retry
versus drop, the Cloud fallback, bot and non-collector replies, the HTTP transport (through a stub
`URLProtocol`), the anonymous identifier, session token reuse, and debug/release isolation.

## 📄 License

MIT. See [LICENSE](LICENSE).

<sub>UmamiKit is an independent project, not affiliated with Umami Software.</sub>
