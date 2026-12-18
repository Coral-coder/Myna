#!/usr/bin/env python3
"""Sign the pure Omi build without Xcode's own account access.

Xcode's provisioning (-allowProvisioningUpdates) fails with "Authentication
failed" for this project, while the same App Store Connect key works against
the public API. So this script does the signing setup through the API:

  setup    reuse the CI's own Apple Distribution certificate (its private
           key is kept encrypted with the App Store Connect key in the
           Actions cache), making one only when no usable one is kept; make
           App Store profiles for the app, widget and watch app, install
           them, switch those three targets to manual signing, trim each
           target's entitlements to what its profile grants (printing every
           change), and write ExportOptions.plist.
  cleanup  delete those profiles and the keychain. It never revokes or
           deletes any certificate.

Why no revoke (Dec 18): the first version made a one-off certificate every
run and revoked it at the end, and each revoke made Apple email the owner
that a distribution certificate was revoked. Nothing here may revoke or
delete a certificate; the only certificate call that changes anything is the
one POST below, made only when no kept certificate can be used.
"""
import base64, glob, hashlib, json, os, plistlib, re, subprocess, sys, time, urllib.error, urllib.request

API = "https://api.appstoreconnect.apple.com"
TMP = os.environ["RUNNER_TEMP"]
STATE = os.path.join(TMP, "manual_signing_state.json")
KEPT = os.path.join(TMP, "dist-cert", "dist.enc")  # restored/saved by actions/cache
BUNDLE = "com.lightwave.myna"
TARGETS = {"Runner": BUNDLE, "BatteryWidget": BUNDLE + ".widget", "omiWatchApp": BUNDLE + ".watchapp"}
PBX = "app/ios/Runner.xcodeproj/project.pbxproj"


def b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=")


def token():
    kid, iss = os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"]
    keyfile = os.path.join(TMP, "ms_key.p8")
    with open(keyfile, "w") as f:
        f.write(os.environ["ASC_KEY"].strip() + "\n")
    now = int(time.time())
    h = b64(json.dumps({"alg": "ES256", "kid": kid, "typ": "JWT"}).encode())
    p = b64(json.dumps({"iss": iss, "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"}).encode())
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", keyfile], input=h + b"." + p,
                         capture_output=True, check=True).stdout
    os.remove(keyfile)
    i = 2 + (1 if der[1] & 0x80 else 0)
    rl = der[i + 1]; r = der[i + 2:i + 2 + rl]; j = i + 2 + rl
    sl = der[j + 1]; s = der[j + 2:j + 2 + sl]
    sig = r[-32:].rjust(32, b"\0") + s[-32:].rjust(32, b"\0")
    return (h + b"." + p + b"." + b64(sig)).decode()


TOK = None


