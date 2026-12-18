# Bee PR #27791: changes made after review, and why

Each entry: what changed, why, and whether it belongs in the PR.

## 2026-12-18: host check covers all of Bee's own domains
- Was: auth.beeai-services.com, or a host ending in .ce-beeai-services.com or .ce.bee.amazon.dev.
- Now: any host on beeai-services.com, ce-beeai-services.com or bee.amazon.dev (the domain itself or any subdomain). Anything else is refused. https on port 443 only, as before.
- Why: Bee can rename or add servers inside its own domains. A short fixed list breaks the key fetch for an account Bee points at a new server. The reviewer's intent (Bee hosts only, credentials never sent elsewhere) still holds: look-alikes such as beeai-services.com.evil.com or notbee.amazon.dev are refused, and tests cover both sides.
- Redirects: unchanged. Still never followed (followRedirects = false on every Bee request; test "a redirect is not followed").
- PR: yes. This touches the host restriction the reviewer accepted on Dec 18, so the PR reply must say why.

## 2026-12-18: key fetch logs each host's answer
- Logs the account host Bee names, any host it refused, each recovery path's HTTP status, and each host's key answer, to the app's Debug Logs. No tokens, passphrases or keys are logged.
- The error shown is now the account's own host's, not the last fallback's.
- Why: a new account's fetch said "no key was returned" with nothing showing which server answered what.
- PR: yes, as a diagnostics improvement.

## 2026-12-18: pop-up when a connected bracelet's audio can't be read
- Any setup result that stops audio (no key, wrong key, key refused, and so on) opens a pop-up. When the key is missing it says so, says no audio comes through until it's added, and says how to get it, with a button to the key page.
- Why: pairing showed "connected" with no audio and no prompt; the key status only showed on the key page.
- PR: related to the reviewer's open item 1 (no-audio, action-needed state), but this is the app-level pop-up only. The PR still needs Omi's own no-audio state plus a test.

## Myna-only (not for the PR)
- Reads a key Myna already saved on the phone (Myna keychain bridge).

## Build workflow only (not part of the Omi PR)

### Signing keeps one certificate and never revokes (Dec 18)
- What: `.github/scripts/manual_signing.py` and `testflight.yml` on this branch. Setup reuses the CI's own distribution certificate, whose private key is kept encrypted with the App Store Connect key in the Actions cache. It makes a new one only when none is kept or Apple no longer lists it. Cleanup deletes the build's profiles and keychain and never revokes or deletes a certificate.
- Why: the first version made a one-off certificate every run and revoked it at the end. Each revoke made Apple email that a distribution certificate was revoked (runs 50216831396 and 50223095548, certificates CGWV7AJ86Y and JGQ2NW2J45). Only the runs' own certificates were revoked.
- Not in the Omi PR: this file and workflow are Myna's own build setup.

### Myna test builds: Bee fetch follows the phone's proxy (Dec 18)
- What: with `--dart-define=MYNA_TEST_BUILD=true` (set only in Myna's TestFlight workflow), the Bee key fetch reads the phone's own proxy setting through a small native channel (`MynaSystemProxy` in AppDelegate.swift, `bee_system_proxy.dart`) and sends its requests through it. Debug Logs note which proxy was used (host and port only).
- Why: Dart's HttpClient only reads proxy environment variables, which an iOS app doesn't have, so the fetch always connected directly and a debugging proxy never saw it. We need that traffic visible to debug the recovery 404s.
- Not changed: the Bee-domain-only host check, no redirects, and certificate checks. There was no pinning to drop: the client already trusts the phone's own trusted roots plus Bee's CA.
- Omi PR: not part of PR #27791. Without the flag nothing changes.
