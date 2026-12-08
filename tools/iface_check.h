// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
// C headers for calico-iface-check (translate-c).
#include <wayland-client.h>
#include <gbm.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>
#include "xdg-shell-client-protocol.h"
#include "linux-dmabuf-v1-client-protocol.h"
#include "viewporter-client-protocol.h"
#include "ext-session-lock-v1-client-protocol.h"
#include "single-pixel-buffer-v1-client-protocol.h"
#include "wlr-layer-shell-unstable-v1-client-protocol.h"
