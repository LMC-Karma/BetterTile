# BetterTile website

This branch holds the website at https://lmc-karma.github.io/BetterTile/. The
app lives on `main`. The two branches have separate histories. Do not merge
`gh-pages` into `main`.

Node.js 22 or later. No packages to install.

```sh
npm run build     # render the pages, check them, and export to dist/
npm run dev       # preview at http://127.0.0.1:4188/
```

- Edit the home page in `index.html` and `home.css`. The other pages also
  use the base styles in `styles.css`. The hand-written `404.html` uses
  absolute URLs because Pages serves it for any missing path.
- `script.js` handles the menu, demo selection and video playback. It also
  loads the selected poster and those near the viewport. Playback starts
  on a click. The overview keeps native seeking and full screen. `carousel.js`
  moves between the nine feature demos and tracks progress from each video.
  `motion.js` adds scroll effects and animates the FAQ.
  Check that only the visible demo plays and pausing stops progress.
  Replay starts the first demo in one click. With reduced motion, each demo
  waits for Play and Replay repeats only the selected demo.
  Block the main script and check the site links, download and native video controls.
- Product facts for the build: `content.mjs`. Brand page markup: `render.mjs`.
- Generated files (`brand.html`, `sitemap.xml`, `robots.txt`, identity SVGs)
  are committed, because Pages serves the branch root. Do not edit them by
  hand. Do not commit `dist/`.
- Every Download link opens `DOWNLOAD_URL` in `content.mjs`, so the site shows
  no version, date or size and needs no change for a new release. In the
  hand-written pages, mark each Download link with `data-download`. The build
  writes `DOWNLOAD_URL` into its `href` and rebuilds the home page's JSON-LD,
  so commit the pages after `npm run build`. The check fails if a Download
  link has another URL or no `data-download`.
- The check also fails if a local reference is missing or if a page,
  stylesheet or script loads anything from another origin.
- Pages publishes with **Deploy from a branch**, `gh-pages`, `/ (root)`. Keep
  `.nojekyll`.

The site has no analytics and loads no third-party resources. See
[acknowledgements](https://lmc-karma.github.io/BetterTile/acknowledgements.html)
for credits and licenses.
