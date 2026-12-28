#include <Mod/CppUserModBase.hpp>
#include <DynamicOutput/DynamicOutput.hpp>
#include <LuaMadeSimple/LuaMadeSimple.hpp>
#include <Unreal/Hooks/Hooks.hpp>
#include <Unreal/UEngine.hpp>
#include <Unreal/FWorldContext.hpp>
#include <Unreal/World.hpp>
#include <Unreal/FURL.hpp>
#include <UE4SSProgram.hpp>

#include <atomic>
#include <chrono>
#include <cstdlib>
#include <thread>

#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <Windows.h>

#include "transport.hpp"

using namespace RC;
using namespace RC::Unreal;

auto pt_register_trace(const LuaMadeSimple::Lua& lua) -> void; // trace.cpp
auto pt_register_net(const LuaMadeSimple::Lua& lua) -> void;   // net.cpp
auto pt_register_mute(const LuaMadeSimple::Lua& lua) -> void;  // mute.cpp
auto pt_register_blackbox(const LuaMadeSimple::Lua& lua) -> void; // blackbox.cpp
auto pt_register_msg(const LuaMadeSimple::Lua& lua) -> void;   // msg.cpp
auto pt_register_find(const LuaMadeSimple::Lua& lua) -> void;  // find.cpp
auto pt_register_damage(const LuaMadeSimple::Lua& lua) -> void; // damage.cpp
auto pt_register_music(const LuaMadeSimple::Lua& lua) -> void; // music.cpp
auto pt_register_blocklist(const LuaMadeSimple::Lua& lua) -> void; // blocklist.cpp
auto pt_register_objindex(const LuaMadeSimple::Lua& lua) -> void;  // objindex.cpp
auto pt_objindex_shutdown() -> void;
auto pt_blackbox_install() -> void;
auto pt_blackbox_set_game_thread() -> void;
auto pt_background_install() -> void; // background.cpp

static constexpr const char* NATIVE_VERSION = "0.9.8.2";

