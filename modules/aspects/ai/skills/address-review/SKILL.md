---
name: address-review
description: Work through review notes left on your pane's changes with tuios review (from the neovim :Review screen or the tuios review overlay). Use when a message says it carries review notes, when asked to "address my review" or "fix the review comments", or after `tuios review send` types notes into your pane.
---

# Address review notes

The person reviews your diff in neovim (`:Review`) or the tuios review overlay.
Each comment becomes a tuios review note on a line of your changes, and
`tuios review send` types them into your pane as one message.

## Read the notes

The message may be shortened. Read the full list from tuios:

```sh
tuios review notes -s "$TUIOS_SESSION" -w "$TUIOS_PANE_ID" --json
```

Each note has `path` (relative to the repository root), `line`, `side`
(`new`, or `old` for a removed line numbered as in the base), `quote` (the
line's text), `text` and `by`. A note with `sent_at` was already sent; one with
`outdated: true` lost its line, so check whether it still applies.

To see a note in context:

```sh
tuios review -s "$TUIOS_SESSION" -w "$TUIOS_PANE_ID" --path <path>
```

## Act on them

- `Rejected: undo this hunk.` means the person rejected that hunk. Revert just
  that change, not the rest of the file.
- `Lines A-B: ...` applies to the whole range, not only the anchored line.
- Any other note is a requested change. Make it, or say why not.
- Handle every note. Do not silently skip one.

## Reply

End with one line per note: `path:line` and what you did (`fixed`,
`reverted`, `not changed: <reason>`). Then the person can reload the review
(`R`) and check.

Do not edit or remove the notes. From a pane, tuios lets you change only notes
your own pane wrote.
