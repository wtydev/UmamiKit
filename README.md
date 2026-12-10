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

UmamiKit sends product events from iOS, macOS, tvOS, watchOS and visionOS apps to
Umami v2 or v3. It is tracker-only: no admin API, no dashboard, no accounts, no
advertising identifiers, no cookies, and no disk cache. Zero dependencies, Swift
6 strict concurrency, about 1,200 lines of source.

- **One `track()` call per moment.** Synchronous, never blocks a frame.
- **Batched and quiet.** Events flush every 5 seconds, when a batch fills, or when
  the app goes to the background.
- **Pseudonymous by default.** One random UUID per install keeps sessions and
  funnels coherent without touching IDFA, IDFV, or anything about the device.
- **Nothing sensitive can leak by accident.** Unknown property keys are dropped,
  long strings and contact-detail shapes are dropped, and only an allowlist is
  forwarded.
- **Debug can never pollute production.** Debug builds read only the debug
  website ID; release builds read only the production one.
- **Unconfigured builds are silent no-ops.** Call sites never need an
  `if analyticsEnabled` branch.

## Requirements

- Swift 6.0 or later.
- iOS 16, macOS 13, tvOS 16, watchOS 9, or visionOS 1.
- Umami v2 or v3: self-hosted, or Umami Cloud.

## Install

In Xcode: **File → Add Package Dependencies** and enter
`https://github.com/wtydev/UmamiKit`.

Or in `Package.swift`:

```swift
.package(url: "https://github.com/wtydev/UmamiKit.git", from: "0.2.1")
```

The package ships `PrivacyInfo.xcprivacy`, which Xcode merges into your app's
privacy report. It declares Product Interaction, Coarse Location and a
non-linked User ID, all for analytics and none for tracking, plus the
`UserDefaults` required-reason API (`CA92.1`) used to store the install ID.

## Quick start

Add four keys to `Info.plist`:

```xml
<key>UmamiEndpointURL</key>       <string>https://metrics.example.com</string>
<key>UmamiWebsiteID</key>         <string>00000000-0000-0000-0000-000000000000</string>
<key>UmamiDebugWebsiteID</key>    <string>11111111-1111-1111-1111-111111111111</string>
<key>UmamiHostname</key>          <string>myapp.example.com</string>
```

| Key | Required | Notes |
| --- | --- | --- |
| `UmamiEndpointURL` | yes | HTTPS. Plain HTTP is accepted only in Debug, only for localhost. |
| `UmamiWebsiteID` | yes | The production website UUID from Umami. |
| `UmamiDebugWebsiteID` | in Debug | Without it, Debug builds send nothing, which is the point. |
| `UmamiHostname` | no | How the app appears in Umami. Defaults to the bundle identifier. |
| `UmamiAnonymousIDEnabled` | no | Set `false` to send no identifier at all. |
| `UmamiAdditionalPropertyKeys` | no | Array of strings added to the default property allowlist. |

For **Umami Cloud**, set `UmamiEndpointURL` to `https://cloud.umami.is` and use
the website UUID from the Cloud dashboard. Cloud does not expose `/api/batch`,
so the client detects that on the first send and switches to `/api/send` for the
rest of the session. Nothing else changes.

In Debug builds, rejected events, dropped properties, bot verdicts and
server-side batch failures are printed with a `[UmamiKit]` prefix. Release
builds are silent. Supply your own `diagnosticHandler` on `UmamiConfiguration`
to route them elsewhere.

Then:

```swift
import UmamiKit

// Once, during app startup.
UmamiClient.shared.startBackgroundFlushObserver()

// Anywhere, any thread, no await.
UmamiClient.shared.track(.onboardingStarted, url: "/onboarding")
UmamiClient.shared.track(.onboardingCompleted, url: "/onboarding")

UmamiClient.shared.trackPaywallStep(.paywallViewed, properties: ["source": "onboarding"])
UmamiClient.shared.trackPaywallStep(.paywallPlanSelected, properties: [
    "plan": "yearly",
    "hasTrial": true,
])
UmamiClient.shared.trackPaywallStep(.purchaseCompleted, properties: [
    "plan": "yearly",
    "product": "pro.yearly",
])

UmamiClient.shared.track("feature_used", url: "/library", properties: [
    "feature": "export",
    "count": 3,
])
```

`track` returns `false` when the event was rejected (bad name or URL) or
analytics is unconfigured. It is `@discardableResult`, so most call sites ignore
it.

The observer flushes inside a background task when the app is backgrounded and
is safe to call more than once. On platforms without UIKit (macOS, watchOS),
flush yourself when the app backgrounds:

```swift
.onChange(of: scenePhase) { _, phase in
    if phase == .background {
        Task { await UmamiClient.shared.flush() }
    }
}
```

## What it sends

One `POST {endpoint}/api/batch` with an array of envelopes (or, where batch is
unavailable, one `POST {endpoint}/api/send` per envelope):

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

`name` makes it a custom event. `url` is the virtual in-app screen, so Umami's
**Pages**, **Events** and **Funnels** reports work with no extra server work.

