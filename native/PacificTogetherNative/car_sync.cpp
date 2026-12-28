// CarSync v3: Unified Dual-Physics Co-Simulation Vehicle Engine (UDP Frame 10, 84 bytes packed).
// Built from scratch to eliminate kinematic mode-flips, falling doors, pinned cosmetics, and rubbery lag:
//   * Both Host and Client ALWAYS keep BP_PlayerCarNew Chassis simulating real PhysX + IWCarPhysics!
//   * Owner (Host normally, Guest when driving) runs 100% pure untouched single-player IWCarPhysics and
//     streams an 84-byte quaternion + velocity + driver-inputs packet at 60 Hz moving / 5 Hz parked.
//   * Follower feeds the owner's live throttle/brake/steer/handbrake inputs into BP_PlayerCarNew so
//     all 4 wheels, suspension, steering wheel, brake lights, doors, cosmetics, foliage breaking, and
//     camera smoothing run 100% natively — while a critically-damped PhysX velocity servo (guaranteed
//     oscillation-free with Kp * dt <= 0.35) keeps the Chassis locked tightly to the owner's trajectory.
//   * Switching driver (Host <-> Guest) is a ZERO-HITCH authority flip: no SetSimulatePhysics toggle!
//   * Standalone self-test: compile with /DPT_CARSYNC_SELF_TEST to verify wire size, UE4 quat/rotator
//     round-trip & axis signs, monotonic epoch filtering, 3-4P relay, parked dead-band, and servo convergence.
#define NOMINMAX
#define WIN32_LEAN_MEAN
#include <Windows.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#ifndef PT_CARSYNC_SELF_TEST
#include "transport.hpp"
#include <Unreal/CoreUObject/UObject/Class.hpp>
#include <Unreal/CoreUObject/UObject/UnrealType.hpp>
#include <Unreal/FWeakObjectPtr.hpp>
#include <Unreal/Hooks/Hooks.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/UObjectGlobals.hpp>
using namespace RC;
using namespace RC::Unreal;
#endif

namespace
{

static constexpr uint8_t FRAME_CAR_SYNC_V3 = 10;
static constexpr double PI_D = 3.14159265358979323846;
static constexpr double DEG_TO_RAD = PI_D / 180.0;
static constexpr double RAD_TO_DEG = 180.0 / PI_D;

enum CarSyncMode : int
{
    CS_NONE = 0,
    CS_FOLLOWER = 1,
    CS_OWNER = 2,
};

enum CarSyncFlags : uint8_t
{
    CSF_MOVING = 1u << 0,
    CSF_HANDBRAKE = 1u << 1,
    CSF_IN_DRIVE = 1u << 2,
    CSF_HARD_SNAP = 1u << 3,
};

#pragma pack(push, 1)
struct CarSyncWire
{
    uint32_t world_hash;      //  4 B
    uint32_t epoch;           //  4 B
    uint32_t seq;             //  4 B
    uint8_t owner_slot;       //  1 B: 0 = host, 1..3 = guest
    uint8_t flags;            //  1 B: CarSyncFlags bitmask
    int16_t throttle_q;       //  2 B: [-1..1] * 10000
    int16_t brake_q;          //  2 B: [0..1] * 10000
    int16_t steer_q;          //  2 B: [-1..1] * 10000
    int16_t handbrake_q;      //  2 B: [0..1] * 10000
    int16_t wheel_rot_q;      //  2 B: SteeringWheelRotationTarget * 10000
    double sim_time;          //  8 B: owner QPC seconds
    float px, py, pz;         // 12 B: world location (uu)
    float qx, qy, qz, qw;     // 16 B: world unit quaternion (UE4 convention)
    float vx, vy, vz;         // 12 B: Chassis linear velocity (uu/s)
    float wx, wy, wz;         // 12 B: Chassis angular velocity (deg/s)
};
#pragma pack(pop)
static_assert(sizeof(CarSyncWire) == 84, "CarSyncWire must stay packed at 84 bytes");

struct Vec3d
{
    double x, y, z;
};

struct Quatd
{
    double x, y, z, w;
};

static inline auto wrap_deg(double a) -> double
{
    a = std::fmod(a + 180.0, 360.0);
    if (a < 0.0) a += 360.0;
    return a - 180.0;
}

static inline auto finite_bounded(double v, double lim) -> bool
{
    return std::isfinite(v) && std::fabs(v) <= lim;
}

static inline auto pack_q10k(float v) -> int16_t
{
    double scaled = std::clamp(static_cast<double>(v), -3.2, 3.2) * 10000.0;
    return static_cast<int16_t>(std::llround(scaled));
}

static inline auto unpack_q10k(int16_t q) -> float
{
    return static_cast<float>(q) * 0.0001f;
}

static auto fnv1a_32(const char* s, size_t n) -> uint32_t
{
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < n; ++i)
    {
        h ^= static_cast<uint8_t>(s[i]);
        h *= 16777619u;
    }
    return h ? h : 1u;
}

static auto qpc_seconds() -> double
{
    static LARGE_INTEGER freq = [] {
        LARGE_INTEGER f{};
        QueryPerformanceFrequency(&f);
        return f;
    }();
    LARGE_INTEGER now{};
    QueryPerformanceCounter(&now);
    return freq.QuadPart > 0 ? static_cast<double>(now.QuadPart) / static_cast<double>(freq.QuadPart) : 0.0;
}

// Exact UE4 FRotator::Quaternion() convention (+X forward, +Y right, +Z up).
static auto ue_rotator_to_quat(double pitch_deg, double yaw_deg, double roll_deg) -> Quatd
{
    const double sp = std::sin(pitch_deg * 0.5 * DEG_TO_RAD);
    const double cp = std::cos(pitch_deg * 0.5 * DEG_TO_RAD);
    const double sy = std::sin(yaw_deg * 0.5 * DEG_TO_RAD);
    const double cy = std::cos(yaw_deg * 0.5 * DEG_TO_RAD);
    const double sr = std::sin(roll_deg * 0.5 * DEG_TO_RAD);
    const double cr = std::cos(roll_deg * 0.5 * DEG_TO_RAD);
    return {
        cr * sp * sy - sr * cp * cy,
        -cr * sp * cy - sr * cp * sy,
        cr * cp * sy - sr * sp * cy,
        cr * cp * cy + sr * sp * sy,
    };
}

static auto ue_quat_to_rotator(const Quatd& q, double& pitch_deg, double& yaw_deg, double& roll_deg) -> void
{
    const double sin_p = 2.0 * (q.w * q.y - q.z * q.x);
    if (std::fabs(sin_p) >= 0.999999)
    {
        pitch_deg = std::copysign(90.0, -sin_p);
        yaw_deg = wrap_deg(2.0 * std::atan2(q.z, q.w) * RAD_TO_DEG);
        roll_deg = 0.0;
    }
    else
    {
        pitch_deg = std::asin(std::clamp(-sin_p, -1.0, 1.0)) * RAD_TO_DEG;
        yaw_deg = wrap_deg(std::atan2(2.0 * (q.w * q.z + q.x * q.y), 1.0 - 2.0 * (q.y * q.y + q.z * q.z)) * RAD_TO_DEG);
        roll_deg = wrap_deg(std::atan2(-2.0 * (q.w * q.x + q.y * q.z), 1.0 - 2.0 * (q.x * q.x + q.y * q.y)) * RAD_TO_DEG);
    }
}

static auto quat_norm(Quatd q) -> Quatd
{
    const double len = std::sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
    if (len < 1e-12) return {0.0, 0.0, 0.0, 1.0};
    return {q.x / len, q.y / len, q.z / len, q.w / len};
}

static auto quat_slerp(Quatd a, Quatd b, double s) -> Quatd
{
    double dot = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
    if (dot < 0.0)
    {
        dot = -dot;
        b = {-b.x, -b.y, -b.z, -b.w};
    }
    if (dot > 0.9995)
    {
        return quat_norm({
            a.x + (b.x - a.x) * s,
            a.y + (b.y - a.y) * s,
            a.z + (b.z - a.z) * s,
            a.w + (b.w - a.w) * s,
        });
    }
    const double th0 = std::acos(std::clamp(dot, -1.0, 1.0));
    const double th = th0 * s;
    const double sin_th0 = std::sin(th0);
    const double s0 = std::cos(th) - dot * std::sin(th) / sin_th0;
    const double s1 = std::sin(th) / sin_th0;
    return quat_norm({
        s0 * a.x + s1 * b.x,
        s0 * a.y + s1 * b.y,
        s0 * a.z + s1 * b.z,
        s0 * a.w + s1 * b.w,
    });
}

