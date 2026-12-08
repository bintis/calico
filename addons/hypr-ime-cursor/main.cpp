// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico

#include <algorithm>
#include <cmath>
#include <dlfcn.h>
#include <format>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/managers/input/InputMethodRelay.hpp>
#include <hyprland/src/managers/input/TextInput.hpp>
#include <hyprland/src/desktop/view/WLSurface.hpp>
#include <hyprland/src/ipc/s1/S1.hpp>
#include <hyprland/src/ipc/s2/S2.hpp>
#include <hyprland/src/output/Monitor.hpp>
#include <hyprland/src/state/MonitorState.hpp>

namespace {

struct SIMECursorRect {
    bool        valid   = false;
    bool        exact   = false;
    int         x       = 0;
    int         y       = 0;
    int         w       = 0;
    int         h       = 0;
    std::string monitor;
};

struct SPublishedCursor {
    int  state = 0;
    int  x     = 0;
    int  y     = 0;
    int  w     = 0;
    int  h     = 0;
    bool valid = false;

    bool operator==(const SPublishedCursor& other) const = default;
};

HANDLE                        g_handle          = nullptr;
SP<IPC::Socket1::SCommand>    g_imeCursorCmd;
SPublishedCursor              g_lastPublished   = {};
std::vector<CFunctionHook*>   g_hooks;
CFunctionHook*                g_commitHook      = nullptr;
CFunctionHook*                g_commitPatchHook = nullptr;
CFunctionHook*                g_disableHook     = nullptr;
CFunctionHook*                g_leaveHook       = nullptr;
CFunctionHook*                g_destroyHook     = nullptr;

struct {
    CHyprSignalListener keyboardFocus;
    CHyprSignalListener keyboardKey;
    CHyprSignalListener mouseButton;
    CHyprSignalListener windowActive;
    CHyprSignalListener workspaceActive;
    CHyprSignalListener monitorLayout;
    CHyprSignalListener renderPreChecks;
} g_listeners;

std::string escapeJson(std::string_view sv) {
    std::string out;
    out.reserve(sv.size());
    for (unsigned char c : sv) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20)
                    out += std::format("\\u{:04x}", static_cast<unsigned int>(c));
                else
                    out.push_back(static_cast<char>(c));
                break;
        }
    }
    return out;
}

SIMECursorRect getIMECursorRect() {
    if (!g_pInputManager)
        return {};

    CTextInput* pFocusedTI = g_pInputManager->m_relay.getFocusedTextInput();
    if (!pFocusedTI || !pFocusedTI->isEnabled())
        return {};

    const auto SURF = pFocusedTI->focusedSurface();
    if (!SURF)
        return {};

    const auto OWNER = Desktop::View::CWLSurface::fromResource(SURF);
    if (!OWNER)
        return {};

    const auto PARENTBOX = OWNER->getSurfaceBoxGlobal();
    if (!PARENTBOX)
        return {};

    SIMECursorRect info;
    info.valid = true;

    if (pFocusedTI->hasCursorRectangle()) {
        const CBox CURSOR = pFocusedTI->cursorBox();
        info.exact        = true;
        info.x            = static_cast<int>(std::round(PARENTBOX->x + CURSOR.x));
        info.y            = static_cast<int>(std::round(PARENTBOX->y + CURSOR.y));
        info.w            = std::max(0, static_cast<int>(std::round(CURSOR.w)));
        info.h            = std::max(0, static_cast<int>(std::round(CURSOR.h)));
    } else {
        info.exact = false;
        info.x     = static_cast<int>(std::round(PARENTBOX->x));
        info.y     = static_cast<int>(std::round(PARENTBOX->y));
        info.w     = std::max(0, static_cast<int>(std::round(PARENTBOX->w)));
        info.h     = std::max(0, static_cast<int>(std::round(PARENTBOX->h)));
    }

    if (State::monitorState()) {
        PHLMONITOR pMonitor = State::monitorState()->query().vec(Vector2D{static_cast<double>(info.x), static_cast<double>(info.y + info.h)}).run();
        if (!pMonitor)
            pMonitor = State::monitorState()->query().vec(PARENTBOX->middle()).run();
        if (pMonitor)
            info.monitor = pMonitor->m_name;
    }

    return info;
}

