// Native C++ O(1) live object index backed by FUObjectArray create/delete listeners.
// Eliminates repeated full GUObjectArray scans (~100,000+ objects) for tracked classes in Lua FindAllOf().
// Each tracked class seeds once via UObjectGlobals::FindAllOf on first query (and after map loads),
// then stays automatically up-to-date via NotifyUObjectCreated / NotifyUObjectDeleted.
//
// Lua API:
//   PTNative_IndexTrack(className) -> bool
//   PTNative_IndexGet(className) -> { UObject, ... } | nil
//   PTNative_IndexReset() -> bool   (call on map load to re-seed cleanly)
#include <LuaMadeSimple/LuaMadeSimple.hpp>
#include <LuaType/LuaUObject.hpp>
#include <Unreal/CoreUObject/UObject/Class.hpp>
#include <Unreal/NameTypes.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/UObjectArray.hpp>
#include <Unreal/UObjectGlobals.hpp>

#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

using namespace RC;
using namespace RC::Unreal;

namespace
{
struct Bucket
{
    std::wstring wname;
    bool seeded{false};
    std::unordered_map<int32_t, const UObjectBase*> objects; // GUObjectArray index -> raw ptr for identity verification
};

std::mutex g_mutex;
std::unordered_map<int32_t, Bucket> g_buckets;              // class FName comparison index -> Bucket
std::unordered_map<int32_t, std::vector<int32_t>> g_rev;    // GUObjectArray object index -> tracked class indices
std::atomic<bool> g_has_tracked{false};
std::atomic<bool> g_shutdown{false};
bool g_listeners_installed = false;

class CreateListener final : public FUObjectCreateListener
{
  public:
    void NotifyUObjectCreated(const UObjectBase* object, int32 index) override
    {
        if (g_shutdown.load(std::memory_order_relaxed) || !g_has_tracked.load(std::memory_order_relaxed)) return;
        if (!object || index < 0) return;
        const UClass* cls = object->GetClassPrivate();
        if (!cls) return;

        // Collect matching tracked superclass FName indices under lock (integer lookups only)
        std::lock_guard lock(g_mutex);
        for (const UStruct* s = cls; s; s = s->GetSuperStruct())
        {
            uint32_t cidx = s->GetNamePrivate().GetComparisonIndex().ToUnstableInt();
            auto it = g_buckets.find(static_cast<int32_t>(cidx));
            if (it != g_buckets.end() && it->second.seeded)
            {
                if (it->second.objects.emplace(index, object).second)
                {
                    g_rev[index].push_back(static_cast<int32_t>(cidx));
                }
            }
        }
    }

    void OnUObjectArrayShutdown() override
    {
        g_shutdown.store(true, std::memory_order_relaxed);
        // the engine aborts the exit ("All UObject delete listeners should be unregistered") if a listener stays
        FUObjectArray::RemoveUObjectCreateListener(this);
    }
};

class DeleteListener final : public FUObjectDeleteListener
{
  public:
    void NotifyUObjectDeleted(const UObjectBase*, int32 index) override
    {
        if (g_shutdown.load(std::memory_order_relaxed) || !g_has_tracked.load(std::memory_order_relaxed)) return;
        std::lock_guard lock(g_mutex);
        auto rit = g_rev.find(index);
        if (rit == g_rev.end()) return;
        for (int32_t cidx : rit->second)
        {
            auto bit = g_buckets.find(cidx);
            if (bit != g_buckets.end()) bit->second.objects.erase(index);
        }
        g_rev.erase(rit);
    }

    void OnUObjectArrayShutdown() override
    {
        g_shutdown.store(true, std::memory_order_relaxed);
        FUObjectArray::RemoveUObjectDeleteListener(this);
    }
};

CreateListener g_create_listener;
DeleteListener g_delete_listener;

auto widen(const std::string& s) -> std::wstring
{
    return std::wstring(s.begin(), s.end());
}

auto ensure_listeners_locked() -> void
{
    if (!g_listeners_installed && !g_shutdown.load(std::memory_order_relaxed))
    {
        FUObjectArray::AddUObjectCreateListener(&g_create_listener);
        FUObjectArray::AddUObjectDeleteListener(&g_delete_listener);
        g_listeners_installed = true;
    }
}
} // namespace

