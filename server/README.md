# Powwot download page

Files under `public/download/` are served at https://powwot.dorkforce.com/download/.

- `index.html` — download page (navy and gold). Reads `version.json` for the latest build.
- `qr.svg` — static QR code for https://powwot.dorkforce.com/download/
- `version.json` — `{versionName, versionCode, apkUrl, sha256, notes, minSupported}` (not committed; written by `tools/publish_release.py`)
- the APK itself (not committed)

`versionCode` is the Android build number (the number after `+` in `pubspec.yaml`). The app offers an update when it is higher than the installed build, downloads `apkUrl` (HTTPS only), and refuses to install unless the file's SHA-256 equals `sha256`. Builds older than `minSupported` get a required, non-dismissable update.

```bash
python3 server/tools/publish_release.py PATH/TO/Powwot-x.y.z-N-YYYYMMDD.apk \
    --version-name x.y.z --version-code N --notes "What changed" \
    --out /workspace/deploy/powwot-YYYYMMDD
```

Upload `download/<apk>`, then `download/version.json` last so the app and page only see the new version once the APK is in place. Nothing in this folder is deployed automatically.

## Security headers (`public/.htaccess`)

Same header set as the other DorkForce sites (HSTS, CSP, nosniff, X-Frame-Options, Referrer-Policy, Permissions-Policy, COOP/CORP) plus deny rules
for `error_log` and backup/dump copies. The CSP is `default-src 'none'` and allows only the SHA-256 hash of the download page's single inline
`<script>`. If you edit that script in `download/index.html`, recompute the hash and update `script-src`, or the page's version info stops loading:

```bash
python3 - <<'PY'
import re, hashlib, base64
s = open('server/public/download/index.html', encoding='utf-8').read()
for m in re.findall(r'<script>(.*?)</script>', s, re.S):
    print("'sha256-" + base64.b64encode(hashlib.sha256(m.encode()).digest()).decode() + "'")
PY
```

Merge the block into the live `/home/jkhgpbgg/powwot.dorkforce.com/.htaccess` (keep any rules already there) after backing it up.