void publishIMECursor(bool forceEmit = false) {
    if (!IPC::Socket2::sock())
        return;

    const auto       INFO = getIMECursorRect();
    SPublishedCursor next = {};
    if (INFO.valid) {
        next.state = INFO.exact ? 1 : 2;
        next.x     = INFO.x;
        next.y     = INFO.y;
        next.w     = INFO.w;
        next.h     = INFO.h;
    } else {
        next.state = 0;
        next.x     = 0;
        next.y     = 0;
        next.w     = 0;
        next.h     = 0;
    }
    next.valid = true;

    if (!forceEmit && g_lastPublished.valid && next == g_lastPublished)
        return;

    const bool hadPrevious = g_lastPublished.valid;
    g_lastPublished        = next;

    // On initial plugin load when nothing is active, do not emit a spurious zero event.
    if (!hadPrevious && !forceEmit && next.state == 0)
        return;

    IPC::Socket2::sock()->postEvent(IPC::Socket2::SEvent{
        .event = "imecursor",
        .data  = std::format("{},{},{},{},{}", next.state, next.x, next.y, next.w, next.h),
    });
}

std::string formatHyprctlReply(IPC::Socket1::eOutputFormat format) {
    const auto INFO  = getIMECursorRect();
    const int  STATE = INFO.valid ? (INFO.exact ? 1 : 2) : 0;

    if (format == IPC::Socket1::FORMAT_NORMAL)
        return std::format("{},{},{},{},{},{}", STATE, INFO.x, INFO.y, INFO.w, INFO.h, INFO.monitor);

    return std::format(R"#({{
    "valid": {},
    "exact": {},
    "x": {},
    "y": {},
    "w": {},
    "h": {},
    "monitor": "{}"
}})#",
                       INFO.valid ? "true" : "false",
                       INFO.exact ? "true" : "false",
                       INFO.x, INFO.y, INFO.w, INFO.h,
                       escapeJson(INFO.monitor));
}

void hkCommitIMEState(void* thisPtr, void* pInput) {
    if (g_commitHook && g_commitHook->m_original)
        reinterpret_cast<void (*)(void*, void*)>(g_commitHook->m_original)(thisPtr, pInput);
    publishIMECursor();
}

void hkCommitIMEStatePatched(void* thisPtr, void* pInput, bool publishCursor) {
    if (g_commitPatchHook && g_commitPatchHook->m_original)
        reinterpret_cast<void (*)(void*, void*, bool)>(g_commitPatchHook->m_original)(thisPtr, pInput, publishCursor);
    publishIMECursor();
}

void hkTextInputOnDisabled(void* thisPtr) {
    if (g_disableHook && g_disableHook->m_original)
        reinterpret_cast<void (*)(void*)>(g_disableHook->m_original)(thisPtr);
    publishIMECursor();
}

void hkTextInputLeave(void* thisPtr) {
    if (g_leaveHook && g_leaveHook->m_original)
        reinterpret_cast<void (*)(void*)>(g_leaveHook->m_original)(thisPtr);
    publishIMECursor();
}

void hkTextInputDestroy(void* thisPtr) {
    if (g_destroyHook && g_destroyHook->m_original)
        reinterpret_cast<void (*)(void*)>(g_destroyHook->m_original)(thisPtr);
    publishIMECursor();
}

CFunctionHook* installHook(const char* mangledName, void* detour) {
    if (!g_handle || !mangledName || !detour)
        return nullptr;

    void* sym = dlsym(nullptr, mangledName);
    if (!sym)
        return nullptr;

    CFunctionHook* hook = HyprlandAPI::createFunctionHook(g_handle, sym, detour);
    if (!hook)
        return nullptr;

    if (!hook->hook()) {
        HyprlandAPI::removeFunctionHook(g_handle, hook);
        return nullptr;
    }

    g_hooks.push_back(hook);
    return hook;
}

