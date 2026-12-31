This is a Fork of the Saber handwriting/notetaking application created by Adil Hanney (adil192)

Make no mistake, Adil did all the heavy lifting here.  I have been looking for the "perfect" handwriting/notetaking application.  The Samsung one is pretty good but proprietary to Samsung devices.  I have a Kindle Scribe which is a great device but lives in the Amazon walled garden.  Saber met the requirements of cross compatibility on devices, in particular I would like something that would work on e-ink, tablet, phone, and desktop.

# Features & Fixes added from upstream Saber

- Drag pictures between pages more easily; notebook will scroll if dragging past top or bottom of screen
- Text can be added in multiple text boxes per page; they can be sized and moved
- Cut/paste supported for pictures and other objects
- On android, can take camera pictures directly into current notebook page
- Pasted and adding pictures works better - centered on page, placed on correct (visible) page, show up immediately
- Handwriting, PDFs and images are OCR'd automatically for text searching
- Text search works for entire document (not just page)
- Search of all documents is available from home menu
- Sync supported for Google Drive in addition to WebDAV (encryption optional)
- In Google Drive version, support for "email to notebook" feature (needs worker that saves content to a GDrive folder)
- Pictures and text boxes can be Cut and then pasted (instead of "duplicate")
- Pages can be cut from one notebook and pasted into another
- When starting a text box on phone/tablet, page will scroll to keep text box visible when keyboard pops up
- On devices with Pen (tablets) - pen touch in text box will open a handwriting-to-text conversion window
- New document view added - row list view
- Notes can be pinned (sort at top)
- Notes can be archived (sent to archive folder, not part of search)
- Lasso-selection can be OCR'd and converted into a text box automatically
- Zoom/pan menu moved to top bar, full width and full page modes added
- Gesture drags for next page/previous page added
- Support for version history on Google Drive
- Updates for faster drawing on Boox e-ink tablet, fixed some issues with Boox pen layer turning off or being missed, added pen size matching
- Adjust template lines on eink devices for better visibility & drawing.
- Support page turning buttons on boox
- Filenames starting with reserved words are permitted (CONtest etc)
- Fixed android "scroll deceleration" momentum jumps up/down, to match android scroll speed feel
- Allow copy/pasting between notes
- 


Currently I have only updated the Windows and Android versions.

In an ordinary world I would be making improvements and features and sending Pull Requests to contribute back to the project, however there are few key reasons why that is not possible:

1) The features I am prioritizing are those that are important to me personally.  They may not be as important to others, in particular to the project leader.
2) The changes I make are big and in some cases fundamentally change some elements of the application; again, such directions would usually be guided by the code maintainer.
3) I am using AI coding extensively to make these changes.  I know this can be controversial, but with guided AI coding I can make changes and additions in a fraction of the time that I could in coding by hand.
4) I do not have the time to audit and verify all the AI code myself, which for most instances means it should not be submitted to the original project, notwithstanding the fact that the code maintainer has asked that AI changes not be sent as PR's.

If others find value in this fork and my updates I hope you enjoy the application.

-- George Geczy / December 2026


