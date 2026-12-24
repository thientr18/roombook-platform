# Architecture diagrams

RoomBook's architecture in three diagrams. [`roombook-architecture.html`](roombook-architecture.html) holds all three on one page, interactive; the images below are the same diagrams for reading on GitHub.

## The whole platform

![RoomBook on AWS: request path, releases and recovery](roombook-architecture.svg)

## The DevOps part

![RoomBook DevOps: build, release, watch and recover](roombook-devops.svg)

## The app part

![RoomBook app: request path, bookings and notices](roombook-app.svg)

## Files

| File | What it is |
| --- | --- |
| [`roombook-architecture.html`](roombook-architecture.html) | The page with the three diagrams. Download it and open it in a browser: open a diagram full screen, read each component's details, search, trace the route between two components and export PNG or SVG |
| [`roombook-architecture.svg`](roombook-architecture.svg), [`roombook-app.svg`](roombook-app.svg), [`roombook-devops.svg`](roombook-devops.svg) | The images above. They follow your light or dark theme |
| [`roombook-architecture.archify.md`](roombook-architecture.archify.md) | The page source |
| [`roombook.architecture.json`](roombook.architecture.json), [`roombook-app.architecture.json`](roombook-app.architecture.json), [`roombook-devops.architecture.json`](roombook-devops.architecture.json) | The diagram sources the page and the images are drawn from |
| [`hide-page-extras.py`](hide-page-extras.py) | Hides archify's answer box, Ask buttons, follow-up list and footer, so the page shows only the diagrams |
| [`archify-logo-icons.patch`](archify-logo-icons.patch) | A small change to archify that draws each product's logo where the box's type icon would be. Stock archify shows the logo only as a small corner badge |

## Render them again

The page and the images are drawn with [archify](https://github.com/tt-a1i/archify). With the archify skill installed, from this folder:

```bash
A=<archify>/bin   # <archify> is the folder of the installed skill

# Once: draw the logos as the box icons (made against archify 3.4, commit fdca69d)
patch -d <archify> -p2 < archify-logo-icons.patch

# The page
node $A/archify.mjs finalize explainer roombook-architecture.archify.md roombook-architecture.html --quality showcase
python3 hide-page-extras.py roombook-architecture.html   # show only the diagrams

# The images for GitHub, rendered in a scratch folder so the page is not replaced
tmp=$(mktemp -d)
for pair in roombook:roombook-architecture roombook-app:roombook-app roombook-devops:roombook-devops; do
  src=${pair%%:*}; name=${pair#*:}
  node $A/archify.mjs finalize architecture "$src.architecture.json" "$tmp/$name.html" --quality showcase
  node $A/export-svg.mjs "$tmp/$name.html" "$tmp/$name.svg" auto
  cp "$tmp/$name.svg" .
done
```

`finalize` checks each diagram and its layout; its receipts stay out of Git. Logos that archify does not bundle (AWS, Caddy, Nginx, Valkey, Bash) are fetched from the projects' own GitHub repositories, pinned to a commit and checked against a SHA-256 digest, so rendering needs internet access. Every box has a fixed place set with `pos`, so a new box needs a free spot. On a narrow screen the page says a diagram is too wide to read in place; open the interactive view to see it at full size.