auto pt_objindex_shutdown() -> void
{
    g_shutdown.store(true, std::memory_order_relaxed);
    std::lock_guard lock(g_mutex);
    if (g_listeners_installed)
    {
        FUObjectArray::RemoveUObjectCreateListener(&g_create_listener);
        FUObjectArray::RemoveUObjectDeleteListener(&g_delete_listener);
        g_listeners_installed = false;
    }
    g_buckets.clear();
    g_rev.clear();
    g_has_tracked.store(false, std::memory_order_relaxed);
}

auto pt_register_objindex(const LuaMadeSimple::Lua& lua) -> void
{
    lua.register_function("PTNative_IndexTrack", [](const LuaMadeSimple::Lua& l) -> int {
        auto s = std::string(l.get_string());
        if (s.empty() || g_shutdown.load(std::memory_order_relaxed))
        {
            l.set_bool(false);
            return 1;
        }
        auto ws = widen(s);
        int32_t cidx = static_cast<int32_t>(FName(ws, FNAME_Add).GetComparisonIndex().ToUnstableInt());
        std::lock_guard lock(g_mutex);
        ensure_listeners_locked();
        auto& b = g_buckets[cidx];
        if (b.wname.empty()) b.wname = std::move(ws);
        g_has_tracked.store(true, std::memory_order_relaxed);
        l.set_bool(true);
        return 1;
    });

    lua.register_function("PTNative_IndexReset", [](const LuaMadeSimple::Lua& l) -> int {
        std::lock_guard lock(g_mutex);
        for (auto& [_, b] : g_buckets)
        {
            b.seeded = false;
            b.objects.clear();
        }
        g_rev.clear();
        l.set_bool(true);
        return 1;
    });

    lua.register_function("PTNative_IndexGet", [](const LuaMadeSimple::Lua& l) -> int {
        auto s = std::string(l.get_string());
        if (s.empty() || g_shutdown.load(std::memory_order_relaxed))
        {
            l.set_nil();
            return 1;
        }
        auto ws = widen(s);
        int32_t cidx = static_cast<int32_t>(FName(ws, FNAME_Find).GetComparisonIndex().ToUnstableInt());
        if (cidx == 0)
        {
            // Class name not even in FName table yet -> definitely 0 live instances
            l.set_nil();
            return 1;
        }

        bool need_seed = false;
        std::wstring seed_name;
        std::vector<std::pair<int32_t, const UObjectBase*>> snap;
        {
            std::lock_guard lock(g_mutex);
            auto it = g_buckets.find(cidx);
            if (it == g_buckets.end())
            {
                l.set_nil();
                return 1;
            }
            if (!it->second.seeded)
            {
                need_seed = true;
                seed_name = it->second.wname;
            }
            else
            {
                snap.reserve(it->second.objects.size());
                for (const auto& kv : it->second.objects) snap.push_back(kv);
            }
        }

        if (need_seed)
        {
            std::vector<UObject*> found;
            UObjectGlobals::FindAllOf(seed_name, found);
            std::lock_guard lock(g_mutex);
            auto it = g_buckets.find(cidx);
            if (it != g_buckets.end())
            {
                it->second.objects.clear();
                for (UObject* o : found)
                {
                    if (!o) continue;
                    int32_t idx = o->GetObjectItem() ? o->GetInternalIndex() : -1;
                    if (idx >= 0)
                    {
                        if (it->second.objects.emplace(idx, o).second) g_rev[idx].push_back(cidx);
                    }
                }
                it->second.seeded = true;
                snap.reserve(it->second.objects.size());
                for (const auto& kv : it->second.objects) snap.push_back(kv);
            }
        }

        // Validate each entry via GUObjectArray::IndexToObject (O(k) where k = actual instances)
        std::vector<UObject*> live_objs;
        live_objs.reserve(snap.size());
        for (const auto& [idx, ptr] : snap)
        {
            FUObjectItem* item = FUObjectArray::IndexToObject(idx);
            if (!item || !item->IsValid(false) || item->IsUnreachable()) continue;
            UObject* obj = item->GetUObject();
            if (!obj || obj != ptr) continue;
            if (obj->HasAnyFlags(RF_ClassDefaultObject)) continue;
            live_objs.push_back(obj);
        }

        if (live_objs.empty())
        {
            l.set_nil();
            return 1;
        }

        auto table = l.prepare_new_table();
        int lua_i = 1;
        for (UObject* obj : live_objs)
        {
            table.add_key(lua_i++);
            LuaType::auto_construct_object(l, obj);
            table.fuse_pair();
        }
        table.make_local();
        return 1;
    });
}
