// Works out which files an email puts in the Saber inbox.
// No imports, so it can be tested with `node --test`.

export interface MailAttachment {
  filename?: string | null;
  mimeType?: string;
  disposition?: string | null;
  contentId?: string | null;
  content: ArrayBuffer | Uint8Array | string;
}

export interface Mail {
  subject?: string | null;
  text?: string | null;
  attachments?: MailAttachment[];
}

export interface InboxUpload {
  /** The file's name in Drive, e.g. `scan.pdf`. Saber goes by its extension. */
  name: string;
  mime: string;
  bytes: Uint8Array;
  /** The notebook's name (may name folders: `Work/Plans`). */
  title?: string;
}

/** Kinds of file Saber can make a notebook from. */
const MIME_BY_EXTENSION: Record<string, string> = {
  ".pdf": "application/pdf",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".bmp": "image/bmp",
  ".webp": "image/webp",
  ".sba": "application/zip",
  ".sbn2": "application/octet-stream",
  ".sbn": "application/json",
  ".txt": "text/plain",
};

const EXTENSION_BY_MIME: Record<string, string> = {
  "application/pdf": ".pdf",
  "image/png": ".png",
  "image/jpeg": ".jpg",
  "image/gif": ".gif",
  "image/bmp": ".bmp",
  "image/webp": ".webp",
};

/** Pictures shown in an email's text smaller than this are left out:
 * they're usually logos in signatures. */
export const MIN_INLINE_PICTURE_BYTES = 20 * 1024;

/** The subject without `Re:` / `Fwd:` in front. */
export function cleanSubject(subject: string | null | undefined): string {
  return (subject ?? "")
    .replace(/^(\s*(re|fwd?|fw)\s*:\s*)+/i, "")
    .replace(/\s+/g, " ")
    .trim();
}

function extensionOf(name: string): string {
  const dot = name.lastIndexOf(".");
  return dot > 0 ? name.slice(dot).toLowerCase() : "";
}

function withoutExtension(name: string): string {
  const dot = name.lastIndexOf(".");
  return dot > 0 ? name.slice(0, dot) : name;
}

function toBytes(content: MailAttachment["content"]): Uint8Array {
  if (content instanceof Uint8Array) return content;
  if (content instanceof ArrayBuffer) return new Uint8Array(content);
  return new TextEncoder().encode(String(content ?? ""));
}

/**
 * The files to put in the inbox for [mail]:
 * - each attachment Saber can import, each its own notebook;
 * - with none, the email's text, as a notebook with a text box.
 *
 * The subject names the notebook. With several attachments each is
 * named "subject - file name".
 */
export function planUploads(mail: Mail): InboxUpload[] {
  const subject = cleanSubject(mail.subject);
  const files: InboxUpload[] = [];

  (mail.attachments ?? []).forEach((attachment, i) => {
    const mime = (attachment.mimeType ?? "").split(";")[0].trim().toLowerCase();
    let name = (attachment.filename ?? "").trim();
    let extension = extensionOf(name);
    if (!(extension in MIME_BY_EXTENSION)) {
      // Named oddly, or not at all (e.g. a pasted picture): go by its type.
      const fromMime = EXTENSION_BY_MIME[mime];
      if (!fromMime) return;
      name = `${withoutExtension(name) || `attachment-${i + 1}`}${fromMime}`;
      extension = fromMime;
    }
    const bytes = toBytes(attachment.content);
    if (bytes.byteLength === 0) return;
    const inline = attachment.disposition === "inline" || !!attachment.contentId;
    if (
      inline &&
      mime.startsWith("image/") &&
      bytes.byteLength < MIN_INLINE_PICTURE_BYTES
    ) {
      return;
    }
    files.push({ name, mime: MIME_BY_EXTENSION[extension], bytes });
  });

  if (files.length === 0) {
    const text = (mail.text ?? "").trim();
    if (!text) return [];
    return [{
      name: `${subject || "Emailed note"}.txt`.replace(/[\\/]/g, "-"),
      mime: "text/plain",
      bytes: new TextEncoder().encode(text),
      title: subject || undefined,
    }];
  }

  if (subject) {
    for (const file of files) {
      file.title = files.length === 1
        ? subject
        : `${subject} - ${withoutExtension(file.name)}`;
    }
  }
  return files;
}

/** Whether [sender] is in [allowedSenders], a comma-separated list. */
export function isAllowedSender(
  sender: string | null | undefined,
  allowedSenders: string | undefined,
): boolean {
  const address = (sender ?? "").trim().toLowerCase();
  if (!address) return false;
  return (allowedSenders ?? "")
    .split(",")
    .map((s) => s.trim().toLowerCase())
    .filter(Boolean)
    .includes(address);
}