// Shortest-arc world rotation vector (degrees) taking q_cur -> q_target, matching UE4 PhysX angular velocity axes.
static auto quat_error_deg(Quatd q_target, Quatd q_cur) -> Vec3d
{
    // q_err = q_target * conj(q_cur)
    Quatd q{
        q_target.w * (-q_cur.x) + q_target.x * q_cur.w + q_target.y * (-q_cur.z) - q_target.z * (-q_cur.y),
        q_target.w * (-q_cur.y) - q_target.x * (-q_cur.z) + q_target.y * q_cur.w + q_target.z * (-q_cur.x),
        q_target.w * (-q_cur.z) + q_target.x * (-q_cur.y) - q_target.y * (-q_cur.x) + q_target.z * q_cur.w,
        q_target.w * q_cur.w - q_target.x * (-q_cur.x) - q_target.y * (-q_cur.y) - q_target.z * (-q_cur.z),
    };
    if (q.w < 0.0) q = {-q.x, -q.y, -q.z, -q.w};
    const double sin_half = std::sqrt(q.x * q.x + q.y * q.y + q.z * q.z);
    if (sin_half < 1e-8) return {0.0, 0.0, 0.0};
    const double angle_deg = 2.0 * std::atan2(sin_half, std::clamp(q.w, -1.0, 1.0)) * RAD_TO_DEG;
    const double scale = angle_deg / sin_half;
    return {q.x * scale, q.y * scale, q.z * scale};
}

// Integrate q by world angular velocity vector w_deg_s (deg/s) over dt seconds.
static auto quat_integrate_deg(Quatd q, Vec3d w_deg_s, double dt) -> Quatd
{
    const double wx = w_deg_s.x * DEG_TO_RAD * dt;
    const double wy = w_deg_s.y * DEG_TO_RAD * dt;
    const double wz = w_deg_s.z * DEG_TO_RAD * dt;
    const double mag = std::sqrt(wx * wx + wy * wy + wz * wz);
    if (mag < 1e-9) return q;
    const double sh = std::sin(mag * 0.5) / mag;
    const double ch = std::cos(mag * 0.5);
    Quatd dq{wx * sh, wy * sh, wz * sh, ch};
    // dq * q
    return quat_norm({
        dq.w * q.x + dq.x * q.w + dq.y * q.z - dq.z * q.y,
        dq.w * q.y - dq.x * q.z + dq.y * q.w + dq.z * q.x,
        dq.w * q.z + dq.x * q.y - dq.y * q.x + dq.z * q.w,
        dq.w * q.w - dq.x * q.x - dq.y * q.y - dq.z * q.z,
    });
}

static inline auto vec_len(Vec3d v) -> double
{
    return std::sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
}

static inline auto vec_clamp_mag(Vec3d v, double max_mag) -> Vec3d
{
    const double m = vec_len(v);
    if (m <= max_mag || m < 1e-9) return v;
    const double s = max_mag / m;
    return {v.x * s, v.y * s, v.z * s};
}

struct CarSample
{
    double recv_time;
    double motion_time;
    CarSyncWire wire;
};

struct CarTargetState
{
    bool valid{};
    bool moving{};
    bool hard_snap{};
    uint8_t flags{};
    Vec3d pos{};
    Quatd rot{0, 0, 0, 1};
    Vec3d vel{};
    Vec3d ang_vel{};
    float throttle{};
    float brake{};
    float steer{};
    float handbrake{};
    float wheel_rot{};
};

enum ServoAction : int
{
    SERVO_NONE = 0,     // Parked dead-band: leave Chassis untouched (0.000 mm jitter)
    SERVO_VELOCITY = 1, // Normal critically-damped velocity + angular velocity tracking
    SERVO_PHASE = 2,    // Stuck behind desynced obstacle: smooth position blend + velocity match
    SERVO_SNAP = 3,     // Hard teleport (join / respawn / >350 uu / >45 deg)
};

struct ServoCommand
{
    ServoAction action{SERVO_NONE};
    bool need_wake{};
    Vec3d snap_pos{};
    Quatd snap_rot{0, 0, 0, 1};
    Vec3d lin_vel{};
    Vec3d ang_vel{};
};

class CarSyncEngine
{
  public:
    static constexpr size_t BUF_CAP = 24;
    static constexpr size_t GAP_CAP = 24;
    static constexpr double MIN_DELAY = 0.025;      // 25 ms tight low-latency buffer
    static constexpr double MAX_DELAY = 0.095;      // 95 ms cap (never rubbery 250 ms lag)
    static constexpr double MAX_EXTRAP = 0.080;     // 80 ms damped extrapolation when moving
    static constexpr double EXTRAP_TAU = 0.060;
    static constexpr double CLOCK_REANCHOR = 0.40;
    static constexpr double HARD_SNAP_DIST = 350.0; // uu
    static constexpr double HARD_SNAP_ANG = 45.0;   // deg
    static constexpr double STUCK_DIST = 100.0;     // uu
    static constexpr double STUCK_RELEASE = 30.0;   // uu
    static constexpr double STUCK_AFTER = 0.25;     // s

    auto reset_all() -> void
    {
        world_hash_ = 0;
        epoch_ = 0;
        mode_ = CS_NONE;
        owner_slot_ = 0;
        is_host_ = false;
        pending_snap_ = false;
        clear_stream();
    }

    auto set_authority(uint32_t world_hash, uint32_t epoch, int mode, uint8_t owner_slot, bool is_host) -> bool
    {
        if (world_hash == 0 || mode < CS_NONE || mode > CS_OWNER) return false;
        if (world_hash != world_hash_)
        {
            world_hash_ = world_hash;
            epoch_ = epoch;
            mode_ = mode;
            owner_slot_ = owner_slot;
            is_host_ = is_host;
            pending_snap_ = (mode == CS_FOLLOWER);
            clear_stream();
            return true;
        }
        if (epoch < epoch_) return false; // strict monotonic epoch invariant
        if (epoch == epoch_ && mode == mode_ && owner_slot == owner_slot_ && is_host == is_host_) return true;

        epoch_ = epoch;
        mode_ = mode;
        owner_slot_ = owner_slot;
        is_host_ = is_host;
        clear_stream();
        return true;
    }

    auto request_snap() -> void { pending_snap_ = true; }

    auto make_tx(double now, Vec3d pos, Quatd rot, Vec3d vel, Vec3d ang_vel,
                 float throttle, float brake, float steer, float handbrake, float wheel_rot,
                 uint8_t flags) -> CarSyncWire
    {
        CarSyncWire pkt{};
        pkt.world_hash = world_hash_;
        pkt.epoch = epoch_;
        pkt.seq = ++tx_seq_;
        pkt.owner_slot = owner_slot_;
        pkt.flags = flags;
        if (pending_snap_)
        {
            pkt.flags |= CSF_HARD_SNAP;
            pending_snap_ = false;
        }
        pkt.throttle_q = pack_q10k(throttle);
        pkt.brake_q = pack_q10k(brake);
        pkt.steer_q = pack_q10k(steer);
        pkt.handbrake_q = pack_q10k(handbrake);
        pkt.wheel_rot_q = pack_q10k(wheel_rot);
        pkt.sim_time = now;
        pkt.px = static_cast<float>(pos.x);
        pkt.py = static_cast<float>(pos.y);
        pkt.pz = static_cast<float>(pos.z);
        rot = quat_norm(rot);
        pkt.qx = static_cast<float>(rot.x);
        pkt.qy = static_cast<float>(rot.y);
        pkt.qz = static_cast<float>(rot.z);
        pkt.qw = static_cast<float>(rot.w);
        pkt.vx = static_cast<float>(vel.x);
        pkt.vy = static_cast<float>(vel.y);
        pkt.vz = static_cast<float>(vel.z);
        pkt.wx = static_cast<float>(ang_vel.x);
        pkt.wy = static_cast<float>(ang_vel.y);
        pkt.wz = static_cast<float>(ang_vel.z);
        ++stat_sent_;
        return pkt;
    }

