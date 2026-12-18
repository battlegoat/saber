// Cloudflare Email Worker for Saber: files emailed in become notebooks.
//
//   1. Only senders in ALLOWED_SENDERS are accepted; others are bounced.
//   2. The email is parsed (postal-mime) and planUploads picks the files:
//      attachments Saber can import, or the text if there are none.
//   3. Each goes in a "Saber Inbox" folder in Google Drive, signed in as
//      Saber's own Google client, marked with appProperties.
//   4. The app imports the inbox on its next sync (InboxImporter).
//
// If nothing can be saved, the email is bounced with the reason, so the
// sender knows it didn't arrive.

import PostalMime from "postal-mime";
import { accessToken, inboxFolderId, uploadToInbox, type DriveEnv } from "./drive.ts";
import { isAllowedSender, planUploads } from "./plan.ts";

interface Env extends DriveEnv {
  ALLOWED_SENDERS: string;
}

interface EmailMessage {
  from: string;
  to: string;
  raw: ReadableStream<Uint8Array>;
  setReject(reason: string): void;
}

export default {
  async email(message: EmailMessage, env: Env): Promise<void> {
    if (!isAllowedSender(message.from, env.ALLOWED_SENDERS)) {
      console.warn(`[saber] rejected sender: ${message.from}`);
      message.setReject("Sender not allowed");
      return;
    }

    const parsed = await PostalMime.parse(await new Response(message.raw).arrayBuffer());
    const uploads = planUploads(parsed);
    if (uploads.length === 0) {
      console.warn(`[saber] nothing to import: "${parsed.subject ?? ""}"`);
      message.setReject(
        "Saber found nothing to import: attach a PDF, picture or Saber notebook, or write some text.",
      );
      return;
    }

    try {
      const token = await accessToken(env);
      const folderId = await inboxFolderId(token);
      for (const upload of uploads) {
        await uploadToInbox(token, folderId, upload);
        console.log(
          `[saber] queued ${upload.name} (${upload.bytes.byteLength} bytes)` +
            (upload.title ? ` as "${upload.title}"` : ""),
        );
      }
    } catch (err) {
      console.error("[saber] failed:", err instanceof Error ? err.stack : err);
      message.setReject(
        `Saber couldn't save this to Google Drive: ${err instanceof Error ? err.message : err}`,
      );
    }
  },

  async fetch(): Promise<Response> {
    return new Response("Saber email inbox", { status: 200 });
  },
};
