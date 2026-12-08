// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include <fcitx-utils/dbus/matchrule.h>
#include <fcitx-utils/dbus/message.h>
#include <fcitx-utils/dbus/servicewatcher.h>
#include <fcitx-utils/key.h>
#include <fcitx-utils/keysym.h>
#include <fcitx-utils/trackableobject.h>
#include <fcitx/addonfactory.h>
#include <fcitx/addoninstance.h>
#include <fcitx/addonmanager.h>
#include <fcitx/candidatelist.h>
#include <fcitx/event.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputpanel.h>
#include <fcitx/instance.h>
#include <fcitx/userinterface.h>

#if __has_include(<dbus_public.h>)
#include <dbus_public.h>
#else
#include <fcitx-module/dbus/dbus_public.h>
#endif

namespace {

constexpr const char *kKimpanelService = "org.kde.impanel";
constexpr const char *kKimpanelPath = "/org/kde/impanel";
constexpr const char *kGridInterface = "org.calico.impanel.Grid";
constexpr int kGridPageSize = 45;
constexpr int kGridCols = 9;

int initialGlobalCursor(const fcitx::CandidateList &list) {
    if (const auto *bc = list.toBulkCursor()) {
        const int g = bc->globalCursorIndex();
        if (g >= 0) {
            return g;
        }
    }
    if (const auto *common = dynamic_cast<const fcitx::CommonCandidateList *>(&list)) {
        const int g = common->globalCursorIndex();
        if (g >= 0) {
            return g;
        }
    }
    const int cur = std::max(0, list.cursorIndex());
    if (const auto *pg = list.toPageable()) {
        const int p = pg->currentPage();
        if (p > 0 && list.size() > 0) {
            return p * list.size() + cur;
        }
    }
    return cur;
}

class CalicoBulkGridCandidateList final : public fcitx::CandidateList,
                                       public fcitx::PageableCandidateList,
                                       public fcitx::CursorModifiableCandidateList,
                                       public fcitx::BulkCandidateList {
public:
    CalicoBulkGridCandidateList(fcitx::InputContext *ic,
                             std::shared_ptr<fcitx::CandidateList> inner,
                             int globalCursor)
        : ic_(ic->watch()), inner_(std::move(inner)) {
        setPageable(this);
        setCursorModifiable(this);
        setBulk(this);
        for (int i = 0; i < kGridPageSize; ++i) {
            labels_[i] = fcitx::Text(std::to_string((i % kGridCols) + 1) + ".");
        }
        const int total = totalCount();
        const int clamped = total > 0 ? std::clamp(globalCursor, 0, total - 1) : 0;
        page_ = clamped / kGridPageSize;
        cursorInPage_ = clamped % kGridPageSize;
    }

    bool isExpanded() const { return expanded_; }

    void setExpanded(bool exp) {
        if (expanded_ == exp) {
            return;
        }
        expanded_ = exp;
        if (exp && inner_) {
            const int total = totalCount();
            const int g =
                total > 0 ? std::clamp(initialGlobalCursor(*inner_), 0, total - 1) : 0;
            page_ = g / kGridPageSize;
            cursorInPage_ = g % kGridPageSize;
        }
    }

    int totalCount() const {
        const auto *bulk = inner_ ? inner_->toBulk() : nullptr;
        return bulk ? std::max(0, bulk->totalSize()) : 0;
    }

    const fcitx::CandidateWord &candidateFromAll(int idx) const override {
        return inner_->toBulk()->candidateFromAll(idx);
    }

    int totalSize() const override { return totalCount(); }

    const fcitx::Text &label(int idx) const override {
        if (!expanded_) {
            return inner_ ? inner_->label(idx) : emptyLabel_;
        }
        if (idx < 0 || idx >= size()) {
            return emptyLabel_;
        }
        return labels_[idx];
    }

    const fcitx::CandidateWord &candidate(int idx) const override {
        if (!expanded_) {
            return inner_->candidate(idx);
        }
        const int total = totalCount();
        const int g = std::clamp(page_ * kGridPageSize + idx, 0, std::max(0, total - 1));
        return inner_->toBulk()->candidateFromAll(g);
    }

    int size() const override {
        if (!expanded_) {
            return inner_ ? inner_->size() : 0;
        }
        const int total = totalCount();
        const int start = page_ * kGridPageSize;
        return start < total ? std::min(kGridPageSize, total - start) : 0;
    }

    int cursorIndex() const override {
        if (!expanded_) {
            return inner_ ? inner_->cursorIndex() : -1;
        }
        const int s = size();
        return s > 0 ? std::clamp(cursorInPage_, 0, s - 1) : -1;
    }

    fcitx::CandidateLayoutHint layoutHint() const override {
        return inner_ ? inner_->layoutHint() : fcitx::CandidateLayoutHint::Horizontal;
    }

    void setCursorIndex(int index) override {
        if (!expanded_) {
            if (auto *cm = inner_ ? inner_->toCursorModifiable() : nullptr) {
                cm->setCursorIndex(index);
            }
            return;
        }
        const int s = size();
        if (s > 0) {
            cursorInPage_ = std::clamp(index, 0, s - 1);
        }
    }

    bool hasPrev() const override {
        if (!expanded_) {
            const auto *pg = inner_ ? inner_->toPageable() : nullptr;
            return pg ? pg->hasPrev() : false;
        }
        return page_ > 0;
    }

    bool hasNext() const override {
        if (!expanded_) {
            const auto *pg = inner_ ? inner_->toPageable() : nullptr;
            return pg ? pg->hasNext() : false;
        }
        return (page_ + 1) * kGridPageSize < totalCount();
    }

    void prev() override {
        if (!expanded_) {
            if (auto *pg = inner_ ? inner_->toPageable() : nullptr) {
                pg->prev();
            }
            return;
        }
        if (!hasPrev()) {
            return;
        }
        --page_;
        usedNext_ = true;
        cursorInPage_ = 0;
        if (auto *ic = ic_.get()) {
            ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
        }
    }

    void next() override {
        if (!expanded_) {
            if (auto *pg = inner_ ? inner_->toPageable() : nullptr) {
                pg->next();
            }
            return;
        }
        if (!hasNext()) {
            return;
        }
        ++page_;
        usedNext_ = true;
        cursorInPage_ = 0;
        if (auto *ic = ic_.get()) {
            ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
        }
    }

    bool usedNextBefore() const override {
        if (!expanded_) {
            const auto *pg = inner_ ? inner_->toPageable() : nullptr;
            return pg ? pg->usedNextBefore() : false;
        }
        return usedNext_;
    }

    int totalPages() const override {
        if (!expanded_) {
            const auto *pg = inner_ ? inner_->toPageable() : nullptr;
            return pg ? pg->totalPages() : -1;
        }
        const int total = totalCount();
        return total > 0 ? (total + kGridPageSize - 1) / kGridPageSize : 0;
    }

    int currentPage() const override {
        if (!expanded_) {
            const auto *pg = inner_ ? inner_->toPageable() : nullptr;
            return pg ? pg->currentPage() : -1;
        }
        return page_;
    }

    void setPage(int page) override {
        if (!expanded_) {
            if (auto *pg = inner_ ? inner_->toPageable() : nullptr) {
                pg->setPage(page);
            }
            return;
        }
        if (page >= 0 && page < totalPages() && page != page_) {
            page_ = page;
            cursorInPage_ = 0;
            if (auto *ic = ic_.get()) {
                ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel);
            }
        }
    }

private:
    fcitx::TrackableObjectReference<fcitx::InputContext> ic_;
    std::shared_ptr<fcitx::CandidateList> inner_;
    std::array<fcitx::Text, kGridPageSize> labels_;
    fcitx::Text emptyLabel_;
    int page_ = 0;
    int cursorInPage_ = 0;
    bool expanded_ = true;
    bool usedNext_ = false;
};

