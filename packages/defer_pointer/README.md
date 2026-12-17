# defer_pointer (patched)

A copy of [defer_pointer 0.0.2](https://pub.dev/packages/defer_pointer)
by gskinner.com (MIT, see LICENSE), with one fix:

When a `DeferPointer` moves to another `DeferredPointerHandler` (Saber
moves a dragged picture or text box onto another page with a global
key), its render object was added to the new handler's link but never
removed from the old one. The old page kept a stale entry, so it stopped
painting and taking pointer events. The `link` setter now removes it
from the old link first.
