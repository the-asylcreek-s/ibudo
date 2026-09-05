# Source comment popover follow-up

Question: can a native popover replace the fixed-size source-comment panels
while retaining editor focus and dismissing on outside interaction?

The disposable macOS SwiftUI spike ran with a one-point anchor over a preview
area, a multiline editor, and separate controls outside the popover. It used
[`popover(isPresented:attachmentAnchor:arrowEdge:content:)`](https://developer.apple.com/documentation/swiftui/view/popover(ispresented:attachmentanchor:arrowedge:content:)).

Computer Use confirmed:

- The editor receives focus on initial and repeated opening.
- Clicking another control dismisses the popover and performs that action.
- Escape dismisses; reopening starts with a fresh local draft.
- A trailing attachment edge places the editor to the right of the gutter.
- The popover can extend beyond the pane near its bottom edge, using native
  window positioning instead of shrinking the editor into the pane.

Use the existing gutter's logical-line anchor and SwiftUI popover presentation.
No custom outside-click monitor or additional AppKit presentation bridge is
needed. Keep the existing native text editor for IME handling and explicit
focus. The source selection and saved comment snapshot remain unchanged.

The user-approved layout has only the range, an 88-point multiline input, and
compact actions. Add and edit share this form. Existing comments open directly
for editing, with Delete, Cancel, and Save. Overlaps use Previous/Next controls;
switching is disabled until unsaved changes are saved or cancelled.

Outside dismissal cancels local unsaved edits and leaves the clicked control
in charge of focus. Explicit completion or cancellation restores source focus.
The composer summary gains per-comment deletion and existing file-open routing.
Automatic opening of the comment editor from the summary is deferred.

This supersedes the fixed overlay, intermediate management list, click-away
retention, and read-only summary decisions in the August spike. The current
design document records the revised contract. The disposable spike code is
removed after production verification.

## Production verification

The combined component run passed 88 tests, covering the shared editor, native
popover hosting, retained projections, summary actions, owning-tab routing,
keyboard traversal, IME guards, and source scroll behavior. The debug build,
Swift formatting, file-length lint, and whitespace checks passed.

Live IbudoDebug replay confirmed direct populated editing, Command-Return save,
Escape, physical click-away cancellation, unchanged saved text after dismissal,
summary Tab/Shift-Tab traversal into Delete, and reopening a closed preview from
its summary row. Accessibility activation of an outside control bypasses the
native outside-click event; physical pointer clicks were used for dismissal.

The capture tool returned blank white images for Ibudo after the initial
popover opening, while accessibility and input remained responsive. The user
subsequently reviewed the UI and accepted it with "Looks good" before requesting
the next gutter improvements. The original sample comment was recreated after
the debug restart.
