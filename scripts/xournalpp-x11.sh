#!/bin/sh
# Launch Xournal++ with GDK_BACKEND=x11 (XWayland) on HP Elite Folio.
# Fixes GTK3 Wayland tablet/stylus offset and keeps Wacom pen pressure & palm rejection clean.
export GDK_BACKEND=x11
exec /usr/bin/xournalpp "$@"
