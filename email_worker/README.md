# Saber email inbox

Email a PDF, picture, Saber notebook (`.sba`/`.sbn2`) or some text to your
Saber address, and it shows up in Saber as a notebook.

```
email ──► Cloudflare Email Routing (saber@<domain>)
      ──► this worker (saber-inbox)
            ├─ bounces senders not in ALLOWED_SENDERS
            ├─ picks the files: attachments Saber can import, else the text
            └─ puts each in "Saber Inbox" in Google Drive, with
               appProperties saberInbox=1 and title=<subject>
      ──► Saber, on its next Google Drive sync (lib/data/sync/inbox_importer.dart):
            makes a notebook from each file and deletes it from the inbox
```

The subject names the notebook and can name folders (`Work/Plans`);
`Re:`/`Fwd:` are dropped. With several attachments each is named
"subject - file name". Small pictures in the email's text (signature logos)
are left out. If nothing can be saved, the email bounces with the reason.

The worker signs in to Google as Saber's own OAuth client, because Saber
(with the `drive.file` permission) can only see files its client made.

## Setup

```
npm install
npx wrangler deploy
npx wrangler secret put ALLOWED_SENDERS        # e.g. me@example.com
npx wrangler secret put GOOGLE_CLIENT_ID       # from google_oauth.json
npx wrangler secret put GOOGLE_CLIENT_SECRET
npx wrangler secret put GOOGLE_REFRESH_TOKEN   # sign in to that client once, drive.file scope
```

Then in Cloudflare, Email Routing → Routing rules: a custom address
(`saber@<domain>`) → Send to a Worker → `saber-inbox`.

The Google client must be **published** (Google Auth Platform → Audience),
or Google expires the refresh token after 7 days.

## Develop

```
npm test           # node --test, for the rules in src/plan.ts
npx tsc --noEmit
npx wrangler tail  # live logs
```
