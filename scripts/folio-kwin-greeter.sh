#!/bin/sh
export KWIN_FORCE_SW_CURSOR=1
export KWIN_DRM_USE_MODIFIERS=0
export KWIN_DRM_PREFER_COLOR_DEPTH=24
export FD_MESA_DEBUG=noubwc
export allow_rgb10_configs=false
exec /usr/bin/kwin_wayland --drm --no-lockscreen --no-global-shortcuts --locale1
