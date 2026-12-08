// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
// C headers for calico-shell (translate-c).
#include <wayland-client.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include <freetype/ftsizes.h>
#include <hb.h>
#include <hb-ot.h>
#include <fontconfig/fontconfig.h>
#include <xkbcommon/xkbcommon.h>
#include <time.h>
#include <malloc.h>
#include <spawn.h>
#include <signal.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <stdlib.h>
#include <iconv.h>
#include <png.h>
#include <turbojpeg.h>
#include <webp/decode.h>
#include <plutosvg.h>
#include <pwd.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <security/pam_appl.h>
#include "viewporter-client-protocol.h"
#include "linux-dmabuf-v1-client-protocol.h"
#include "presentation-time-client-protocol.h"
#include "fractional-scale-v1-client-protocol.h"
#include "xdg-shell-client-protocol.h"
#include "wlr-layer-shell-unstable-v1-client-protocol.h"
#include "tablet-v2-client-protocol.h"
#include "cursor-shape-v1-client-protocol.h"
#include "ext-session-lock-v1-client-protocol.h"
#include "ext-background-effect-v1-client-protocol.h"
#include "ext-idle-notify-v1-client-protocol.h"
#include "wlr-output-power-management-unstable-v1-client-protocol.h"
#include "wlr-output-management-unstable-v1-client-protocol.h"
#include "text-input-unstable-v3-client-protocol.h"
#ifdef CALICO_HYPRLAND
#include "hyprland-focus-grab-v1-client-protocol.h"
#include "hyprland-toplevel-export-v1-client-protocol.h"
#else
// A build without the Hyprland driver has only the names of these types.
struct hyprland_focus_grab_manager_v1;
struct hyprland_focus_grab_v1;
struct hyprland_toplevel_export_manager_v1;
struct hyprland_toplevel_export_frame_v1;
#endif
#include "wlr-data-control-unstable-v1-client-protocol.h"
#ifdef CALICO_EXT_CAPTURE
// Window thumbnails without Hyprland (services/capture.zig).
#include "ext-foreign-toplevel-list-v1-client-protocol.h"
#include "ext-image-capture-source-v1-client-protocol.h"
#include "ext-image-copy-capture-v1-client-protocol.h"
#else
struct ext_foreign_toplevel_handle_v1;
struct ext_foreign_toplevel_image_capture_source_manager_v1;
struct ext_image_copy_capture_manager_v1;
struct ext_image_capture_source_v1;
struct ext_image_copy_capture_session_v1;
struct ext_image_copy_capture_frame_v1;
#endif
#ifdef CALICO_COSMIC
#include "ext-workspace-v1-client-protocol.h"
#include "cosmic-toplevel-info-unstable-v1-client-protocol.h"
#include "cosmic-toplevel-management-unstable-v1-client-protocol.h"
#include "cosmic-workspace-unstable-v2-client-protocol.h"
#endif
