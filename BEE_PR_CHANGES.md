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

### Bee discovery mirrors Myna's service-filtered scan (Dec 18)

What: Omi's accessory discovery now surfaces a Bee bracelet that advertises its service with no name, the way Myna's scanner does.
- Dart (`native_bluetooth_discoverer.dart`): the discovery callback kept only named advertisers, so a nameless peripheral was dropped before the device-type check ever ran. It now also keeps a nameless advertiser when a supported service UUID identifies it. Narrowly gated by the existing `_isSupportedPeripheral`, so unrelated nameless advertisers (headphones, watches) are still dropped.
- Native iOS (`OmiBleManager.swift`): the discovery scan is unfiltered (`withServices: nil`), and iOS reports a 128-bit service UUID advertised only in its overflow area to a scan that filters on that UUID, not to an unfiltered one. Added a short Bee-service-filtered sweep (`03D5D5C4-...` and the 16-bit `D5C4`) interleaved into the discovery scan: 0.8 s of every 2 s. The unfiltered base scan keeps the rest of each cycle, so every other accessory still surfaces.

Why: on a brand-new account with a just-reset bracelet there is no saved-reconnect target, so the unfiltered discovery scan is the only path, and it missed a reset Bee (no name, service in overflow). The saved-reconnect scan already filtered on the Bee service; discovery did not.

Not changed: the saved-reconnect and presence-probe scans (already carried the Bee service). No other device's recognition rules changed.

Untested: BLE discovery can't be exercised without the bracelet. Unit tests cover the Dart recognition change; the native sweep timing is unverified on hardware, and whether her Omi pendant still pairs through the interleaved scan needs a real check.

### Recovery blob: unwrap Bee's base64 JSON envelope (Dec 18)

What: `beeRecoveryBlobFromResponse` (`bee_cloud_api.dart`) now descends into a base64 string whose bytes are themselves JSON, so it reaches the real `cipherText` inside Bee's envelope instead of handing the envelope to AES-GCM.

Why (confirmed from a live capture, not inferred): Bee's `GET /encryption/recovery` returns `{"ok":true,"blob":"<base64>"}`, and that `blob` decodes to a second JSON layer `{"cipherText":"<base64>","version":1}`. The extractor walked only the outer JSON and picked the longest base64 string, which was `blob`; it decoded that once to the inner JSON's bytes (not ciphertext) and passed those to `beeGcmOpen`, which read the first 12 bytes of `{"cipherText` as the IV and the JSON text as the ciphertext. GCM authentication failed for every passphrase and for both the modern and legacy keys, surfacing as "invalid passphrase." The real ciphertext (632 bytes) sits one level deeper in `cipherText`. The fix: when a base64 string decodes to valid JSON, walk that JSON too; raw ciphertext is not valid UTF-8 JSON, so it still falls through unchanged.

Not changed: the KDF (modern v2 then legacy v1), the passphrase normalization, the `[12-byte IV][ciphertext][16-byte tag]` framing, and the Bee-domain-only / no-redirect rules.

Untested beyond the unit tests: two new tests assert the extractor returns the inner `cipherText` from the real double-wrapped envelope and still reads a flat `cipherText`. Whether the v1 KDF and GCM framing then decrypt this account's `version:1` ciphertext can only be confirmed by a real fetch on the bracelet; if "invalid passphrase" persists after this fix, the next suspect is the v1 key derivation or the inner framing for `version:1`.

Omi PR: part of PR #27791. Omi's port needs the same envelope unwrap; the longest-base64 heuristic alone misses Bee's current `{cipherText, version}` wrapping.