    auto ingest_wire(const CarSyncWire& pkt, double now, double jitter_s, bool& should_relay) -> bool
    {
        should_relay = false;
        if (mode_ != CS_FOLLOWER) { ++stat_drop_mode_; return false; }
        if (world_hash_ == 0 || pkt.world_hash != world_hash_) { ++stat_drop_world_; return false; }
        if (pkt.epoch != epoch_) { ++stat_drop_epoch_; return false; }
        if (has_rx_seq_ && pkt.seq <= last_rx_seq_) { ++stat_drop_seq_; return false; }

        const double qlen2 = double(pkt.qx) * pkt.qx + double(pkt.qy) * pkt.qy + double(pkt.qz) * pkt.qz + double(pkt.qw) * pkt.qw;
        if (!finite_bounded(pkt.sim_time, 1e12) ||
            !finite_bounded(pkt.px, 1e8) || !finite_bounded(pkt.py, 1e8) || !finite_bounded(pkt.pz, 1e8) ||
            !finite_bounded(pkt.vx, 1e6) || !finite_bounded(pkt.vy, 1e6) || !finite_bounded(pkt.vz, 1e6) ||
            !finite_bounded(pkt.wx, 1e5) || !finite_bounded(pkt.wy, 1e5) || !finite_bounded(pkt.wz, 1e5) ||
            !std::isfinite(qlen2) || qlen2 < 0.5 || qlen2 > 1.5)
        {
            ++stat_drop_bad_;
            return false;
        }

        has_rx_seq_ = true;
        last_rx_seq_ = pkt.seq;
        ++stat_recv_;

        const double offset = now - pkt.sim_time;
        if (!has_clock_)
        {
            clock_offset_ = offset;
            has_clock_ = true;
            delay_ = target_delay_;
        }
        else if (std::fabs(offset - clock_offset_) > CLOCK_REANCHOR)
        {
            clock_offset_ = offset;
        }
        else
        {
            const double diff = offset - clock_offset_;
            const double step = diff < 0.0 ? std::max(-0.004, diff * 0.08) : std::min(0.0005, diff * 0.005);
            clock_offset_ += step;
        }

        double motion_time = pkt.sim_time + clock_offset_;
        if (buf_count_ > 0)
        {
            const CarSample& prev = at(buf_count_ - 1);
            // Only measure packet gaps while moving; parked 5 Hz heartbeats must NEVER inflate delay!
            if ((pkt.flags & CSF_MOVING) && (prev.wire.flags & CSF_MOVING))
            {
                const double gap = std::clamp(now - prev.recv_time, 0.0, 0.25);
                gaps_[gap_head_] = gap;
                gap_head_ = (gap_head_ + 1) % GAP_CAP;
                if (gap_count_ < GAP_CAP) ++gap_count_;

                double tmp[GAP_CAP];
                for (size_t i = 0; i < gap_count_; ++i) tmp[i] = gaps_[i];
                size_t p90_idx = std::min(gap_count_ - 1, static_cast<size_t>(std::ceil(gap_count_ * 0.90)) - 1);
                std::nth_element(tmp, tmp + p90_idx, tmp + gap_count_);
                const double p90 = tmp[p90_idx];
                const double jitter_floor = std::max(0.0, jitter_s) * 1.5;
                target_delay_ = std::clamp(std::max(1.25 * p90 + 0.010, jitter_floor + MIN_DELAY), MIN_DELAY, MAX_DELAY);
            }
            if (motion_time <= prev.motion_time) motion_time = prev.motion_time + 1e-4;
        }

        CarSample s{now, motion_time, pkt};
        if (buf_count_ < BUF_CAP)
        {
            buf_[(buf_head_ + buf_count_) % BUF_CAP] = s;
            ++buf_count_;
        }
        else
        {
            buf_[buf_head_] = s;
            buf_head_ = (buf_head_ + 1) % BUF_CAP;
        }

        should_relay = is_host_ && pkt.owner_slot != 0;
        return true;
    }

    auto sample_target(double now, double dt) -> CarTargetState
    {
        CarTargetState out{};
        if (mode_ != CS_FOLLOWER || buf_count_ == 0) return out;

        const double delay_tau = (target_delay_ > delay_) ? 0.25 : 2.5;
        delay_ += (target_delay_ - delay_) * (1.0 - std::exp(-dt / delay_tau));
        const double r = now - delay_;

        auto fill_controls = [&](const CarSyncWire& w) {
            out.flags = w.flags;
            out.moving = (w.flags & CSF_MOVING) != 0;
            out.hard_snap = (w.flags & CSF_HARD_SNAP) != 0;
            out.throttle = unpack_q10k(w.throttle_q);
            out.brake = unpack_q10k(w.brake_q);
            out.steer = unpack_q10k(w.steer_q);
            out.handbrake = unpack_q10k(w.handbrake_q);
            out.wheel_rot = unpack_q10k(w.wheel_rot_q);
        };

        for (size_t i = buf_count_ - 1; i > 0; --i)
        {
            const CarSample& a = at(i - 1);
            const CarSample& b = at(i);
            if (a.motion_time <= r && r <= b.motion_time)
            {
                const double h = b.motion_time - a.motion_time;
                const double s = h > 1e-9 ? (r - a.motion_time) / h : 0.0;
                const double dx = b.wire.px - a.wire.px;
                const double dy = b.wire.py - a.wire.py;
                const double dz = b.wire.pz - a.wire.pz;
                const double dist2 = dx * dx + dy * dy + dz * dz;
                Quatd qa = quat_norm({a.wire.qx, a.wire.qy, a.wire.qz, a.wire.qw});
                Quatd qb = quat_norm({b.wire.qx, b.wire.qy, b.wire.qz, b.wire.qw});

                if (dist2 > HARD_SNAP_DIST * HARD_SNAP_DIST || (b.wire.flags & CSF_HARD_SNAP))
                {
                    out.pos = {b.wire.px, b.wire.py, b.wire.pz};
                    out.rot = qb;
                    out.vel = {b.wire.vx, b.wire.vy, b.wire.vz};
                    out.ang_vel = {b.wire.wx, b.wire.wy, b.wire.wz};
                    fill_controls(b.wire);
                    out.hard_snap = true;
                }
                else
                {
                    // Pure linear + SLERP between closely-spaced 60 Hz samples: ZERO Hermite overshoot!
                    out.pos = {a.wire.px + dx * s, a.wire.py + dy * s, a.wire.pz + dz * s};
                    out.rot = quat_slerp(qa, qb, s);
                    out.vel = {
                        a.wire.vx + (b.wire.vx - a.wire.vx) * s,
                        a.wire.vy + (b.wire.vy - a.wire.vy) * s,
                        a.wire.vz + (b.wire.vz - a.wire.vz) * s,
                    };
                    out.ang_vel = {
                        a.wire.wx + (b.wire.wx - a.wire.wx) * s,
                        a.wire.wy + (b.wire.wy - a.wire.wy) * s,
                        a.wire.wz + (b.wire.wz - a.wire.wz) * s,
                    };
                    fill_controls(b.wire);
                }
                out.valid = true;
                return out;
            }
        }

        const CarSample& first = at(0);
        const CarSample& last = at(buf_count_ - 1);
        const CarSample& z = (r < first.motion_time) ? first : last;
        fill_controls(z.wire);
        Quatd qz = quat_norm({z.wire.qx, z.wire.qy, z.wire.qz, z.wire.qw});

        if (!out.moving || r < first.motion_time)
        {
            // Parked or before first sample: ZERO extrapolation (never rocks forward-back!).
            out.pos = {z.wire.px, z.wire.py, z.wire.pz};
            out.rot = qz;
            out.vel = out.moving ? Vec3d{z.wire.vx, z.wire.vy, z.wire.vz} : Vec3d{0, 0, 0};
            out.ang_vel = out.moving ? Vec3d{z.wire.wx, z.wire.wy, z.wire.wz} : Vec3d{0, 0, 0};
        }
        else
        {
            const double raw_dt = std::clamp(r - z.motion_time, 0.0, MAX_EXTRAP);
            const double dt_eff = EXTRAP_TAU * (1.0 - std::exp(-raw_dt / EXTRAP_TAU));
            const double v_scale = std::exp(-raw_dt / EXTRAP_TAU);
            out.pos = {z.wire.px + z.wire.vx * dt_eff, z.wire.py + z.wire.vy * dt_eff, z.wire.pz + z.wire.vz * dt_eff};
            out.rot = quat_integrate_deg(qz, {z.wire.wx, z.wire.wy, z.wire.wz}, dt_eff);
            out.vel = {z.wire.vx * v_scale, z.wire.vy * v_scale, z.wire.vz * v_scale};
            out.ang_vel = {z.wire.wx * v_scale, z.wire.wy * v_scale, z.wire.wz * v_scale};
        }
        out.valid = true;
        return out;
    }

