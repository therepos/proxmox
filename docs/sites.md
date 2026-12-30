## Usage

Publishes small public web pages from this repo through Cloudflare, such as the Hermes privacy policy.

## Structure

```
sites
└── hermes-privacy
    ├── wrangler.jsonc
    └── public
        └── privacy.html
```

- **hermes-privacy** - named the same as its project in Cloudflare.
  - **wrangler.jsonc** - tells Cloudflare which project and folder to publish.
  - **privacy.html** - the page itself, live at `https://<hermes-hostname>/privacy.html`.

## Parts

- **GitHub** - keeps the page and its history. `main` is what the public sees.
- **Cloudflare** - copies the page from `main` to its own servers and shows it to visitors.
- **Google** - wants a public privacy policy before Hermes may use your Google account. It only needs the link.
- **Hermes** - not involved. The page gives it no access, and stays up when Hermes or Proxmox is off.
- **Route** - in Cloudflare, sends only `/privacy.html` to this page. Every other address on that hostname is Hermes.
- **Build token** - `workers-builds` in Cloudflare lets it publish. All sites share it, so deleting it stops them all.

## Change

1. Edit `sites/hermes-privacy/public/privacy.html` on GitHub and commit to `main`.
2. Wait about a minute. Cloudflare publishes it by itself.
3. Open the page and refresh.

- **Undo** - revert the commit on GitHub, and the old page is published again.

## Check

- **Page** - opens without a login. A login screen means the route in Cloudflare is missing.
- **GitHub** - the commit has a green `Workers Builds: hermes-privacy` check.
- **Cloudflare** - Workers & Pages > hermes-privacy > Deployments shows the latest commit.
- **No build** - see that Cloudflare's app can access this repo: GitHub > Settings > Applications > Configure.
- **Hermes and Google** - a separate matter: send `/gcal list` to Hermes on Telegram.

## Add

1. Copy the folder to `sites/<project>`, change `name` in `wrangler.jsonc` to `<project>`, and merge to `main`.
2. Cloudflare > Workers & Pages > Create application > From Git repository: pick this repo and name it `<project>`.
3. Deploy command `npx wrangler deploy`, path `/sites/<project>`, no build command, Preview builds off.
4. Settings > Builds: watch path `sites/<project>/*`, so other changes in this repo start no build.
5. Domains > Add Route: the address of the page.

## References

- [mcp-tasks](https://github.com/therepos/mcp/blob/main/docs/mcp-tasks.md#site)
- [Cloudflare Workers Builds](https://developers.cloudflare.com/workers/ci-cd/builds/)
