import assert from "node:assert/strict";
import { test } from "node:test";
import { cleanSubject, isAllowedSender, MIN_INLINE_PICTURE_BYTES, planUploads } from "./plan.ts";

const bytes = (n: number) => new Uint8Array(n).fill(1);

test("each attachment Saber can import is a notebook named by the subject", () => {
  const uploads = planUploads({
    subject: "Fwd: Work/Plans",
    attachments: [{ filename: "scan.pdf", mimeType: "application/pdf", content: bytes(10) }],
  });
  assert.equal(uploads.length, 1);
  assert.equal(uploads[0].name, "scan.pdf");
  assert.equal(uploads[0].mime, "application/pdf");
  assert.equal(uploads[0].title, "Work/Plans");
});

test("several attachments are named subject - file", () => {
  const uploads = planUploads({
    subject: "Trip",
    attachments: [
      { filename: "map.png", mimeType: "image/png", content: bytes(10) },
      { filename: "tickets.PDF", mimeType: "application/pdf", content: bytes(10) },
      { filename: "notes.docx", mimeType: "application/msword", content: bytes(10) },
    ],
  });
  assert.deepEqual(uploads.map((u) => [u.name, u.title]), [
    ["map.png", "Trip - map"],
    ["tickets.PDF", "Trip - tickets"],
  ]);
});

test("without a subject the app names it after the file", () => {
  const [upload] = planUploads({
    attachments: [{ filename: "a.sba", mimeType: "application/zip", content: bytes(5) }],
  });
  assert.equal(upload.title, undefined);
});

test("pictures without a usable name go by their type", () => {
  const [upload] = planUploads({
    attachments: [{ filename: null, mimeType: "image/jpeg", content: bytes(30000) }],
  });
  assert.equal(upload.name, "attachment-1.jpg");
});

test("small pictures in the text (signature logos) are left out", () => {
  const uploads = planUploads({
    text: "Hello",
    attachments: [
      { filename: "logo.png", mimeType: "image/png", disposition: "inline", contentId: "<x>", content: bytes(500) },
      { filename: "photo.jpg", mimeType: "image/jpeg", disposition: "inline", contentId: "<y>", content: bytes(MIN_INLINE_PICTURE_BYTES) },
    ],
  });
  assert.deepEqual(uploads.map((u) => u.name), ["photo.jpg"]);
});

test("with nothing attached, the text becomes a note", () => {
  const [upload] = planUploads({ subject: "Re: Shopping", text: "  Milk\nEggs \n" });
  assert.equal(upload.name, "Shopping.txt");
  assert.equal(upload.title, "Shopping");
  assert.equal(new TextDecoder().decode(upload.bytes), "Milk\nEggs");
});

test("an empty email has nothing to import", () => {
  assert.deepEqual(planUploads({ subject: "Hi", text: "   " }), []);
});

test("subjects lose Re: and Fwd:", () => {
  assert.equal(cleanSubject("RE: Fwd:  fw: Plans  for  May"), "Plans for May");
});

test("only listed senders are allowed", () => {
  assert.ok(isAllowedSender("Me@Example.com", "a@b.c, me@example.com"));
  assert.ok(!isAllowedSender("other@example.com", "me@example.com"));
  assert.ok(!isAllowedSender("", ""));
});