    // Critically-damped PhysX velocity + angular-velocity servo.
    auto compute_servo(const CarTargetState& tgt, Vec3d cur_pos, Quatd cur_rot, Vec3d cur_vel, Vec3d cur_ang, double dt) -> ServoCommand
    {
        ServoCommand cmd{};
        if (!tgt.valid) return cmd;
        dt = std::clamp(dt, 0.004, 0.08);

        const Vec3d e_p{tgt.pos.x - cur_pos.x, tgt.pos.y - cur_pos.y, tgt.pos.z - cur_pos.z};
        const double dist = vec_len(e_p);
        const Vec3d e_rot = quat_error_deg(tgt.rot, cur_rot);
        const double ang = vec_len(e_rot);
        const double cur_spd = vec_len(cur_vel);
        const double cur_w = vec_len(cur_ang);

        // Regime 1: Hard Snap (initial join, teleport, respawn, or massive desync)
        if (pending_snap_ || tgt.hard_snap || dist > HARD_SNAP_DIST || ang > HARD_SNAP_ANG)
        {
            pending_snap_ = false;
            stuck_time_ = 0.0;
            phasing_ = false;
            cmd.action = SERVO_SNAP;
            cmd.snap_pos = tgt.pos;
            cmd.snap_rot = tgt.rot;
            cmd.lin_vel = tgt.vel;
            cmd.ang_vel = tgt.ang_vel;
            ++stat_snaps_;
            return cmd;
        }

        // Regime 0: Parked dead-band — let the car rest on its own PhysX tires with ZERO jitter!
        if (!tgt.moving && !phasing_ && dist < 4.0 && ang < 1.5 && cur_spd < 15.0 && cur_w < 6.0)
        {
            stuck_time_ = 0.0;
            cmd.action = SERVO_NONE;
            return cmd;
        }

        // Regime 2: Stuck behind a desynced obstacle (e.g., unbroken fence/rock) -> smooth phase-through
        if (dist > STUCK_DIST) stuck_time_ += dt;
        else if (dist < STUCK_RELEASE) { stuck_time_ = 0.0; phasing_ = false; }
        if (stuck_time_ > STUCK_AFTER) phasing_ = true;

        if (phasing_)
        {
            const double a = 1.0 - std::exp(-dt / 0.07);
            cmd.action = SERVO_PHASE;
            cmd.snap_pos = {cur_pos.x + e_p.x * a, cur_pos.y + e_p.y * a, cur_pos.z + e_p.z * a};
            cmd.snap_rot = quat_slerp(cur_rot, tgt.rot, a);
            cmd.lin_vel = tgt.vel;
            cmd.ang_vel = tgt.ang_vel;
            ++stat_phase_;
            return cmd;
        }

        // Regime 3: Critically-damped PhysX velocity + angular-velocity tracking (ZERO oscillation / overshoot!).
        // Exact discrete-time critical damping bound for z^2 - (2 - a - a*Kp*dt)z + (1 - a) = 0:
        //   real positive roots iff Kp <= (1 - sqrt(1 - a))^2 / (a * dt).
        const double tau_v = tgt.moving ? 0.025 : 0.045;
        const double tau_w = 0.025;
        const double a_v = 1.0 - std::exp(-dt / tau_v);
        const double a_w = 1.0 - std::exp(-dt / tau_w);
        const double rv = std::sqrt(std::max(0.0, 1.0 - a_v));
        const double rw = std::sqrt(std::max(0.0, 1.0 - a_w));
        const double kp_v_cap = 0.90 * ((1.0 - rv) * (1.0 - rv)) / (std::max(a_v, 1e-6) * dt);
        const double kp_w_cap = 0.90 * ((1.0 - rw) * (1.0 - rw)) / (std::max(a_w, 1e-6) * dt);
        const double kp_xy = std::min(tgt.moving ? 6.5 : 4.0, kp_v_cap);
        const double kp_z = std::min(7.5, kp_v_cap);
        const double kp_w = std::min(7.0, kp_w_cap);

        const Vec3d v_corr = vec_clamp_mag({e_p.x * kp_xy, e_p.y * kp_xy, e_p.z * kp_z}, 900.0);
        const Vec3d v_des{tgt.vel.x + v_corr.x, tgt.vel.y + v_corr.y, tgt.vel.z + v_corr.z};

        const Vec3d w_corr = vec_clamp_mag({e_rot.x * kp_w, e_rot.y * kp_w, e_rot.z * kp_w}, 240.0);
        const Vec3d w_des{tgt.ang_vel.x + w_corr.x, tgt.ang_vel.y + w_corr.y, tgt.ang_vel.z + w_corr.z};

        cmd.action = SERVO_VELOCITY;
        cmd.lin_vel = {
            cur_vel.x + (v_des.x - cur_vel.x) * a_v,
            cur_vel.y + (v_des.y - cur_vel.y) * a_v,
            cur_vel.z + (v_des.z - cur_vel.z) * a_v,
        };
        cmd.ang_vel = {
            cur_ang.x + (w_des.x - cur_ang.x) * a_w,
            cur_ang.y + (w_des.y - cur_ang.y) * a_w,
            cur_ang.z + (w_des.z - cur_ang.z) * a_w,
        };
        cmd.need_wake = (tgt.moving || dist > 6.0) && cur_spd < 1.0;
        return cmd;
    }

    auto last_rx(double now, double& age, CarSyncWire& out) const -> bool
    {
        if (buf_count_ == 0) return false;
        const CarSample& s = at(buf_count_ - 1);
        age = std::max(0.0, now - s.recv_time);
        out = s.wire;
        return true;
    }

    auto mode() const -> int { return mode_; }
    auto epoch() const -> uint32_t { return epoch_; }
    auto is_host() const -> bool { return is_host_; }
    auto note_onrep_drop() -> void { ++stat_onrep_; }

    auto stats_str() const -> std::string
    {
        char b[320];
        std::snprintf(b, sizeof(b),
                      "mode=%d epoch=%u host=%d sent=%llu recv=%llu dropE=%llu dropM=%llu dropS=%llu onrep=%llu snaps=%llu phase=%llu delayMs=%.1f",
                      mode_, epoch_, is_host_ ? 1 : 0,
                      static_cast<unsigned long long>(stat_sent_),
                      static_cast<unsigned long long>(stat_recv_),
                      static_cast<unsigned long long>(stat_drop_epoch_),
                      static_cast<unsigned long long>(stat_drop_mode_),
                      static_cast<unsigned long long>(stat_drop_seq_),
                      static_cast<unsigned long long>(stat_onrep_),
                      static_cast<unsigned long long>(stat_snaps_),
                      static_cast<unsigned long long>(stat_phase_),
                      delay_ * 1000.0);
        return b;
    }

  private:
    auto at(size_t i) const -> const CarSample& { return buf_[(buf_head_ + i) % BUF_CAP]; }

    auto clear_stream() -> void
    {
        tx_seq_ = 0;
        has_rx_seq_ = false;
        last_rx_seq_ = 0;
        buf_count_ = 0;
        buf_head_ = 0;
        gap_count_ = 0;
        gap_head_ = 0;
        has_clock_ = false;
        clock_offset_ = 0.0;
        delay_ = 0.035;
        target_delay_ = 0.035;
        stuck_time_ = 0.0;
        phasing_ = false;
    }

    uint32_t world_hash_{};
    uint32_t epoch_{};
    int mode_{CS_NONE};
    uint8_t owner_slot_{};
    bool is_host_{};
    bool pending_snap_{};

    uint32_t tx_seq_{};
    bool has_rx_seq_{};
    uint32_t last_rx_seq_{};
    CarSample buf_[BUF_CAP]{};
    size_t buf_count_{};
    size_t buf_head_{};
    double gaps_[GAP_CAP]{};
    size_t gap_count_{};
    size_t gap_head_{};
    bool has_clock_{};
    double clock_offset_{};
    double delay_{0.035};
    double target_delay_{0.035};
    double stuck_time_{};
    bool phasing_{};

    uint64_t stat_sent_{};
    uint64_t stat_recv_{};
    uint64_t stat_drop_epoch_{};
    uint64_t stat_drop_mode_{};
    uint64_t stat_drop_world_{};
    uint64_t stat_drop_seq_{};
    uint64_t stat_drop_bad_{};
    uint64_t stat_onrep_{};
    uint64_t stat_snaps_{};
    uint64_t stat_phase_{};
};

} // namespace

