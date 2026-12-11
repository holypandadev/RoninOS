// roninos-snap: tells the RoninOS Snap Assistant (a Quickshell overlay) when a window is being
// dragged, where the pointer is and when it is dropped. All snapping is done by the overlay; this
// plugin only reports, on Hyprland's event socket (socket2):
//   roninossnap>>start,<address>,<top>,<right>,<bottom>,<left>   drag of a floating window began;
//                                                               the numbers are its decorations
//                                                               (title bar) around the window
//   roninossnap>>move,<x>,<y>                                    pointer, in layout coordinates
//   roninossnap>>end,<address>,<x>,<y>                           window dropped
//   roninossnap>>hovermax,<address>,<x>,<y>,<top>                the pointer rested on the window's
//                                                               maximize button (centre x, y)
// and answers "hyprctl roninossnap": one line per window, "<address> <top>,<right>,<bottom>,<left>",
// the decorations (title bar) around each window, so the overlay can fit their frames exactly.
#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/layout/LayoutManager.hpp>
#include <hyprland/src/layout/supplementary/DragController.hpp>
#include <hyprland/src/layout/target/Target.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/ipc/s2/S2.hpp>
#include <hyprland/src/ipc/s1/S1.hpp>
#include <hyprland/src/event/EventBus.hpp>
#include <hyprland/src/desktop/state/ViewState.hpp>
#include <hyprland/src/desktop/state/WindowState.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/render/decorations/DecorationPositioner.hpp>
#include <hyprland/src/render/decorations/IHyprWindowDecoration.hpp>
#include <hyprland/src/managers/eventLoop/EventLoopManager.hpp>
#include <hyprland/src/managers/eventLoop/EventLoopTimer.hpp>

#include <chrono>
#include <cmath>
#include <format>
#include <optional>
#include <utility>
#include <string>

inline HANDLE PHANDLE = nullptr;

namespace {
    struct SDrag {
        bool                                  active = false;
        std::string                           address;
        int                                   lastX = INT32_MIN, lastY = INT32_MIN;
        std::chrono::steady_clock::time_point lastSent;
    } g_drag;

    CHyprSignalListener g_motion, g_ended, g_mouse;

    // hyprbars' button row, as RoninOS sets it in hypr/roninos/titlebars.lua: buttons of 28 px with
    // 4 px between them, 10 px from the bar's right end; close, then maximize, then minimize.
    constexpr double BAR_PADDING = 10, BUTTON_PADDING = 4, BUTTON_SIZE = 28;
    constexpr int    MAXIMIZE_INDEX = 1;
    constexpr auto   HOVER_DELAY    = std::chrono::milliseconds(450);

    struct SHover {
        std::string     address; // window whose maximize button is under the pointer
        Vector2D        centre;
        int             top  = 0;
        bool            sent = false;
        SP<CEventLoopTimer> timer;
    } g_hover;

    void post(std::string data) {
        IPC::Socket2::sock()->postEvent({.event = "roninossnap", .data = std::move(data)});
    }

    std::string addressOf(const PHLWINDOW& w) {
        return std::format("0x{:x}", reinterpret_cast<uintptr_t>(w.get()));
    }

    std::string extentsOf(const PHLWINDOW& w) {
        const auto ext = w->getFullWindowReservedArea();
        return std::format("{},{},{},{}", (int)std::round(ext.topLeft.y), (int)std::round(ext.bottomRight.x), (int)std::round(ext.bottomRight.y),
                           (int)std::round(ext.topLeft.x));
    }

    std::string listExtents() {
        std::string out;
        for (const auto& w : Desktop::windowState()->windows()) {
            if (!w || !w->mapped())
                continue;
            out += std::format("{} {}\n", addressOf(w), extentsOf(w));
        }
        return out;
    }

    void onMotion() {
        const auto& drag = g_layoutManager->dragController();
        if (drag->mode() != MBIND_MOVE || !drag->target())
            return;
        const auto w = drag->target()->window();
        if (!w || !w->isFloating())
            return;

        if (!g_drag.active || g_drag.address != addressOf(w)) {
            g_drag = {.active = true, .address = addressOf(w)};
            post(std::format("start,{},{}", g_drag.address, extentsOf(w)));
        }

        // at most ~120 updates a second, and only when the pointer moved a whole pixel
        const auto pos = g_pInputManager->getMouseCoordsInternal();
        const int  x = (int)std::round(pos.x), y = (int)std::round(pos.y);
        const auto now = std::chrono::steady_clock::now();
        if ((x == g_drag.lastX && y == g_drag.lastY) || now - g_drag.lastSent < std::chrono::milliseconds(8))
            return;
        g_drag.lastX = x, g_drag.lastY = y, g_drag.lastSent = now;
        post(std::format("move,{},{}", x, y));
    }