void cleanup() {
    g_listeners = {};

    if (g_handle) {
        if (g_imeCursorCmd) {
            HyprlandAPI::unregisterHyprCtlCommand(g_handle, g_imeCursorCmd);
            g_imeCursorCmd.reset();
        }
        for (CFunctionHook* hook : g_hooks) {
            if (hook)
                HyprlandAPI::removeFunctionHook(g_handle, hook);
        }
    }

    g_hooks.clear();
    g_commitHook      = nullptr;
    g_commitPatchHook = nullptr;
    g_disableHook     = nullptr;
    g_leaveHook       = nullptr;
    g_destroyHook     = nullptr;
    g_lastPublished   = {};
    g_handle          = nullptr;
}

} // namespace

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    g_handle = handle;

    const std::string serverHash = __hyprland_api_get_hash();
    const std::string clientHash = __hyprland_api_get_client_hash();
    if (serverHash != clientHash) {
        cleanup();
        throw std::runtime_error(std::format("hypr-ime-cursor ABI mismatch (server={} client={})", serverHash, clientHash));
    }

    g_imeCursorCmd = HyprlandAPI::registerHyprCtlCommand(
        g_handle,
        IPC::Socket1::SCommand{
            .name    = "imecursor",
            .match   = IPC::Socket1::COMMAND_MATCH_EXACT,
            .handler = [](const IPC::Socket1::SRequest& req) -> IPC::Socket1::SResponse {
                return IPC::Socket1::SResponse{formatHyprctlReply(req.format)};
            },
        });

    if (!g_imeCursorCmd) {
        cleanup();
        throw std::runtime_error("hypr-ime-cursor: failed to register imecursor hyprctl command");
    }

    g_commitHook = installHook("_ZN17CInputMethodRelay14commitIMEStateEP10CTextInput", reinterpret_cast<void*>(&hkCommitIMEState));
    if (!g_commitHook)
        g_commitPatchHook = installHook("_ZN17CInputMethodRelay14commitIMEStateEP10CTextInputb", reinterpret_cast<void*>(&hkCommitIMEStatePatched));

    g_disableHook = installHook("_ZN10CTextInput10onDisabledEv", reinterpret_cast<void*>(&hkTextInputOnDisabled));
    g_leaveHook   = installHook("_ZN10CTextInput5leaveEv", reinterpret_cast<void*>(&hkTextInputLeave));
    g_destroyHook = installHook("_ZN10CTextInput7destroyEv", reinterpret_cast<void*>(&hkTextInputDestroy));

    if (Event::bus()) {
        auto& ev = Event::bus()->m_events;
        g_listeners.keyboardFocus   = ev.input.keyboard.focus.listen([](SP<CWLSurfaceResource>) { publishIMECursor(); });
        g_listeners.keyboardKey     = ev.input.keyboard.key.listen([](IKeyboard::SKeyEvent, Event::SCallbackInfo&) { publishIMECursor(); });
        g_listeners.mouseButton     = ev.input.mouse.button.listen([](IPointer::SButtonEvent, Event::SCallbackInfo&) { publishIMECursor(); });
        g_listeners.windowActive    = ev.window.active.listen([](PHLWINDOW, Desktop::eFocusReason) { publishIMECursor(); });
        g_listeners.workspaceActive = ev.workspace.active.listen([](PHLWORKSPACE) { publishIMECursor(); });
        g_listeners.monitorLayout   = ev.monitor.layoutChanged.listen([]() { publishIMECursor(); });
        g_listeners.renderPreChecks = ev.render.preChecks.listen([](PHLMONITOR) {
            if (g_lastPublished.state != 0 ||
                (g_pInputManager && g_pInputManager->m_relay.getFocusedTextInput()))
                publishIMECursor();
        });
    }

    publishIMECursor(false);

    return PLUGIN_DESCRIPTION_INFO{
        .name        = "hypr-ime-cursor",
        .description = "Export native Wayland text-input cursor rectangles over Hyprland IPC",
        .author      = "Calico contributors",
        .version     = "0.1.0",
    };
}

APICALL EXPORT void PLUGIN_EXIT() {
    if (g_lastPublished.valid && g_lastPublished.state != 0 && IPC::Socket2::sock()) {
        IPC::Socket2::sock()->postEvent(IPC::Socket2::SEvent{
            .event = "imecursor",
            .data  = "0,0,0,0,0",
        });
    }
    cleanup();
}
