// Google Drive, signed in as Saber's own OAuth client, so the app (which
// only sees files its client made) can find what's put in the inbox.

import type { InboxUpload } from "./plan.ts";

export interface DriveEnv {
  GOOGLE_CLIENT_ID: string;
  GOOGLE_CLIENT_SECRET: string;
  GOOGLE_REFRESH_TOKEN: string;
}

const FOLDER_MIME = "application/vnd.google-apps.folder";
export const INBOX_FOLDER = "Saber Inbox";
/** Must match GoogleDriveStore.inboxKey in the app. */
export const INBOX_KEY = "saberInbox";

export async function accessToken(env: DriveEnv): Promise<string> {
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: env.GOOGLE_CLIENT_ID,
      client_secret: env.GOOGLE_CLIENT_SECRET,
      refresh_token: env.GOOGLE_REFRESH_TOKEN,
      grant_type: "refresh_token",
    }),
  });
  const data = await res.json() as { access_token?: string; error?: string };
  if (!res.ok || !data.access_token) {
    throw new Error(`Google sign-in failed: ${data.error ?? res.status}`);
  }
  return data.access_token;
}

/** The id of the `Saber Inbox` folder in My Drive, made if needed. */
export async function inboxFolderId(token: string): Promise<string> {
  const q = `name = '${INBOX_FOLDER}' and mimeType = '${FOLDER_MIME}' ` +
    `and 'root' in parents and trashed = false`;
  const list = await fetch(
    "https://www.googleapis.com/drive/v3/files?" +
      new URLSearchParams({ q, fields: "files(id, createdTime)", orderBy: "createdTime" }),
    { headers: { authorization: `Bearer ${token}` } },
  );
  if (!list.ok) throw new Error(`Drive list failed: ${list.status} ${await list.text()}`);
  const found = (await list.json() as { files?: { id: string }[] }).files?.[0];
  if (found) return found.id;

  const create = await fetch("https://www.googleapis.com/drive/v3/files?fields=id", {
    method: "POST",
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: JSON.stringify({ name: INBOX_FOLDER, mimeType: FOLDER_MIME, parents: ["root"] }),
  });
  if (!create.ok) throw new Error(`Drive folder failed: ${create.status} ${await create.text()}`);
  return (await create.json() as { id: string }).id;
}

/** Puts [file] in the inbox folder, marked for Saber to import. */
export async function uploadToInbox(
  token: string,
  folderId: string,
  file: InboxUpload,
): Promise<string> {
  const metadata = {
    name: file.name,
    parents: [folderId],
    mimeType: file.mime,
    appProperties: {
      [INBOX_KEY]: "1",
      ...(file.title ? { title: file.title } : {}),
    },
  };
  const boundary = `saber${crypto.randomUUID().replace(/-/g, "")}`;
  const encoder = new TextEncoder();
  const head = encoder.encode(
    `--${boundary}\r\ncontent-type: application/json; charset=UTF-8\r\n\r\n` +
      `${JSON.stringify(metadata)}\r\n` +
      `--${boundary}\r\ncontent-type: ${file.mime}\r\n\r\n`,
  );
  const tail = encoder.encode(`\r\n--${boundary}--\r\n`);
  const body = new Uint8Array(head.byteLength + file.bytes.byteLength + tail.byteLength);
  body.set(head, 0);
  body.set(file.bytes, head.byteLength);
  body.set(tail, head.byteLength + file.bytes.byteLength);

  const res = await fetch(
    "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id",
    {
      method: "POST",
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": `multipart/related; boundary=${boundary}`,
      },
      body,
    },
  );
  if (!res.ok) throw new Error(`Drive upload failed: ${res.status} ${await res.text()}`);
  return (await res.json() as { id: string }).id;
}
