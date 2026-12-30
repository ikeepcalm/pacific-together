-- survivor.lua's arm blending against a fake skin:  texlua tools/test-arm-blend.lua   (or lua, from the repo root)
local src = assert(io.open("mod/PacificTogether/Scripts/player/survivor.lua")):read("a")
local part = assert(src:match("(local ARM_CHAIN.-)\n%-%- Real camera aim"))
local made = assert(load("local ARM_BLEND, ID, FName = 0.25, { Scale3D = {} }, function(n) return n end\n" .. part
    .. "\nreturn armStart, armBlend"))
local armStart, armBlend = made()

local anim = { X = 0, Y = 0, Z = 0, W = 1 }
local posed = { X = 1, Y = 0, Z = 0, W = 0 } -- half a turn
local bones = {}
local skin = {
    GetBoneTransformByName = function(_, n) return { Rotation = bones[n] or anim, Translation = { X = 0, Y = 0, Z = 0 } } end,
    SetBoneTransformByName = function(_, n, t) bones[n] = t.Rotation end,
}
local b = { skin = skin, sit = 0, arm = { _l = {}, _r = {} } }
local function frame(now, drive)
    bones = {} -- CopyPoseFromSkeletalComponent
    b.drv = drive
    armStart(b, "_r", now)
    if drive then bones.upperarm_r, bones.lowerarm_r, bones.hand_r = posed, posed, posed end
    armBlend(b, "_r", now)
    return (bones.hand_r or anim).X
end

assert(frame(0, false) == 0 and b.arm._r.last == nil, "idle reads and keeps nothing")
assert(frame(1, true) == 0, "starts at the animation's pose")
local mid = frame(1.125, true)
assert(mid > 0.6 and mid < 0.8, "half way " .. mid)
assert(frame(1.3, true) == 1, "arrives")
assert(frame(2, false) == 1, "leaving starts from the last pose")
mid = frame(2.125, false)
assert(mid > 0.6 and mid < 0.8, "half way back " .. mid)
assert(frame(2.3, false) == 0 and b.arm._r.last == nil, "back to the animation")
print("arm blend ok")