bool hasActiveCandidates(fcitx::InputContext *ic) {
    if (!ic || !ic->hasFocus()) {
        return false;
    }
    const auto list = ic->inputPanel().candidateList();
    return list && !list->empty();
}

struct TrackedKey {
    int code = 0;
    fcitx::KeySym sym = FcitxKey_None;
};

class CalicoGridAddon final : public fcitx::AddonInstance {
public:
    explicit CalicoGridAddon(fcitx::Instance *instance) : instance_(instance) {
        if (auto *dbusAddon = instance_->addonManager().addon("dbus", true);
            dbusAddon) {
            bus_ = dbusAddon->call<fcitx::IDBusModule::bus>();
        }
        if (bus_ && bus_->isOpen()) {
            watcher_ = std::make_unique<fcitx::dbus::ServiceWatcher>(*bus_);
            watcherEntry_ = watcher_->watchService(
                kKimpanelService,
                [this](const std::string &, const std::string &,
                       const std::string &newOwner) {
                    impanelAvailable_ = !newOwner.empty();
                    if (!impanelAvailable_) {
                        gridExpanded_ = false;
                    }
                });

            gridStateSlot_ = bus_->addMatch(
                fcitx::dbus::MatchRule(
                    fcitx::dbus::MessageType::Signal, "", "", kKimpanelPath,
                    kGridInterface, "GridStateChanged"),
                [this](fcitx::dbus::Message &msg) {
                    bool visible = false;
                    bool expanded = false;
                    msg >> visible >> expanded;
                    if (msg) {
                        const bool prev = gridExpanded_;
                        if (!visible) {
                            gridExpanded_ = false;
                        } else if (expanded) {
                            gridExpanded_ = true;
                        } else if (std::chrono::steady_clock::now() - lastExpandAt_ >
                                   std::chrono::milliseconds(150)) {
                            gridExpanded_ = false;
                        }
                        if (!prev && gridExpanded_) {
                            wrapForGrid(instance_->mostRecentInputContext(), true);
                        }
                    }
                    return false;
                });
        }

        keyHandler_ = instance_->watchEvent(
            fcitx::EventType::InputContextKeyEvent,
            fcitx::EventWatcherPhase::PreInputMethod,
            [this](fcitx::Event &event) {
                onKeyEvent(static_cast<fcitx::KeyEvent &>(event));
            });

        uiHandler_ = instance_->watchEvent(
            fcitx::EventType::InputContextUpdateUI,
            fcitx::EventWatcherPhase::PostInputMethod,
            [this](fcitx::Event &event) {
                auto &ev = static_cast<fcitx::InputContextUpdateUIEvent &>(event);
                if (ev.component() != fcitx::UserInterfaceComponent::InputPanel) {
                    return;
                }
                auto *ic = ev.inputContext();
                if (!hasActiveCandidates(ic)) {
                    gridExpanded_ = false;
                    return;
                }
                if (gridExpanded_ && impanelAvailable_) {
                    wrapForGrid(ic, false);
                }
            });

        focusOutHandler_ = instance_->watchEvent(
            fcitx::EventType::InputContextFocusOut,
            fcitx::EventWatcherPhase::PostInputMethod,
            [this](fcitx::Event &) { resetState(); });

        resetHandler_ = instance_->watchEvent(
            fcitx::EventType::InputContextReset,
            fcitx::EventWatcherPhase::PostInputMethod,
            [this](fcitx::Event &) { resetState(); });

        deactivatedHandler_ = instance_->watchEvent(
            fcitx::EventType::InputContextInputMethodDeactivated,
            fcitx::EventWatcherPhase::PostInputMethod,
            [this](fcitx::Event &) { resetState(); });
    }

private:
    void resetState() {
        gridExpanded_ = false;
    }