def call(method, path, body=None):
    global TOK
    TOK = TOK or token()
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(API + path, data=data, method=method,
                                 headers={"Authorization": "Bearer " + TOK, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:800]


def run(*cmd, **kw):
    return subprocess.run(cmd, check=True, **kw)


def bundle_id(ident):
    st, body = call("GET", "/v1/bundleIds?limit=200&filter[identifier]=" + ident)
    if st == 200:
        for d in body["data"]:
            if d["attributes"]["identifier"] == ident:
                return d["id"]
    sys.exit("::error::Bundle ID %s is not registered (%s)" % (ident, st))


def target_configs(pbx):
    """Release-prod XCBuildConfiguration ids for each target we sign."""
    out = {}
    for m in re.finditer(r'\w{24} /\* (\S+) \*/ = \{\s*isa = PBXNativeTarget;(.*?)\n\t\t\};', pbx, re.S):
        name = m.group(1)
        if name not in TARGETS:
            continue
        lst = re.search(r'buildConfigurationList = (\w{24})', m.group(2)).group(1)
        lm = re.search(lst + r' /\*[^*]*\*/ = \{\s*isa = XCConfigurationList;(.*?)\n\t\t\};', pbx, re.S)
        for cid, cname in re.findall(r'(\w{24}) /\* ([^*]+?) \*/', lm.group(1)):
            if cname == "Release-prod":
                out[name] = cid
    missing = set(TARGETS) - set(out)
    if missing:
        sys.exit("::error::No Release-prod config found for " + ", ".join(sorted(missing)))
    return out


def cache_pass():
    # The App Store Connect key is a secret only this workflow has, so it
    # encrypts the kept private key.
    return hashlib.sha256(os.environ["ASC_KEY"].strip().encode()).hexdigest()


def kept_certificate(key_out):
    """(id, certificateContent) of the kept certificate if Apple still lists it
    as a valid distribution certificate; writes its private key to key_out."""
    if not os.path.exists(KEPT):
        print("No kept distribution certificate in the cache")
        return None, None
    env = dict(os.environ, MS_PASS=cache_pass())
    dec = subprocess.run(["openssl", "enc", "-d", "-aes-256-cbc", "-md", "sha256",
                          "-in", KEPT, "-pass", "env:MS_PASS"], capture_output=True, env=env)
    if dec.returncode != 0:
        print("The kept distribution certificate could not be decrypted")
        return None, None
    kept = json.loads(dec.stdout)
    st, body = call("GET", "/v1/certificates/" + kept["id"])
    if st != 200:
        print("Kept certificate", kept["id"], "is no longer listed (%s)" % st)
        return None, None
    a = body["data"]["attributes"]
    exp = a.get("expirationDate") or ""
    if a.get("certificateType") != "DISTRIBUTION" or (exp and exp[:10] <= time.strftime("%Y-%m-%d", time.gmtime(time.time() + 86400))):
        print("Kept certificate", kept["id"], "is not a usable distribution certificate")
        return None, None
    fd = os.open(key_out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(kept["key"])
    return kept["id"], a["certificateContent"]


def keep_certificate(cert_id, key_path):
    os.makedirs(os.path.dirname(KEPT), exist_ok=True)
    env = dict(os.environ, MS_PASS=cache_pass())
    payload = json.dumps({"id": cert_id, "key": open(key_path).read()}).encode()
    run("openssl", "enc", "-aes-256-cbc", "-md", "sha256", "-salt",
        "-out", KEPT, "-pass", "env:MS_PASS", input=payload, env=env)


def can_keep():
    """Round-trip a dummy through the same encryption before Apple is asked
    for a certificate, so one is never made that can't be kept."""
    env = dict(os.environ, MS_PASS=cache_pass())
    enc = subprocess.run(["openssl", "enc", "-aes-256-cbc", "-md", "sha256", "-salt", "-pass", "env:MS_PASS"],
                         input=b"check", capture_output=True, env=env)
    dec = subprocess.run(["openssl", "enc", "-d", "-aes-256-cbc", "-md", "sha256", "-pass", "env:MS_PASS"],
                         input=enc.stdout, capture_output=True, env=env)
    return enc.returncode == 0 and dec.returncode == 0 and dec.stdout == b"check"


def setup():
    team = os.environ["TEAM_ID"]
    build = os.environ.get("BUILD_NUMBER", "0")
    state = {"profiles": []}

    # 1. The CI's own Apple Distribution certificate, reused across runs.
    key = os.path.join(TMP, "ms_dist_key.pem")
    cert_id, cer_b64 = kept_certificate(key)
    if not cert_id:
        if not can_keep():
            sys.exit("::error::openssl can't encrypt the certificate key here, so no certificate was made")
        csr = os.path.join(TMP, "ms_dist.csr")
        run("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", csr,
            "-subj", "/CN=Myna CI/O=" + team, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        csr_text = open(csr).read()
        os.remove(csr)
        st, body = call("POST", "/v1/certificates", {"data": {"type": "certificates", "attributes": {
            "certificateType": "DISTRIBUTION", "csrContent": csr_text}}})
        if st != 201:
            sys.exit("::error::Apple refused a new distribution certificate (%s): %s" % (st, body))
        cert_id = body["data"]["id"]
        cer_b64 = body["data"]["attributes"]["certificateContent"]
        keep_certificate(cert_id, key)
        print("Made distribution certificate", cert_id, "(kept for later runs, never revoked)")
        out = os.environ.get("GITHUB_OUTPUT")
        if out:
            open(out, "a").write("new_cert=%s\n" % cert_id)
    else:
        print("Reusing distribution certificate", cert_id)
    state["certificate_used"] = cert_id
    json.dump(state, open(STATE, "w"))
    cer = os.path.join(TMP, "ms_dist.cer")
    open(cer, "wb").write(base64.b64decode(cer_b64))

    kc = os.path.join(TMP, "ms_signing.keychain-db")
    kcpw = os.urandom(18).hex()
    run("security", "create-keychain", "-p", kcpw, kc)
    run("security", "set-keychain-settings", "-lut", "21600", kc)
    run("security", "unlock-keychain", "-p", kcpw, kc)
    if subprocess.run(["security", "import", key, "-k", kc, "-A"]).returncode != 0:
        rsa = key + ".rsa"
        run("openssl", "rsa", "-in", key, "-out", rsa, "-traditional", stderr=subprocess.DEVNULL)
        run("security", "import", rsa, "-k", kc, "-A", "-t", "priv", "-f", "openssl")
        os.remove(rsa)
    run("security", "import", cer, "-k", kc, "-A")
    run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", kcpw, kc,
        stdout=subprocess.DEVNULL)
    current = subprocess.run(["security", "list-keychains", "-d", "user"], capture_output=True, text=True).stdout
    run("security", "list-keychains", "-d", "user", "-s", kc, *[k.strip().strip('"') for k in current.split()])
    os.remove(key)
    state["keychain"] = kc
    json.dump(state, open(STATE, "w"))
    ident = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning", kc],
                           capture_output=True, text=True).stdout
    print(ident)
    sha = re.search(r'\)\s+([0-9A-F]{40})\s+"Apple Distribution', ident)
    if not sha:
        sys.exit("::error::The new distribution identity is not usable in the keychain")
    sha = sha.group(1)

    # 2. App Store profiles for the three signed targets.
    pdirs = [os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles"),
             os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles")]
    for d in pdirs:
        os.makedirs(d, exist_ok=True)
    pbx = open(PBX).read()
    configs = target_configs(pbx)
    names, grants = {}, {}
    for target, ident in TARGETS.items():
        name = "Myna CI %s %s" % (build, target)
        st, body = call("POST", "/v1/profiles", {"data": {"type": "profiles",
            "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle_id(ident)}},
                              "certificates": {"data": [{"type": "certificates", "id": cert_id}]}}}})
        if st != 201:
            sys.exit("::error::Apple refused the %s profile (%s): %s" % (ident, st, body))
        state["profiles"].append(body["data"]["id"])
        json.dump(state, open(STATE, "w"))
        content = base64.b64decode(body["data"]["attributes"]["profileContent"])
        uuid = body["data"]["attributes"]["uuid"]
        for d in pdirs:
            open(os.path.join(d, uuid + ".mobileprovision"), "wb").write(content)
        tmpf = os.path.join(TMP, "ms_profile.mobileprovision")
        open(tmpf, "wb").write(content)
        decoded = subprocess.run(["security", "cms", "-D", "-i", tmpf], capture_output=True, check=True).stdout
        os.remove(tmpf)
        grants[target] = plistlib.loads(decoded)["Entitlements"]
        names[ident] = name
        print("Profile %s for %s grants: %s" % (name, ident, ", ".join(sorted(grants[target]))))

    # 3. Manual signing for those targets' Release-prod configs.
    sign_keys = re.compile(r'^\t\t\t\t("?CODE_SIGN_IDENTITY(\[[^\]]*\])?"?|CODE_SIGN_STYLE|"?PROVISIONING_PROFILE_SPECIFIER(\[[^\]]*\])?"?|DEVELOPMENT_TEAM) = [^\n]*;\n', re.M)
    for target, cid in configs.items():
        m = re.search(cid + r' /\* Release-prod \*/ = \{\s*isa = XCBuildConfiguration;\s*(?:baseConfigurationReference = [^;]+;\s*)?buildSettings = \{\n(.*?)\n\t\t\t\};', pbx, re.S)
        settings = sign_keys.sub("", m.group(1) + "\n").rstrip("\n")
        settings = ('\t\t\t\tCODE_SIGN_IDENTITY = "Apple Distribution";\n'
                    '\t\t\t\t"CODE_SIGN_IDENTITY[sdk=iphoneos*]" = "Apple Distribution";\n'
                    '\t\t\t\t"CODE_SIGN_IDENTITY[sdk=watchos*]" = "Apple Distribution";\n'
                    '\t\t\t\tCODE_SIGN_STYLE = Manual;\n'
                    '\t\t\t\tDEVELOPMENT_TEAM = %s;\n'
                    '\t\t\t\tPROVISIONING_PROFILE_SPECIFIER = "%s";\n' % (team, names[TARGETS[target]])) + settings
        pbx = pbx[:m.start(1)] + settings + pbx[m.end(1):]
        ent = re.search(r'CODE_SIGN_ENTITLEMENTS = "?([^";]+)"?;', settings)
        if ent:
            trim(os.path.join("app/ios", ent.group(1)), grants[target], target)
    open(PBX, "w").write(pbx)

    # 4. Export options for the same profiles.
    opts = {"method": "app-store-connect", "destination": "export", "teamID": team,
            "signingStyle": "manual", "signingCertificate": sha, "provisioningProfiles": names,
            "uploadSymbols": True, "manageAppVersionAndBuildNumber": False}
    plistlib.dump(opts, open(os.path.join(TMP, "ExportOptions.plist"), "wb"))
    print("Manual signing ready for", ", ".join(names))


def trim(path, granted, target):
    """Keep only what the profile grants; take the profile's value for push."""
    ents = plistlib.load(open(path, "rb"))
    for k in list(ents):
        if k not in granted:
            print("::warning::%s: dropped %s (not in its App Store profile)" % (target, k))
            del ents[k]
            continue
        g = granted[k]
        if isinstance(ents[k], str) and isinstance(g, str) and ents[k] != g:
            print("%s: %s %s -> %s (profile value)" % (target, k, ents[k], g))
            ents[k] = g
        elif isinstance(ents[k], list) and isinstance(g, list) and "*" not in g:
            keep = [v for v in ents[k] if v in g]
            if keep != ents[k]:
                print("::warning::%s: %s trimmed to %s (profile grants %s)" % (target, k, keep, g))
                ents[k] = keep
    plistlib.dump(ents, open(path, "wb"))


def cleanup():
    if not os.path.exists(STATE):
        return
    state = json.load(open(STATE))
    for pid in state.get("profiles", []):
        st, _ = call("DELETE", "/v1/profiles/" + pid)
        print("delete profile", pid, "->", st)
    if state.get("keychain"):
        subprocess.run(["security", "delete-keychain", state["keychain"]])
    os.remove(STATE)


if __name__ == "__main__":
    {"setup": setup, "cleanup": cleanup}[sys.argv[1]]()
