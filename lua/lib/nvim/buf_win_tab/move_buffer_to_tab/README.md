Moves the current buffer out of the current tab and into a new (or the next)
tab, leaving the original tab showing something else instead of closing.

Steps, in order:

1. Records the current buffer, cursor position, and tab number.
2. Picks a replacement buffer for the original tab: the alternate buffer
   (`#`) if it is listed and isn't the buffer being moved, otherwise the first
   other *loaded, listed* buffer found via `getbufinfo`.
3. Replaces the moved buffer with that replacement in every window of the
   current tab that was showing it. If there is no replacement, those windows
   are closed after step 4 instead, and with the last one the tab.
4. Switches to the next tab if one already exists after the current position,
   otherwise opens a new tab at the end, directly on the moved buffer
   (`open_in_tab`).
5. Restores the original cursor position in the new tab (best-effort, via
   `pcall`).

It creates no buffer and deletes none: an empty buffer without a name is the
user's, shown or not.

Takes no arguments and returns nothing; it acts on the current buffer/window/tab.