    bool wrapForGrid(fcitx::InputContext *ic, bool notifyUi) {
        if (!ic) {
            return false;
        }
        auto &panel = ic->inputPanel();
        auto list = panel.candidateList();
        if (!list || list->empty()) {
            return false;
        }
        if (auto *wrapped = dynamic_cast<CalicoBulkGridCandidateList *>(list.get())) {
            if (wrapped->isExpanded()) {
                return false;
            }
            wrapped->setExpanded(true);
            if (notifyUi) {
                ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel, true);
            }
            return true;
        }
        const auto *bulk = list->toBulk();
        if (!bulk || list->label(0).empty() || list->size() >= kGridPageSize ||
            bulk->totalSize() <= list->size()) {
            return false;
        }
        const int g = initialGlobalCursor(*list);
        panel.setCandidateList(
            std::make_unique<CalicoBulkGridCandidateList>(ic, std::move(list), g));
        if (notifyUi) {
            ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel, true);
        }
        return true;
    }

    bool unwrapFromGrid(fcitx::InputContext *ic, bool notifyUi) {
        if (!ic) {
            return false;
        }
        auto list = ic->inputPanel().candidateList();
        auto *wrapped = dynamic_cast<CalicoBulkGridCandidateList *>(list.get());
        if (!wrapped || !wrapped->isExpanded()) {
            return false;
        }
        wrapped->setExpanded(false);
        if (notifyUi) {
            ic->updateUserInterface(fcitx::UserInterfaceComponent::InputPanel, true);
        }
        return true;
    }

    void trackFilteredRelease(const fcitx::KeyEvent &event) {
        if (suppressedReleases_.size() >= 16) {
            suppressedReleases_.erase(suppressedReleases_.begin());
        }
        suppressedReleases_.push_back({event.rawKey().code(), event.rawKey().sym()});
    }

    bool consumeFilteredRelease(const fcitx::KeyEvent &event) {
        const int code = event.rawKey().code();
        const auto sym = event.rawKey().sym();
        const auto it = std::find_if(
            suppressedReleases_.begin(), suppressedReleases_.end(),
            [code, sym](const TrackedKey &k) {
                return (code != 0 && k.code == code) || (code == 0 && k.sym == sym);
            });
        if (it == suppressedReleases_.end()) {
            return false;
        }
        suppressedReleases_.erase(it);
        return true;
    }

    void sendAction(const std::string &action) {
        if (!bus_ || !bus_->isOpen() || !impanelAvailable_) {
            return;
        }
        auto msg = bus_->createMethodCall(
            kKimpanelService, kKimpanelPath, kGridInterface, "Action");
        msg << action;
        if (msg) {
            msg.send();
            bus_->flush();
        }
    }

    void filterAndDispatch(fcitx::KeyEvent &event, const std::string &action) {
        trackFilteredRelease(event);
        event.filterAndAccept();
        sendAction(action);
    }

    void onKeyEvent(fcitx::KeyEvent &event) {
        if (event.isRelease()) {
            if (consumeFilteredRelease(event)) {
                event.filterAndAccept();
            }
            return;
        }

        if (!impanelAvailable_ || !bus_ || !bus_->isOpen()) {
            resetState();
            return;
        }

        auto *ic = event.inputContext();
        if (!hasActiveCandidates(ic)) {
            resetState();
            return;
        }

        const fcitx::Key key = event.key();
        const auto mods =
            key.states() & fcitx::KeyStates{fcitx::KeyState::Ctrl,
                                            fcitx::KeyState::Alt,
                                            fcitx::KeyState::Shift,
                                            fcitx::KeyState::Super};

        // Tab toggles compact strip <-> multi-row grid only when candidates exist.
        if (key.sym() == FcitxKey_Tab && mods == fcitx::KeyStates{}) {
            gridExpanded_ = !gridExpanded_;
            if (gridExpanded_) {
                lastExpandAt_ = std::chrono::steady_clock::now();
                wrapForGrid(ic, true);
            } else {
                unwrapFromGrid(ic, true);
            }
            filterAndDispatch(event, gridExpanded_ ? "expand" : "collapse");
            return;
        }

        if (gridExpanded_ &&
            (key.sym() == FcitxKey_ISO_Left_Tab ||
             (key.sym() == FcitxKey_Tab && mods == fcitx::KeyState::Shift))) {
            gridExpanded_ = false;
            unwrapFromGrid(ic, true);
            filterAndDispatch(event, "collapse");
            return;
        }

        if (!gridExpanded_) {
            return;
        }

        if (mods != fcitx::KeyStates{}) {
            return;
        }

        switch (key.sym()) {
        case FcitxKey_Escape:
            gridExpanded_ = false;
            unwrapFromGrid(ic, true);
            filterAndDispatch(event, "collapse");
            return;
        case FcitxKey_Left:
            filterAndDispatch(event, "left");
            return;
        case FcitxKey_Right:
            filterAndDispatch(event, "right");
            return;
        case FcitxKey_Up:
            filterAndDispatch(event, "up");
            return;
        case FcitxKey_Down:
            filterAndDispatch(event, "down");
            return;
        case FcitxKey_Return:
        case FcitxKey_KP_Enter:
        case FcitxKey_space:
            gridExpanded_ = false;
            filterAndDispatch(event, "commit");
            return;
        case FcitxKey_Page_Up:
        case FcitxKey_minus:
        case FcitxKey_KP_Subtract:
            filterAndDispatch(event, "page_up");
            return;
        case FcitxKey_Page_Down:
        case FcitxKey_equal:
        case FcitxKey_KP_Add:
            filterAndDispatch(event, "page_down");
            return;
        default:
            break;
        }

        const int d = key.digit();
        if (d >= 1 && d <= 9) {
            gridExpanded_ = false;
            filterAndDispatch(event, "digit:" + std::to_string(d));
        }
    }

    fcitx::Instance *instance_ = nullptr;
    fcitx::dbus::Bus *bus_ = nullptr;
    std::unique_ptr<fcitx::dbus::ServiceWatcher> watcher_;
    std::unique_ptr<fcitx::dbus::ServiceWatcherEntry> watcherEntry_;
    std::unique_ptr<fcitx::dbus::Slot> gridStateSlot_;
    std::unique_ptr<fcitx::HandlerTableEntry<fcitx::EventHandler>> keyHandler_;
    std::unique_ptr<fcitx::HandlerTableEntry<fcitx::EventHandler>> uiHandler_;
    std::unique_ptr<fcitx::HandlerTableEntry<fcitx::EventHandler>> focusOutHandler_;
    std::unique_ptr<fcitx::HandlerTableEntry<fcitx::EventHandler>> resetHandler_;
    std::unique_ptr<fcitx::HandlerTableEntry<fcitx::EventHandler>> deactivatedHandler_;

    bool impanelAvailable_ = false;
    bool gridExpanded_ = false;
    std::chrono::steady_clock::time_point lastExpandAt_{};
    std::vector<TrackedKey> suppressedReleases_;
};

class CalicoGridAddonFactory final : public fcitx::AddonFactory {
public:
    fcitx::AddonInstance *create(fcitx::AddonManager *manager) override {
        return new CalicoGridAddon(manager->instance());
    }
};

} // namespace

FCITX_ADDON_FACTORY_V2_BACKWARDS(calicogrid, CalicoGridAddonFactory);
