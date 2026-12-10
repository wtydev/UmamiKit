# Security policy

## Reporting a vulnerability

Use GitHub's private vulnerability reporting: **Security** tab → **Report a
vulnerability**. Please do not open a public issue for a security problem.

Expect an acknowledgement within a few days. There is no bug bounty.

## Scope

UmamiKit is a client library. The issues that matter most here:

- Anything that lets data the property allowlist was meant to block reach the
  analytics endpoint.
- Transport handling that could send events in cleartext, or to the wrong host.
- Injection through event names, screen URLs, or property keys.

Vulnerabilities in Umami itself belong upstream, at
[umami-software/umami](https://github.com/umami-software/umami/security).

## Supported versions

The latest release receives fixes. Before 1.0, that means the current minor
version.