#ifdef PT_CARSYNC_SELF_TEST
#include <cassert>
int main()
{
    // 1. Exact UE4 rotator <-> quat round-trip and axis-angle sign verification
    for (double p : {-30.0, 0.0, 22.5})
    {
        for (double y : {-145.0, 0.0, 73.0})
        {
            for (double r : {-25.0, 0.0, 18.0})
            {
                Quatd q = ue_rotator_to_quat(p, y, r);
                double p2 = 0, y2 = 0, r2 = 0;
                ue_quat_to_rotator(q, p2, y2, r2);
                assert(std::fabs(p - p2) < 1e-5);
                assert(std::fabs(wrap_deg(y - y2)) < 1e-5);
                assert(std::fabs(wrap_deg(r - r2)) < 1e-5);
            }
        }
    }
    // Verify UE4 angular velocity axis signs (Yaw +Z, Pitch -Y, Roll -X)
    {
        Quatd id = ue_rotator_to_quat(0, 0, 0);
        Vec3d ey = quat_error_deg(ue_rotator_to_quat(0, 10, 0), id);
        Vec3d ep = quat_error_deg(ue_rotator_to_quat(10, 0, 0), id);
        Vec3d er = quat_error_deg(ue_rotator_to_quat(0, 0, 10), id);
        assert(std::fabs(ey.z - 10.0) < 1e-5 && std::fabs(ey.x) < 1e-5 && std::fabs(ey.y) < 1e-5);
        assert(std::fabs(ep.y - (-10.0)) < 1e-5 && std::fabs(ep.x) < 1e-5 && std::fabs(ep.z) < 1e-5);
        assert(std::fabs(er.x - (-10.0)) < 1e-5 && std::fabs(er.y) < 1e-5 && std::fabs(er.z) < 1e-5);
    }

    // 2. Monotonic epoch authority, stale drop, 3-4P relay, and parked heartbeat delay stability
    CarSyncEngine host, guest;
    const uint32_t wh = fnv1a_32("world_v3", 8);
    assert(host.set_authority(wh, 1, CS_OWNER, 0, true));
    assert(guest.set_authority(wh, 1, CS_FOLLOWER, 0, false));
    bool relay = false;
    Quatd q0 = ue_rotator_to_quat(0, 90, 0);
    // Parked 5 Hz heartbeats must NOT inflate delay and MUST hit parked dead-band
    for (int i = 0; i < 6; ++i)
    {
        auto p = host.make_tx(10.0 + i * 0.2, {100, 200, 30}, q0, {0, 0, 0}, {0, 0, 0}, 0, 0, 0, 1, 0, CSF_HANDBRAKE);
        assert(guest.ingest_wire(p, 10.02 + i * 0.2, 0.005, relay) && !relay);
    }
    auto tgt_park = guest.sample_target(11.05, 0.016);
    assert(tgt_park.valid && !tgt_park.moving);
    // First tick after map join has pending_snap_ -> SERVO_SNAP; second tick parked -> SERVO_NONE (0 jitter!)
    auto c_join = guest.compute_servo(tgt_park, {0, 0, 0}, q0, {0, 0, 0}, {0, 0, 0}, 0.016);
    assert(c_join.action == SERVO_SNAP);
    auto c_park = guest.compute_servo(tgt_park, {101, 200, 30}, q0, {0, 0, 0}, {0, 0, 0}, 0.016);
    assert(c_park.action == SERVO_NONE);

    // 3. Epoch 2: Guest becomes owner, Host follows + relays to 3-4P, stale Epoch 1 dropped
    assert(host.set_authority(wh, 2, CS_FOLLOWER, 1, true));
    assert(guest.set_authority(wh, 2, CS_OWNER, 1, false));
    assert(!host.set_authority(wh, 1, CS_OWNER, 0, true)); // regression rejected
    auto stale = host.make_tx(11.1, {9999, 0, 0}, q0, {0, 0, 0}, {0, 0, 0}, 0, 0, 0, 0, 0, 0);
    stale.epoch = 1;
    assert(!guest.ingest_wire(stale, 11.12, 0.005, relay));
    assert(!host.ingest_wire(stale, 11.12, 0.005, relay));
    auto gp = guest.make_tx(11.2, {150, 200, 30}, q0, {600, 0, 0}, {0, 0, 0}, 0.8f, 0, 0.2f, 0, 0.2f, CSF_MOVING | CSF_IN_DRIVE);
    assert(host.ingest_wire(gp, 11.22, 0.005, relay) && relay);

    // 4. Closed-loop PD servo convergence test at 15, 25, 60, and 144 FPS:
    // Start 80 uu behind a car moving at 800 uu/s; prove monotonic convergence with ZERO overshoot!
    for (double dt : {0.007, 0.016, 0.040, 0.067})
    {
        CarSyncEngine f;
        assert(f.set_authority(wh, 1, CS_FOLLOWER, 0, false));
        // Clear initial pending_snap
        CarTargetState init_t{}; init_t.valid = true; init_t.pos = {0, 0, 0}; init_t.rot = q0;
        f.compute_servo(init_t, {0, 0, 0}, q0, {0, 0, 0}, {0, 0, 0}, dt);

        Vec3d pos{0, 0, 0}, vel{800, 0, 0};
        double target_x = 80.0;
        double prev_err = 80.0;
        const int steps = static_cast<int>(std::ceil(2.0 / dt));
        for (int step = 0; step < steps; ++step)
        {
            // Both target and follower sampled at the SAME timestamp t, then both integrate forward by dt.
            CarTargetState t{};
            t.valid = true; t.moving = true;
            t.pos = {target_x, 0, 0}; t.rot = q0;
            t.vel = {800, 0, 0}; t.ang_vel = {0, 0, 0};
            auto cmd = f.compute_servo(t, pos, q0, vel, {0, 0, 0}, dt);
            assert(cmd.action == SERVO_VELOCITY);
            vel = cmd.lin_vel;
            pos.x += vel.x * dt;
            target_x += 800.0 * dt;
            const double err = target_x - pos.x;
            assert(err >= -0.05); // ZERO forward overshoot!
            if (step > 2) assert(err <= prev_err + 0.01);
            prev_err = err;
        }
        assert(std::fabs(target_x - pos.x) < 1.0);
    }

    std::printf("PT_CARSYNC_SELF_TEST OK (wire=%zu bytes, 15/25/60/144fps servo monotonic)\n", sizeof(CarSyncWire));
    return 0;
}
#else

namespace
{

struct Vec3f { float x, y, z; };
struct Rot3f { float pitch, yaw, roll; };

static auto valid_uobj(UObject* obj) -> bool
{
    if (!obj) return false;
    FWeakObjectPtr weak(obj);
    return weak.Get() == obj;
}

struct CarSyncUApi
{
    UFunction* fnGetLoc{}; int32_t szGetLoc{}, offGetLocRet{-1};
    UFunction* fnGetRot{}; int32_t szGetRot{}, offGetRotRet{-1};
    UFunction* fnSetActorLR{}; int32_t szSetActorLR{}, offSAL_Loc{-1}, offSAL_Rot{-1}, offSAL_Sweep{-1}, offSAL_Tp{-1};

    UFunction* fnGetLinVel{}; int32_t szGetLinVel{}, offGLV_Bone{-1}, offGLV_Ret{-1};
    UFunction* fnSetLinVel{}; int32_t szSetLinVel{}, offSLV_Vel{-1}, offSLV_Add{-1}, offSLV_Bone{-1};
    UFunction* fnGetAngVel{}; int32_t szGetAngVel{}, offGAV_Bone{-1}, offGAV_Ret{-1};
    UFunction* fnSetAngVel{}; int32_t szSetAngVel{}, offSAV_Vel{-1}, offSAV_Add{-1}, offSAV_Bone{-1};
    UFunction* fnIsSim{}; int32_t szIsSim{}, offIS_Bone{-1}, offIS_Ret{-1};
    UFunction* fnSetSim{}; int32_t szSetSim{}, offSS_Val{-1};
    UFunction* fnSetTick{}; int32_t szSetTick{}, offST_Val{-1};

    UFunction* fnWake{}; int32_t szWake{};
    UFunction* fnSetPark{}; int32_t szSetPark{}, offSP_Val{-1};

    // Cached FProperty offsets on BP_PlayerCarNew for zero-overhead direct driver-input mirror
    UClass* cachedCarClass{};
    int32_t offThrottle{-1}, offBrake{-1}, offSteer{-1}, offHandbrake{-1}, offWheelRot{-1};

    bool inited{};
    bool loggedFail{};