## How it behaves

- Events queue in memory and flush every 5 seconds, when `maxBatchSize` is
  reached, or on `flush()`.
- Posts to `/api/batch` when the instance has it. A non-collector reply (an HTML
  page with a 200, like Cloud's app shell) or a `404`/`405` switches the client
  to `/api/send`, one envelope per request, for the rest of the session. If
  `/api/send` also returns a non-collector page (a captive portal, say), the
  events are kept and retried.
- A failed upload is retried automatically with backoff (the flush interval,
  doubling up to one minute), not only on the next event.
- A `{"beep":"boop"}` reply means Umami classified the request as a bot and
  discarded it; the batch is dropped and a diagnostic is logged in Debug.
- A `4xx` drops the batch, because Umami rejected the payload itself, except
  `408`, `425` and `429`, which are retried. `5xx`, timeouts and offline keep the
  batch for the next attempt.
- Responses are validated as JSON, so a proxy login page or a wrong path can no
  longer look like a successful upload.
- The queue is bounded (`maxQueueSize`, default 200) and drops the oldest events
  when it overflows.
- Nothing is persisted. If the app is killed before a flush, those events are
  lost, which is the trade for never creating a data store on disk.
- Umami's `x-umami-cache` session token is captured from the reply and held in
  memory for the run of the app, so a network change mid-funnel does not split
  the session.

## Anonymous identifier

On first use the SDK creates one random UUID per install and stores it in
`UserDefaults` under `UmamiKit.anonymousID`. It is sent as `id`, which Umami
stores as `distinctId` and uses to group an install's events. Without it, Umami
falls back to IP plus user agent, so every phone behind the same carrier NAT
collapses into a single session and funnel numbers stop meaning anything.

- Not the advertising identifier, not the vendor identifier, not derived from
  hardware.
- Uninstalling clears it, so a reinstall looks like a new install.
- Never shared between apps, never used across websites.
- Disable with `identifierPolicy: .none` or `UmamiAnonymousIDEnabled = false`.

A Keychain-backed `UmamiIdentifierStore` makes it survive reinstalls. That is a
deliberate choice, not the default, because it makes the identifier more durable
than the app itself.

## Property rules

Only these keys are forwarded by default:

```
source step plan product trialDays hasTrial screen feature status
success count index entryPoint category duration isFirstRun
```

Values may be strings, integers, doubles or booleans. Strings over 64 characters
are dropped rather than truncated (truncating free text still leaks its start).
Event names are limited to 50 characters and URLs to 500, matching Umami's own
column limits. Values containing `@`, a newline, or seven or more digits are dropped as
likely contact details or identifiers.

Add app-specific keys with the `UmamiAdditionalPropertyKeys` Info.plist array
(used by `UmamiClient.shared`), or with a custom configuration:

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

## Standard events

`UmamiEventName` keeps every app reporting the same funnel:

```
onboarding_started, onboarding_step_completed, onboarding_completed,
paywall_viewed, paywall_plan_selected, paywall_purchase_tapped, paywall_dismissed,
trial_started, purchase_completed, purchase_cancelled, purchase_failed,
restore_completed, feature_used
```

Create the funnel in Umami with:

```
onboarding_started → onboarding_completed → paywall_viewed → trial_started → purchase_completed
```

## Self-hosting

Any box with Docker works. See [deploy/README.md](deploy/README.md) for a
compose file, Caddy TLS, a hardened bootstrap script, nightly `pg_dump`, provider
comparison, and restore steps.

```bash
scp -r deploy analytics:/root/
ssh analytics 'bash /root/deploy/bootstrap.sh'
```

## App Store privacy

- **App Tracking Transparency: not required.** No IDFA, no cross-app or
  cross-site tracking, no data broker.
- **App Privacy:** *Product Interaction*, *Identifiers → User ID* and
  *Location → Coarse Location*, each **Analytics**, **Not linked to you**,
  **Not used for tracking**. Umami looks up the request's IP address to country,
  region and city, so coarse location is collected even though the SDK never
  reads the device's location. Umami does not store the IP itself.
- The identifier is an app-generated UUID. Filing it under **Device ID** instead
  is also defensible; the important part is Identifiers, not linked, not tracking.
- **With Umami Cloud**, events go to Umami's infrastructure rather than yours.
  The payload and the answers above are identical.

## Limitations

- Tracker only. No stats queries, report generation, or website management.
- No offline replay, by design.
- WatchOS has no background observer; call `flush()` yourself.
- Session identity still includes IP and user agent on Umami's side, so a device
  that changes network starts a new session, though it keeps its `distinctId`.

## Development

```bash
swift build
swift test
```

40 tests cover the wire format, the allowlist and value heuristics, batching,
queue bounds, retry versus drop, the Cloud fallback, bot and non-collector
replies, the HTTP transport (through a stub `URLProtocol`), the anonymous
identifier, session token reuse, and debug/release isolation.

## License

MIT. See [LICENSE](LICENSE).

UmamiKit is an independent project, not affiliated with Umami Software.