    // the maximize button under the pointer, if any: the window and the button's centre
    std::optional<std::pair<PHLWINDOW, Vector2D>> maximizeButtonAt(const Vector2D& pos) {
        const auto w = Desktop::viewState()->hitTest().windowAt(pos, Desktop::View::RESERVED_EXTENTS | Desktop::View::INPUT_EXTENTS | Desktop::View::ALLOW_FLOATING);
        if (!w || !w->isFloating())
            return std::nullopt;
        for (const auto& d : w->presentation().decorations()) {
            if (d->getDisplayName() != "Hyprbar")
                continue;
            const auto box   = g_pDecorationPositioner->getWindowDecorationBox(d.get());
            const double x   = box.x + box.w - BAR_PADDING - BUTTON_PADDING - BUTTON_SIZE - MAXIMIZE_INDEX * (BUTTON_PADDING + BUTTON_SIZE);
            const double y   = box.y + std::floor((box.h - BUTTON_SIZE) / 2.0);
            if (box.h > 0 && pos.x >= x && pos.x < x + BUTTON_SIZE + BUTTON_PADDING && pos.y >= y && pos.y < y + BUTTON_SIZE)
                return std::pair{w, Vector2D{x + BUTTON_SIZE / 2.0, y + BUTTON_SIZE / 2.0}};
        }
        return std::nullopt;
    }

    void onMouse(const Vector2D& pos) {
        if (g_layoutManager->dragController()->target())
            return;
        const auto hit = maximizeButtonAt(pos);
        if (!hit) {
            g_hover.address.clear();
            g_hover.sent = false;
            if (g_hover.timer)
                g_hover.timer->updateTimeout(std::nullopt);
            return;
        }
        const auto address = addressOf(hit->first);
        if (address == g_hover.address)
            return;
        g_hover.address = address;
        g_hover.centre  = hit->second;
        g_hover.top     = (int)std::round(hit->first->getFullWindowReservedArea().topLeft.y);
        g_hover.sent    = false;
        g_hover.timer->updateTimeout(HOVER_DELAY);
    }

    void onHoverTimer() {
        if (g_hover.address.empty() || g_hover.sent)
            return;
        // still there?
        const auto hit = maximizeButtonAt(g_pInputManager->getMouseCoordsInternal());
        if (!hit || addressOf(hit->first) != g_hover.address)
            return;
        g_hover.sent = true;
        post(std::format("hovermax,{},{},{},{}", g_hover.address, (int)std::round(g_hover.centre.x), (int)std::round(g_hover.centre.y), g_hover.top));
    }

    void onEnded() {
        if (!g_drag.active)
            return;
        const auto pos = g_pInputManager->getMouseCoordsInternal();
        post(std::format("end,{},{},{}", g_drag.address, (int)std::round(pos.x), (int)std::round(pos.y)));
        g_drag = {};
    }
}

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    PHANDLE = handle;

    if (std::string{__hyprland_api_get_hash()} != std::string{__hyprland_api_get_client_hash()}) {
        HyprlandAPI::addNotification(PHANDLE, "[roninos-snap] built for another Hyprland: snapping is off", CHyprColor{1.0, 0.2, 0.2, 1.0}, 5000);
        throw std::runtime_error("[roninos-snap] version mismatch");
    }

    g_motion = g_layoutManager->dragController()->m_events.motion.listen([] { onMotion(); });
    g_ended  = g_layoutManager->dragController()->m_events.ended.listen([] { onEnded(); });
    g_mouse  = Event::bus()->m_events.input.mouse.move.listen([](Vector2D pos, Event::SCallbackInfo&) { onMouse(pos); });

    HyprlandAPI::registerHyprCtlCommand(PHANDLE,
                                        {.name    = "roninossnap",
                                         .match   = IPC::Socket1::COMMAND_MATCH_EXACT,
                                         .handler = [](const IPC::Socket1::SRequest&) { return IPC::Socket1::SResponse{listExtents()}; }});

    g_hover.timer = makeShared<CEventLoopTimer>(std::nullopt, [](SP<CEventLoopTimer>, void*) { onHoverTimer(); }, nullptr);
    g_pEventLoopManager->addTimer(g_hover.timer);

    return {"roninos-snap", "Reports window drags to the RoninOS Snap Assistant.", "holypanda.dev", "1.0"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    g_motion.reset();
    g_ended.reset();
    g_mouse.reset();
    if (g_hover.timer)
        g_pEventLoopManager->removeTimer(g_hover.timer);
    g_hover = {};
}