// Lua hot reload (test runs): UE4SS uninstalls a Lua mod on its event loop thread while the game thread keeps firing
// that mod's hooks (a host with a guest died on the first RestartMod). The game thread waits in an engine tick instead.
// 0 idle, 1 armed, 2 game thread waiting, 3 the new Lua mod started
static std::atomic<int> g_reload{};
static auto wait_while(int state, std::chrono::seconds limit) -> bool
{
    auto end = std::chrono::steady_clock::now() + limit;
    while (g_reload == state)
    {
        if (std::chrono::steady_clock::now() > end) return false;
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    return true;
}

namespace pt_guard // guard.cpp
{
    auto install() -> void;
    auto register_lua(const LuaMadeSimple::Lua& l) -> void;
}

// X1b: native travel (Browse -> LoadMap) drops ?listen, so the host would come back standalone.
// MSVC x64 passes the by-value FURL as a pointer to the caller's temporary (the callee destroys it), so we take it
// as FURL* and edit it before the real LoadMap. UE4SS's own LoadMap callbacks only get copies.
using LoadMapFn = bool (*)(UEngine*, FWorldContext*, FURL*, UObject*, FString*);
static LoadMapFn g_load_map{};
static bool g_keep_listen{};
// S1: the host listens on every gameplay map, also the first one loaded from the standalone menu
static bool g_auto_listen{};

static auto is_listening(UObject* world) -> bool
{
    if (!world) return false;
    auto driver = *world->GetValuePtrByPropertyNameInChain<UObject*>(STR("NetDriver"));
    return driver && !*driver->GetValuePtrByPropertyNameInChain<UObject*>(STR("ServerConnection"));
}

static int g_rejoin_failed_retries{};

static auto keep_listen_load_map(UEngine* engine, FWorldContext* context, FURL* url, UObject* pending, FString* error) -> bool
{
    bool menu = wcsstr(*url->Map, STR("MainMenu")) != nullptr;
    if (!menu) g_rejoin_failed_retries = 0;
    if ((g_keep_listen || g_auto_listen) && !pending)
    {
        bool has = false;
        for (auto& op : url->Op) has = has || _wcsicmp(*op, STR("listen")) == 0;
        // the main menu stays standalone (QuitToMenu)
        bool listening = is_listening(context->GetThisCurrentWorld().Get());
        if (listening) transport_direct_reset();
        bool add = !has && !menu && (listening || g_auto_listen);
        if (add) url->Op.Add(FString(STR("listen")));
        Output::send<LogLevel::Verbose>(STR("[PacificTogether] PT|native keeplisten map={} listening={} had={} added={}\n"),
                                        *url->Map, listening, has, add);
    }
    return g_load_map(engine, context, url, pending, error);
}

// Guest: the host's map change closes our connection and the engine browses to "?closed" (or "?failed" on timeout/hitch)
// = the main menu. While a session is wanted, browse straight back to the host instead: we wait on the old map until the
// host has loaded (no menu). After 2 consecutive "?failed" retries we still fall back to the menu where session.lua retries.
using BrowseFn = int (*)(UEngine*, FWorldContext*, FURL*, FString*);
static BrowseFn g_browse{};
static std::wstring g_rejoin_host; // "ip" or "ip:port"; empty = off (PTNative_SetRejoin)

static auto in_gameplay_world(FWorldContext* context) -> bool
{
    if (!context) return false;
    auto* w = context->GetThisCurrentWorld().Get();
    if (!w) return false;
    auto name = w->GetName();
    return name.find(STR("MainMenu")) == std::wstring::npos;
}

static auto rejoin_browse(UEngine* engine, FWorldContext* context, FURL* url, FString* error) -> int
{
    bool closed = false, failed = false;
    for (auto& op : url->Op)
    {
        closed = closed || _wcsicmp(*op, STR("closed")) == 0;
        failed = failed || _wcsicmp(*op, STR("failed")) == 0;
    }
    bool retry_failed = failed && !closed && in_gameplay_world(context) && g_rejoin_failed_retries < 2;
    if ((closed || retry_failed) && url->Host.Len() == 0 && !g_rejoin_host.empty())
    {
        if (closed) g_rejoin_failed_retries = 0;
        else ++g_rejoin_failed_retries;
        // Stop any previous direct-UDP active probes immediately so no PTM0 datagram fires during the new UE handshake.
        transport_direct_reset();
        auto host = g_rejoin_host;
        int port = 7777;
        if (auto colon = host.rfind(L':'); colon != std::wstring::npos)
        {
            port = _wtoi(host.c_str() + colon + 1);
            host = host.substr(0, colon);
        }
        url->Host = FString(host.c_str());
        url->Port = port;
        url->Op.Empty();
        Output::send<LogLevel::Verbose>(STR("[PacificTogether] PT|native rejoin browse {}:{} ({}, retry={}) instead of the menu\n"),
                                        host, port, closed ? STR("closed") : STR("failed"), g_rejoin_failed_retries);
    }
    return g_browse(engine, context, url, error);
}

// Swaps one virtual of the engine; Browse/TickWorldTravel call LoadMap and Browse through the vtable. UE4SS's detour stays behind ours.
static auto patch_slot(UEngine* engine, const wchar_t* name, void* mine) -> void*
{
    auto offset = UEngine::VTableLayoutMap.at(name);
    auto slot = reinterpret_cast<void**>(*reinterpret_cast<uint8_t**>(engine) + offset);
    DWORD old{};
    if (!VirtualProtect(slot, sizeof(void*), PAGE_READWRITE, &old))
    {
        Output::send<LogLevel::Error>(STR("[PacificTogether] PT|error native vtable protect failed {}\n"), name);
        return nullptr;
    }
    auto original = *slot;
    *slot = mine;
    VirtualProtect(slot, sizeof(void*), old, &old);
    Output::send<LogLevel::Verbose>(STR("[PacificTogether] PT|native {} patched slot=0x{:x} original={}\n"), name, offset, original);
    return original;
}

static auto patch_load_map(UEngine* engine) -> void
{
    g_load_map = reinterpret_cast<LoadMapFn>(patch_slot(engine, STR("LoadMap"), reinterpret_cast<void*>(&keep_listen_load_map)));
    // patch_load_map runs again while LoadMap is unpatched: never wrap Browse twice
    if (!g_browse) g_browse = reinterpret_cast<BrowseFn>(patch_slot(engine, STR("Browse"), reinterpret_cast<void*>(&rejoin_browse)));
}

// S4: the Steam build id of the running game, through the game's own steam_api64.dll; 0 when Steam is not up
static auto game_build() -> int
{
    auto steam = GetModuleHandleW(L"steam_api64.dll");
    if (!steam) return 0;
    auto apps = reinterpret_cast<void* (*)()>(GetProcAddress(steam, "SteamAPI_SteamApps_v008"));
    auto build_id = reinterpret_cast<int (*)(void*)>(GetProcAddress(steam, "SteamAPI_ISteamApps_GetAppBuildId"));
    void* self = apps ? apps() : nullptr;
    return self && build_id ? build_id(self) : 0;
}

class PacificTogetherNative : public CppUserModBase
{
  public:
    PacificTogetherNative() : CppUserModBase()
    {
        ModName = STR("PacificTogether");
        ModVersion = STR("0.9.8.2");
        ModDescription = STR("Pacific Together native layer");
        ModAuthors = STR("Pacific Together contributors");
        Output::send<LogLevel::Verbose>(STR("[PacificTogether] PT|native loaded\n"));
        pt_guard::install();
        pt_background_install();
    }

    ~PacificTogetherNative() override
    {
        pt_car_sync_shutdown();
        transport_shutdown();
        steam_shutdown();
        pt_objindex_shutdown();
    }

    auto on_unreal_init() -> void override
    {
        pt_blackbox_install();
        // the first LoadMap (boot -> menu) hands us the live engine; patch its vtable then
        Hook::RegisterLoadMapPreCallback([](auto&, UEngine* engine, FWorldContext&, FURL, UPendingNetGame*, FString&) {
            pt_car_sync_shutdown();
            pt_blackbox_set_game_thread();
            if (!g_load_map) patch_load_map(engine);
        }, {true, true, STR("PacificTogether"), STR("PatchLoadMap")});
        // outside UE4SS's own Lua game-thread work (a separate tick callback), so its Lua lock is free for the uninstall
        Hook::RegisterEngineTickPreCallback([](auto&, UEngine*, float, bool) {
            int armed = 1;
            if (!g_reload.compare_exchange_strong(armed, 2)) return;
            bool started = wait_while(2, std::chrono::seconds(10));
            g_reload = 0;
            Output::send<LogLevel::Verbose>(STR("[PacificTogether] PT|native reload resumed started={}\n"), started);
        }, {false, true, STR("PacificTogether"), STR("ReloadWait")});
    }

    // Called after every Lua mod starts; ours and the test mod (PacificTogetherTest) get the functions.
    // Hook callbacks run in their own Lua state, so register everywhere.
    auto on_lua_start(StringViewType mod_name, LuaMadeSimple::Lua& lua, LuaMadeSimple::Lua& main_lua, LuaMadeSimple::Lua& async_lua, LuaMadeSimple::Lua* hook_lua)
            -> void override
    {
        if (!mod_name.starts_with(STR("PacificTogether"))) return;
        if (mod_name == STR("PacificTogether")) { int waiting = 2; g_reload.compare_exchange_strong(waiting, 3); }
        for (auto* l : {&lua, &main_lua, &async_lua, hook_lua})
        {
            if (!l) continue;
            pt_register_trace(*l);
            pt_register_net(*l);
            pt_register_mute(*l);
            pt_register_blackbox(*l);
            pt_register_msg(*l);
            pt_register_find(*l);
            pt_register_damage(*l);
            pt_register_music(*l);
            pt_register_blocklist(*l);
            pt_register_objindex(*l);
            pt_register_car_sync(*l);
            motion_bin_register(*l);
            pt_register_wwise(*l);
            pt_guard::register_lua(*l);
            l->register_function("PTNative_Version", [](const LuaMadeSimple::Lua& l) -> int {
                l.set_string(NATIVE_VERSION);
                return 1;
            });
            // PTNative_SetKeepListen(bool): while on, native travel from a listening host keeps listening. Returns whether LoadMap is patched.
            l->register_function("PTNative_SetKeepListen", [](const LuaMadeSimple::Lua& l) -> int {
                g_keep_listen = l.get_bool();
                l.set_bool(g_load_map != nullptr);
                return 1;
            });
            // PTNative_SetRejoin("ip[:port]" or ""): while set, a dropped connection browses back to that host instead of the menu.
            // Returns whether Browse is patched.
            l->register_function("PTNative_SetRejoin", [](const LuaMadeSimple::Lua& l) -> int {
                auto host = std::string(l.get_string());
                g_rejoin_host.assign(host.begin(), host.end());
                l.set_bool(g_browse != nullptr);
                return 1;
            });
            l->register_function("PTNative_GameBuild", [](const LuaMadeSimple::Lua& l) -> int {
                l.set_integer(game_build());
                return 1;
            });
            // PTNative_CommandLine() -> the process's command line (Steam appends "+connect_lobby <id>" for Join Game)
            l->register_function("PTNative_CommandLine", [](const LuaMadeSimple::Lua& l) -> int {
                l.set_string(GetCommandLineA());
                return 1;
            });
            // PTNative_SetAutoListen(bool): while on, every non-menu map the host loads (not a client join) listens. Returns whether LoadMap is patched.
            l->register_function("PTNative_SetAutoListen", [](const LuaMadeSimple::Lua& l) -> int {
                g_auto_listen = l.get_bool();
                l.set_bool(g_load_map != nullptr);
                return 1;
            });
#ifndef PT_PUBLIC // T08: test-only natives are not compiled into the public DLL (tools/package)
            if (std::getenv("PT_SCENARIO"))
            {
                // One machine-wide clock lets two test processes compare simultaneous state without estimating network delay.
                l->register_function("PTNative_TestMonotonicSeconds", [](const LuaMadeSimple::Lua& l) -> int {
                    LARGE_INTEGER ticks{}, frequency{};
                    QueryPerformanceCounter(&ticks);
                    QueryPerformanceFrequency(&frequency);
                    l.set_number(static_cast<double>(ticks.QuadPart) / frequency.QuadPart);
                    return 1;
                });
                // test runs only: PTNative_ReloadLua() right before RestartMod("PacificTogether"). The event queued here
                // runs before the reinstall's and holds it until the game thread waits. Returns false while one is under way.
                l->register_function("PTNative_ReloadLua", [](const LuaMadeSimple::Lua& l) -> int {
                    int idle = 0;
                    bool ok = g_reload.compare_exchange_strong(idle, 1);
                    if (ok)
                    {
                        UE4SSProgram::get_program().queue_event([] {
                            if (wait_while(1, std::chrono::seconds(5))) return;
                            int armed = 1;
                            g_reload.compare_exchange_strong(armed, 0);
                            Output::send<LogLevel::Warning>(STR("[PacificTogether] PT|native reload: game thread did not wait, reinstalling anyway\n"));
                        });
                    }
                    l.set_bool(ok);
                    return 1;
                });
            }
#endif
            transport_register(*l);
            steam_register(*l);
        }
    }
};

extern "C"
{
    __declspec(dllexport) CppUserModBase* start_mod() { return new PacificTogetherNative(); }
    __declspec(dllexport) void uninstall_mod(CppUserModBase* mod) { delete mod; }
}
