# Qwerky site

Website for **Qwerky**, a fast, native launcher for macOS. *Quicksilver, but qwerky.*

Static site served by GitHub Pages from the `gh-pages` branch of this repository. Edit `index.html` on that branch and push. The footer names the current version (Version 0.4.0): update it with each release.

## Demo video and screenshot

`demo.mp4`, `demo-poster.jpg` and `how-it-works.png` come from the app's own demo on `main`, which plays the real panel over scratch data. Build with `QWERKY_PROOFS=1 scripts/build.sh`, then record with `DEMO_KEEP=<file> scripts/demo-gif.sh`. `demo.mp4` is the 20 seconds after the recording's 1.5-second lead, as 800 × 600 H.264 at 30 fps with no sound, and `demo-poster.jpg` is its first frame. `how-it-works.png` is the top 800 × 500 of the still the demo saves after Tab (`QWERKY_DEMO_SHOTS=<folder> scripts/demo-gif.sh --dry`, file `verb.png`), converted to sRGB. Record both again when the panel changes.

## Analytics

The site, never the app, reports to its own PostHog project, named Qwerky. The snippet at the top of `index.html` carries the project's public token and turns on pageviews, page leaves, autocapture of clicks and exception capture; web vitals and dead clicks are turned on in the project's settings. Every link to `Qwerky.dmg` also sends a `dmg_download` event whose `placement` property names the section of the link: `top` (the hero), `install` or `support`. This counts clicks on the download links; GitHub's release download count, which the `metrics` branch saves daily, counts the files actually served, Homebrew installs included. The privacy note on the page says what the site collects: keep it in step with the snippet.

Requests go through a Cloudflare Worker instead of PostHog's own host, so a visit is still counted when a blocker hides posthog.com. The Worker in `proxy/worker.js` is PostHog's documented US Cloudflare Worker with one addition. It fetches PostHog's files without the page's `Origin` and caches them by address alone, so it adds the page's `Origin` as `Access-Control-Allow-Origin` when PostHog's answer has none. Without that, the browser rejects the remote config at `/array/<token>/config`, and the settings turned on in the PostHog project never reach the page. Publishing this branch does not update the Worker: after changing `proxy/worker.js`, run `node --test proxy/` and deploy it to Cloudflare again. `posthog.init` sets `api_host` to `https://qk-relay.jef-koslowski.workers.dev` and `ui_host` to `https://us.posthog.com`. The Worker does not rename the session recorder, web vitals or dead-click scripts, so filename rules in blockers still hide those. Blockers that load EasyPrivacy, such as uBlock Origin by default, still block event uploads to /i/v0/e/ and third-party beacons, so for those visitors only the first pageview of each page load arrives; clicks, page leaves, DMG download clicks and page errors do not.