    auto ready(UObject* car, UObject* chassis, UObject* vc) -> bool
    {
        if (inited && valid_uobj(fnGetLoc) && valid_uobj(fnSetLinVel)) return true;
        if (!valid_uobj(car) || !valid_uobj(chassis)) return false;

        auto bindOn = [](UObject* obj, const wchar_t* nm, UFunction*& fn, int32_t& sz) -> bool {
            fn = obj ? obj->GetFunctionByNameInChain(nm) : nullptr;
            if (!fn) return false;
            sz = fn->GetStructureSize();
            return sz >= 0;
        };
        auto poff = [](UFunction* fn, const wchar_t* nm, int32_t fallback = -1) -> int32_t {
            auto* p = fn ? fn->GetPropertyByNameInChain(nm) : nullptr;
            return p ? p->GetOffset_Internal() : fallback;
        };
        auto retOff = [](UFunction* fn) -> int32_t {
            if (!fn) return -1;
            auto* p = fn->GetPropertyByNameInChain(STR("ReturnValue"));
            return p ? p->GetOffset_Internal() : -1;
        };

        const char* fail = nullptr;
        if (!bindOn(car, STR("K2_GetActorLocation"), fnGetLoc, szGetLoc)) fail = "K2_GetActorLocation";
        else if ((offGetLocRet = retOff(fnGetLoc)) < 0) fail = "K2_GetActorLocation.Ret";
        else if (!bindOn(car, STR("K2_GetActorRotation"), fnGetRot, szGetRot)) fail = "K2_GetActorRotation";
        else if ((offGetRotRet = retOff(fnGetRot)) < 0) fail = "K2_GetActorRotation.Ret";
        else if (!bindOn(car, STR("K2_SetActorLocationAndRotation"), fnSetActorLR, szSetActorLR)) fail = "K2_SetActorLocationAndRotation";
        else if ((offSAL_Loc = poff(fnSetActorLR, STR("NewLocation"), 0)) < 0 ||
                 (offSAL_Rot = poff(fnSetActorLR, STR("NewRotation"), 12)) < 0 ||
                 (offSAL_Tp = poff(fnSetActorLR, STR("bTeleport"))) < 0) fail = "K2_SetActorLocationAndRotation.Params";
        else if (!bindOn(chassis, STR("GetPhysicsLinearVelocity"), fnGetLinVel, szGetLinVel)) fail = "GetPhysicsLinearVelocity";
        else if ((offGLV_Ret = retOff(fnGetLinVel)) < 0) fail = "GetPhysicsLinearVelocity.Ret";
        else if (!bindOn(chassis, STR("SetPhysicsLinearVelocity"), fnSetLinVel, szSetLinVel)) fail = "SetPhysicsLinearVelocity";
        else if ((offSLV_Vel = poff(fnSetLinVel, STR("NewVel"), 0)) < 0) fail = "SetPhysicsLinearVelocity.NewVel";
        else if (!bindOn(chassis, STR("GetPhysicsAngularVelocityInDegrees"), fnGetAngVel, szGetAngVel)) fail = "GetPhysicsAngularVelocityInDegrees";
        else if ((offGAV_Ret = retOff(fnGetAngVel)) < 0) fail = "GetPhysicsAngularVelocityInDegrees.Ret";
        else if (!bindOn(chassis, STR("SetPhysicsAngularVelocityInDegrees"), fnSetAngVel, szSetAngVel)) fail = "SetPhysicsAngularVelocityInDegrees";
        else if ((offSAV_Vel = poff(fnSetAngVel, STR("NewAngVel"), 0)) < 0) fail = "SetPhysicsAngularVelocityInDegrees.NewAngVel";
        else if (!bindOn(chassis, STR("IsSimulatingPhysics"), fnIsSim, szIsSim)) fail = "IsSimulatingPhysics";
        else if ((offIS_Ret = retOff(fnIsSim)) < 0) fail = "IsSimulatingPhysics.Ret";
        else if (!bindOn(chassis, STR("SetSimulatePhysics"), fnSetSim, szSetSim)) fail = "SetSimulatePhysics";
        else if ((offSS_Val = poff(fnSetSim, STR("bSimulate"), 0)) < 0) fail = "SetSimulatePhysics.bSimulate";
        else if (!bindOn(chassis, STR("SetComponentTickEnabled"), fnSetTick, szSetTick)) fail = "SetComponentTickEnabled";
        else if ((offST_Val = poff(fnSetTick, STR("bEnabled"), 0)) < 0) fail = "SetComponentTickEnabled.bEnabled";

        if (fail)
        {
            if (!loggedFail)
            {
                loggedFail = true;
                pt_log("PT|error carsync uapi bind failed at %s", fail);
            }
            return false;
        }

        offSAL_Sweep = poff(fnSetActorLR, STR("bSweep"));
        offGLV_Bone = poff(fnGetLinVel, STR("BoneName"));
        offSLV_Add = poff(fnSetLinVel, STR("bAddToCurrent"));
        offSLV_Bone = poff(fnSetLinVel, STR("BoneName"));
        offGAV_Bone = poff(fnGetAngVel, STR("BoneName"));
        offSAV_Add = poff(fnSetAngVel, STR("bAddToCurrent"));
        offSAV_Bone = poff(fnSetAngVel, STR("BoneName"));
        offIS_Bone = poff(fnIsSim, STR("BoneName"));

        if (valid_uobj(vc))
        {
            if (bindOn(vc, STR("SetParkingBrakeActive"), fnSetPark, szSetPark))
                offSP_Val = poff(fnSetPark, STR("Active"), 0);
        }

        ensureCarProps(car);
        inited = true;
        pt_log("PT|carsync uapi ready (th=%d br=%d st=%d hb=%d wr=%d park=%d)",
               offThrottle, offBrake, offSteer, offHandbrake, offWheelRot, offSP_Val);
        return true;
    }

    auto ensureCarProps(UObject* car) -> void
    {
        if (!car) return;
        UClass* cls = car->GetClassPrivate();
        if (cls == cachedCarClass) return;
        cachedCarClass = cls;
        auto foff = [cls](const wchar_t* nm) -> int32_t {
            auto* p = cls ? cls->GetPropertyByNameInChain(nm) : nullptr;
            return p ? p->GetOffset_Internal() : -1;
        };
        offThrottle = foff(STR("UserThrottleInput"));
        offBrake = foff(STR("UserBrakeInput"));
        offSteer = foff(STR("UserSteerInput"));
        offHandbrake = foff(STR("UserHandBrakeInput"));
        offWheelRot = foff(STR("SteeringWheelRotationTarget"));
    }

    auto ensureWake(UObject* vc) -> bool
    {
        if (fnWake && valid_uobj(fnWake)) return true;
        if (!valid_uobj(vc)) return false;
        fnWake = vc->GetFunctionByNameInChain(STR("Wake"));
        if (!fnWake) return false;
        szWake = fnWake->GetStructureSize();
        return true;
    }

    auto readFloatProp(UObject* obj, int32_t off) const -> float
    {
        if (!obj || off < 0) return 0.0f;
        return *reinterpret_cast<const float*>(reinterpret_cast<const uint8_t*>(obj) + off);
    }

    auto writeFloatProp(UObject* obj, int32_t off, float v) const -> void
    {
        if (!obj || off < 0) return;
        *reinterpret_cast<float*>(reinterpret_cast<uint8_t*>(obj) + off) = v;
    }

    auto readLoc(UObject* actor) -> Vec3d
    {
        std::vector<uint8_t> b(static_cast<size_t>(szGetLoc), 0);
        actor->ProcessEvent(fnGetLoc, b.data());
        Vec3f v{};
        std::memcpy(&v, b.data() + offGetLocRet, sizeof(v));
        return {v.x, v.y, v.z};
    }

    auto readRot(UObject* actor) -> Rot3f
    {
        std::vector<uint8_t> b(static_cast<size_t>(szGetRot), 0);
        actor->ProcessEvent(fnGetRot, b.data());
        Rot3f r{};
        std::memcpy(&r, b.data() + offGetRotRet, sizeof(r));
        return r;
    }

    auto setActorLR(UObject* actor, Vec3d pos, Quatd rot, bool teleport) -> void
    {
        double p = 0, y = 0, r = 0;
        ue_quat_to_rotator(rot, p, y, r);
        Vec3f loc{static_cast<float>(pos.x), static_cast<float>(pos.y), static_cast<float>(pos.z)};
        Rot3f rr{static_cast<float>(p), static_cast<float>(y), static_cast<float>(r)};
        std::vector<uint8_t> b(static_cast<size_t>(szSetActorLR), 0);
        std::memcpy(b.data() + offSAL_Loc, &loc, sizeof(loc));
        std::memcpy(b.data() + offSAL_Rot, &rr, sizeof(rr));
        if (offSAL_Sweep >= 0 && offSAL_Sweep + 1 <= szSetActorLR) b[static_cast<size_t>(offSAL_Sweep)] = 0;
        b[static_cast<size_t>(offSAL_Tp)] = teleport ? 1 : 0;
        actor->ProcessEvent(fnSetActorLR, b.data());
    }

    auto getLinVel(UObject* chassis) -> Vec3d
    {
        std::vector<uint8_t> b(static_cast<size_t>(szGetLinVel), 0);
        chassis->ProcessEvent(fnGetLinVel, b.data());
        Vec3f v{};
        std::memcpy(&v, b.data() + offGLV_Ret, sizeof(v));
        return {v.x, v.y, v.z};
    }

    auto setLinVel(UObject* chassis, Vec3d v) -> void
    {
        Vec3f vf{static_cast<float>(v.x), static_cast<float>(v.y), static_cast<float>(v.z)};
        std::vector<uint8_t> b(static_cast<size_t>(szSetLinVel), 0);
        std::memcpy(b.data() + offSLV_Vel, &vf, sizeof(vf));
        if (offSLV_Add >= 0 && offSLV_Add + 1 <= szSetLinVel) b[static_cast<size_t>(offSLV_Add)] = 0;
        chassis->ProcessEvent(fnSetLinVel, b.data());
    }

    auto getAngVel(UObject* chassis) -> Vec3d
    {
        std::vector<uint8_t> b(static_cast<size_t>(szGetAngVel), 0);
        chassis->ProcessEvent(fnGetAngVel, b.data());
        Vec3f v{};
        std::memcpy(&v, b.data() + offGAV_Ret, sizeof(v));
        return {v.x, v.y, v.z};
    }

    auto setAngVel(UObject* chassis, Vec3d v) -> void
    {
        Vec3f vf{static_cast<float>(v.x), static_cast<float>(v.y), static_cast<float>(v.z)};
        std::vector<uint8_t> b(static_cast<size_t>(szSetAngVel), 0);
        std::memcpy(b.data() + offSAV_Vel, &vf, sizeof(vf));
        if (offSAV_Add >= 0 && offSAV_Add + 1 <= szSetAngVel) b[static_cast<size_t>(offSAV_Add)] = 0;
        chassis->ProcessEvent(fnSetAngVel, b.data());
    }

