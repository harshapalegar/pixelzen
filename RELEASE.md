# Release Checklist

## Configure

- Create the local app/site config: `Scripts/configure-launch-local.sh`.
- Create `site/config.js` from `site/config.example.js`.
- Set `downloadURL` to the hosted DMG location.
- Confirm `PIXELZEN_SITE_URL=https://pixelzen.app`.
- Confirm the Apple Developer account has the `com.pixelzen.local` app identifier; enable the iCloud Documents container `iCloud.com.pixelzen.app`.

## Verify

```bash
Scripts/run-checks.sh
swift build --disable-sandbox -c debug --product PixelZen
swift test --disable-sandbox
node --check site/app.js
node --check site/config.example.js
bash -n Scripts/*.sh
Scripts/launch-readiness.sh
```

## Build

```bash
Scripts/build-distributions.sh release
Scripts/prepare-download-site.sh release
Scripts/generate-appcast.sh dist/releases site/appcast.xml
```

## Deploy

```bash
Scripts/deploy-site.sh
```
