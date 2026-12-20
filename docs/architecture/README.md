# Architecture diagram

![RoomBook on AWS: request path, releases and recovery](roombook-architecture.svg)

One EC2 server in Singapore runs staging and production behind Cloudflare. The diagram follows three paths:

- **A request**: employees reach Caddy through Cloudflare's proxy, and Caddy sends `/api/*` to the live colour of the api, which writes bookings to PostgreSQL.
- **A release**: a pull request is checked, the merge builds and signs an image, and GitHub asks Systems Manager to run `deploy.sh` on the server. No AWS key is stored anywhere, and nothing connects to the server over SSH.
- **Recovery**: backups go to S3 and telemetry goes to Grafana Cloud, so both survive the server, which is destroyed after every work session and rebuilt from code.

It shows the target design. Terraform is built; the server configuration, signed releases, backups and monitoring follow in the next steps of the project.

| File | What it is |
| --- | --- |
| [`roombook-architecture.svg`](roombook-architecture.svg) | The image above. It follows your light or dark theme |
| [`roombook-architecture.html`](roombook-architecture.html) | The interactive version. Download it and open it in a browser to search the components, trace the route between two of them, read each one's details and export PNG or SVG |
| [`roombook.architecture.json`](roombook.architecture.json) | The source. Change this file, then render both files again |

## Render it again

The diagram is drawn with [archify](https://github.com/tt-a1i/archify). With the archify skill installed, from this folder:

```bash
node <archify>/bin/archify.mjs finalize architecture roombook.architecture.json roombook-architecture.html --quality showcase
node <archify>/bin/export-svg.mjs roombook-architecture.html roombook-architecture.svg auto
```

`<archify>` is the folder of the installed skill. `finalize` also checks the layout in a headless browser; its receipts stay out of Git.