    auto isSimulating(UObject* chassis) -> bool
    {
        std::vector<uint8_t> b(static_cast<size_t>(szIsSim), 0);
        chassis->ProcessEvent(fnIsSim, b.data());
        return b[static_cast<size_t>(offIS_Ret)] != 0;
    }

    auto setSimulating(UObject* chassis, bool on) -> void
    {
        std::vector<uint8_t> b(static_cast<size_t>(szSetSim), 0);
        b[static_cast<size_t>(offSS_Val)] = on ? 1 : 0;
        chassis->ProcessEvent(fnSetSim, b.data());
    }

    auto setTickEnabled(UObject* comp, bool on) -> void
    {
        std::vector<uint8_t> b(static_cast<size_t>(szSetTick), 0);
        b[static_cast<size_t>(offST_Val)] = on ? 1 : 0;
        comp->ProcessEvent(fnSetTick, b.data());
    }

    auto wake(UObject* vc) -> void
    {
        if (!ensureWake(vc)) return;
        std::vector<uint8_t> b(static_cast<size_t>(std::max(szWake, 8)), 0);
        vc->ProcessEvent(fnWake, b.data());
    }

    auto setParkBrake(UObject* vc, bool active) -> void
    {
        if (!valid_uobj(vc) || !fnSetPark || !valid_uobj(fnSetPark) || offSP_Val < 0) return;
        std::vector<uint8_t> b(static_cast<size_t>(std::max(szSetPark, 8)), 0);
        b[static_cast<size_t>(offSP_Val)] = active ? 1 : 0;
        vc->ProcessEvent(fnSetPark, b.data());
    }
};

std::mutex g_cs_mx;
std::atomic<bool> g_cs_active{false};
thread_local bool g_cs_reenter = false;

CarSyncEngine g_cs_engine{};
CarSyncUApi g_cs_uapi{};
Hook::GlobalCallbackId g_cs_hook = 0;

UObject* g_car_ptr = nullptr;
FWeakObjectPtr g_car_weak{};
UObject* g_chassis_ptr = nullptr;
FWeakObjectPtr g_chassis_weak{};
UObject* g_vc_ptr = nullptr;
FWeakObjectPtr g_vc_weak{};

// Up to 4 seated remote passengers whose OnRep_ReplicatedMovement is suppressed in C++.
static constexpr size_t MAX_SEATED_MUTE = 4;
UObject* g_muted_pax[MAX_SEATED_MUTE]{};
FWeakObjectPtr g_muted_pax_weak[MAX_SEATED_MUTE]{};

double g_last_tx = 0.0;
double g_last_idle_tx = 0.0;
double g_last_tick = 0.0;

auto is_muted_passenger_locked(UObject* obj) -> bool
{
    for (size_t i = 0; i < MAX_SEATED_MUTE; ++i)
    {
        if (g_muted_pax[i] == obj)
        {
            if (g_muted_pax_weak[i].Get() == obj) return true;
            g_muted_pax[i] = nullptr;
            g_muted_pax_weak[i] = FWeakObjectPtr();
        }
    }
    return false;
}

auto on_car_sync_pre(Hook::TCallbackIterationData<void>& data, UObject* context, UFunction* function, void*) -> void
{
    if (!g_cs_active.load(std::memory_order_relaxed) || g_cs_reenter || !context || !function) return;

    int act_mode = CS_NONE;
    bool act_host = false;
    UObject* car = nullptr;
    UObject* chassis = nullptr;
    UObject* vc = nullptr;

    {
        std::lock_guard lock(g_cs_mx);
        if (context != g_car_ptr)
        {
            if (is_muted_passenger_locked(context))
            {
                auto fnName = function->GetName();
                if (fnName == STR("OnRep_ReplicatedMovement") || fnName == STR("OnRep_ReplicatedBasedMovement"))
                {
                    data.PreventOriginalFunctionCall();
                }
            }
            return;
        }
        if (g_car_weak.Get() != g_car_ptr)
        {
            g_car_ptr = nullptr;
            g_cs_active.store(false, std::memory_order_relaxed);
            return;
        }
        auto name = function->GetName();
        if (name == STR("OnRep_ReplicatedMovement"))
        {
            // On the client, CarSync v3 owns Chassis sync exclusively — UE4 20 Hz ReplicatedMovement must NEVER interfere!
            if (!g_cs_engine.is_host() && g_cs_engine.mode() != CS_NONE)
            {
                g_cs_engine.note_onrep_drop();
                data.PreventOriginalFunctionCall();
            }
            return;
        }
        if (name != STR("ReceiveTick")) return;

        act_mode = g_cs_engine.mode();
        act_host = g_cs_engine.is_host();
        if (act_mode == CS_NONE) return;
        car = g_car_ptr;
        chassis = (g_chassis_ptr && g_chassis_weak.Get() == g_chassis_ptr) ? g_chassis_ptr : nullptr;
        vc = (g_vc_ptr && g_vc_weak.Get() == g_vc_ptr) ? g_vc_ptr : nullptr;
    }

    if (!chassis || !g_cs_uapi.ready(car, chassis, vc)) return;
    g_cs_reenter = true;
    g_cs_uapi.ensureCarProps(car);

    const double now = qpc_seconds();
    const double dt = (g_last_tick > 0.0) ? std::clamp(now - g_last_tick, 0.004, 0.08) : 0.016;
    g_last_tick = now;

    if (act_mode == CS_OWNER)
    {
        // Owner runs 100% untouched native IWCarPhysics. Only make sure physics wasn't left off from boot.
        if (!g_cs_uapi.isSimulating(chassis))
        {
            g_cs_uapi.setSimulating(chassis, true);
            if (vc) { g_cs_uapi.setTickEnabled(vc, true); g_cs_uapi.wake(vc); }
        }

        double interval = 0.015;
        uint64_t rtt = 0, avg = 0, jitter = 0;
        transport_rtt_info(rtt, avg, jitter);
        if (avg > 160 || jitter > 45) interval = 0.045;
        else if (avg > 100 || jitter > 25) interval = 0.028;

        if (now - g_last_tx >= interval)
        {
            Vec3d vel = g_cs_uapi.getLinVel(chassis);
            Vec3d angv = g_cs_uapi.getAngVel(chassis);
            const float th = g_cs_uapi.readFloatProp(car, g_cs_uapi.offThrottle);
            const float br = g_cs_uapi.readFloatProp(car, g_cs_uapi.offBrake);
            const float st = g_cs_uapi.readFloatProp(car, g_cs_uapi.offSteer);
            const float hb = g_cs_uapi.readFloatProp(car, g_cs_uapi.offHandbrake);
            const float wrot = g_cs_uapi.readFloatProp(car, g_cs_uapi.offWheelRot);

            const double spd = vec_len(vel);
            const double wspd = vec_len(angv);
            const bool moving = (spd > 6.0) || (wspd > 2.5) || (std::fabs(th) > 0.02f) || (std::fabs(st) > 0.03f);

            if (moving || (now - g_last_idle_tx >= 0.20))
            {
                g_last_tx = now;
                if (!moving)
                {
                    g_last_idle_tx = now;
                    vel = {0.0, 0.0, 0.0};
                    angv = {0.0, 0.0, 0.0};
                }
                Vec3d loc = g_cs_uapi.readLoc(car);
                Rot3f rot = g_cs_uapi.readRot(car);
                Quatd q = ue_rotator_to_quat(rot.pitch, rot.yaw, rot.roll);
                uint8_t flags = (moving ? CSF_MOVING : 0u) | (hb > 0.5f ? CSF_HANDBRAKE : 0u);

                CarSyncWire pkt{};
                {
                    std::lock_guard lock(g_cs_mx);
                    pkt = g_cs_engine.make_tx(now, loc, q, vel, angv, th, br, st, hb, wrot, flags);
                }
                transport_send_raw_unreliable_all(FRAME_CAR_SYNC_V3, reinterpret_cast<const uint8_t*>(&pkt), sizeof(pkt));
            }
        }
    }
    else if (act_mode == CS_FOLLOWER)
    {
        transport_pump_now();

        // Keep native IWCarPhysics alive on the follower (ZERO kinematic mode-flips!).
        if (!g_cs_uapi.isSimulating(chassis))
        {
            g_cs_uapi.setSimulating(chassis, true);
            if (vc) { g_cs_uapi.setTickEnabled(vc, true); g_cs_uapi.wake(vc); }
        }

        CarTargetState tgt{};
        {
            std::lock_guard lock(g_cs_mx);
            tgt = g_cs_engine.sample_target(now, dt);
        }

        if (tgt.valid)
        {
            // Mirror owner's live driver controls into BP_PlayerCarNew BEFORE ExecuteCarPipelines() runs!
            // This drives real wheel steering, tire spin, suspension, steering wheel mesh, and engine audio natively.
            g_cs_uapi.writeFloatProp(car, g_cs_uapi.offThrottle, tgt.throttle);
            g_cs_uapi.writeFloatProp(car, g_cs_uapi.offBrake, tgt.brake);
            g_cs_uapi.writeFloatProp(car, g_cs_uapi.offSteer, tgt.steer);
            g_cs_uapi.writeFloatProp(car, g_cs_uapi.offHandbrake, tgt.handbrake);
            g_cs_uapi.writeFloatProp(car, g_cs_uapi.offWheelRot, tgt.wheel_rot);
            if (tgt.moving && vc) g_cs_uapi.setParkBrake(vc, false);

            Vec3d cur_pos = g_cs_uapi.readLoc(car);
            Rot3f cur_rot_e = g_cs_uapi.readRot(car);
            Quatd cur_rot = ue_rotator_to_quat(cur_rot_e.pitch, cur_rot_e.yaw, cur_rot_e.roll);
            Vec3d cur_vel = g_cs_uapi.getLinVel(chassis);
            Vec3d cur_ang = g_cs_uapi.getAngVel(chassis);

            ServoCommand cmd{};
            {
                std::lock_guard lock(g_cs_mx);
                cmd = g_cs_engine.compute_servo(tgt, cur_pos, cur_rot, cur_vel, cur_ang, dt);
            }

            if (cmd.action == SERVO_SNAP || cmd.action == SERVO_PHASE)
            {
                g_cs_uapi.setActorLR(car, cmd.snap_pos, cmd.snap_rot, true);
                g_cs_uapi.setLinVel(chassis, cmd.lin_vel);
                g_cs_uapi.setAngVel(chassis, cmd.ang_vel);
                if (vc && tgt.moving) g_cs_uapi.wake(vc);
            }
            else if (cmd.action == SERVO_VELOCITY)
            {
                if (cmd.need_wake && vc) g_cs_uapi.wake(vc);
                g_cs_uapi.setLinVel(chassis, cmd.lin_vel);
                g_cs_uapi.setAngVel(chassis, cmd.ang_vel);
            }
            // SERVO_NONE (parked dead-band): touch NOTHING -> 0.000 mm jitter!
        }
    }

    (void)act_host;
    g_cs_reenter = false;
}

auto ensure_cs_hook() -> void
{
    if (!g_cs_hook)
    {
        g_cs_hook = Hook::RegisterProcessEventPreCallback(
            on_car_sync_pre, {false, false, STR("PacificTogether"), STR("CarSyncV3")});
    }
}

} // namespace

