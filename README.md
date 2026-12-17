# Qwerky site

Website for **Qwerky**, a fast, native launcher for macOS. *Quicksilver, but qwerky.*

Static site served by GitHub Pages from the `gh-pages` branch of this repository. Edit `index.html` on that branch and push. The footer names the current version (Version 0.4.0): update it with each release.

## Analytics

The site, never the app, reports to its own PostHog project, named Qwerky. The snippet at the top of `index.html` carries the project's public token and turns on pageviews, page leaves, autocapture of clicks and exception capture; web vitals and dead clicks are turned on in the project's settings. Every link to `Qwerky.dmg` also sends a `dmg_download` event whose `placement` property names the section of the link: `top` (the hero), `install` or `support`. This counts clicks on the download links; GitHub's release download count, which the `metrics` branch saves daily, counts the files actually served, Homebrew installs included. The privacy note on the page says what the site collects: keep it in step with the snippet.