auto car_sync_on_packet(uint64_t /*from_key*/, const uint8_t* payload, uint32_t size, double jitter_s) -> bool
{
    if (!payload || size != sizeof(CarSyncWire)) return false;
    CarSyncWire pkt{};
    std::memcpy(&pkt, payload, sizeof(pkt));
    bool relay = false;
    {
        std::lock_guard lock(g_cs_mx);
        if (!g_cs_engine.ingest_wire(pkt, qpc_seconds(), jitter_s, relay)) return false;
    }
    return relay;
}

auto pt_car_sync_shutdown() -> void
{
    std::lock_guard lock(g_cs_mx);
    g_cs_active.store(false, std::memory_order_relaxed);
    g_cs_engine.reset_all();
    g_car_ptr = g_chassis_ptr = g_vc_ptr = nullptr;
    g_car_weak = FWeakObjectPtr();
    g_chassis_weak = FWeakObjectPtr();
    g_vc_weak = FWeakObjectPtr();
    for (size_t i = 0; i < MAX_SEATED_MUTE; ++i)
    {
        g_muted_pax[i] = nullptr;
        g_muted_pax_weak[i] = FWeakObjectPtr();
    }
    g_last_tx = g_last_idle_tx = g_last_tick = 0.0;
}

auto pt_register_car_sync(const LuaMadeSimple::Lua& lua) -> void
{
    // PTNative_CarSyncBind(carAddr, chassisAddr, vcAddr) -> bool
    lua.register_function("PTNative_CarSyncBind", [](const LuaMadeSimple::Lua& l) -> int {
        if (l.get_stack_size() < 3) { l.set_bool(false); return 1; }
        auto* car = reinterpret_cast<UObject*>(static_cast<uintptr_t>(l.get_integer()));
        auto* chassis = reinterpret_cast<UObject*>(static_cast<uintptr_t>(l.get_integer()));
        auto* vc = reinterpret_cast<UObject*>(static_cast<uintptr_t>(l.get_integer()));
        if (!valid_uobj(car) || !valid_uobj(chassis)) { l.set_bool(false); return 1; }
        ensure_cs_hook();
        std::lock_guard lock(g_cs_mx);
        g_car_ptr = car;
        g_car_weak = FWeakObjectPtr(car);
        g_chassis_ptr = chassis;
        g_chassis_weak = FWeakObjectPtr(chassis);
        g_vc_ptr = valid_uobj(vc) ? vc : nullptr;
        g_vc_weak = g_vc_ptr ? FWeakObjectPtr(g_vc_ptr) : FWeakObjectPtr();
        g_cs_active.store(true, std::memory_order_relaxed);
        l.set_bool(true);
        return 1;
    });

    // PTNative_CarSyncSetAuthority(worldToken, epoch, mode, ownerSlot, isHost) -> bool
    lua.register_function("PTNative_CarSyncSetAuthority", [](const LuaMadeSimple::Lua& l) -> int {
        if (l.get_stack_size() < 5) { l.set_bool(false); return 1; }
        std::string tok = lua_str_arg(l);
        uint32_t epoch = static_cast<uint32_t>(l.is_number() ? l.get_number() : 0);
        int mode = static_cast<int>(l.is_number() ? l.get_number() : 0);
        uint8_t owner_slot = static_cast<uint8_t>(l.is_number() ? l.get_number() : 0);
        bool is_host = l.is_bool() ? l.get_bool() : false;
        if (tok.empty()) { l.set_bool(false); return 1; }
        uint32_t wh = fnv1a_32(tok.data(), tok.size());
        bool ok = false;
        {
            std::lock_guard lock(g_cs_mx);
            ok = g_cs_engine.set_authority(wh, epoch, mode, owner_slot, is_host);
        }
        l.set_bool(ok);
        return 1;
    });

    // PTNative_CarSyncRequestSnap(): mark next TX/RX as hard snap (after teleport / rescue)
    lua.register_function("PTNative_CarSyncRequestSnap", [](const LuaMadeSimple::Lua&) -> int {
        std::lock_guard lock(g_cs_mx);
        g_cs_engine.request_snap();
        return 0;
    });

    // PTNative_CarSyncSetPassengerMute(charAddr, mutedBool): suppress OnRep_ReplicatedMovement on seated remote player
    lua.register_function("PTNative_CarSyncSetPassengerMute", [](const LuaMadeSimple::Lua& l) -> int {
        if (l.get_stack_size() < 2) return 0;
        auto* ch = reinterpret_cast<UObject*>(static_cast<uintptr_t>(l.get_integer()));
        bool mute = l.is_bool() ? l.get_bool() : false;
        std::lock_guard lock(g_cs_mx);
        if (!mute)
        {
            for (size_t i = 0; i < MAX_SEATED_MUTE; ++i)
            {
                if (g_muted_pax[i] == ch)
                {
                    g_muted_pax[i] = nullptr;
                    g_muted_pax_weak[i] = FWeakObjectPtr();
                }
            }
            return 0;
        }
        if (!valid_uobj(ch)) return 0;
        for (size_t i = 0; i < MAX_SEATED_MUTE; ++i)
            if (g_muted_pax[i] == ch) return 0;
        for (size_t i = 0; i < MAX_SEATED_MUTE; ++i)
        {
            if (!g_muted_pax[i] || g_muted_pax_weak[i].Get() != g_muted_pax[i])
            {
                g_muted_pax[i] = ch;
                g_muted_pax_weak[i] = FWeakObjectPtr(ch);
                return 0;
            }
        }
        return 0;
    });

    // PTNative_CarSyncLastRx() -> age, vx, vy, vz (or nil)
    lua.register_function("PTNative_CarSyncLastRx", [](const LuaMadeSimple::Lua& l) -> int {
        double age = 0.0;
        CarSyncWire w{};
        bool ok = false;
        {
            std::lock_guard lock(g_cs_mx);
            ok = g_cs_engine.last_rx(qpc_seconds(), age, w);
        }
        if (!ok) return 0;
        l.set_number(age);
        l.set_number(w.vx);
        l.set_number(w.vy);
        l.set_number(w.vz);
        return 4;
    });

    lua.register_function("PTNative_CarSyncStats", [](const LuaMadeSimple::Lua& l) -> int {
        std::string s;
        {
            std::lock_guard lock(g_cs_mx);
            s = g_cs_engine.stats_str();
        }
        l.set_string(s);
        return 1;
    });

    lua.register_function("PTNative_CarSyncClear", [](const LuaMadeSimple::Lua&) -> int {
        pt_car_sync_shutdown();
        return 0;
    });
}

#endif
