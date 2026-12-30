param(
    [string]$Blender = 'C:/Program Files (x86)/Steam/steamapps/common/Blender/blender.exe',
    [string]$Editor = 'D:/UnrealEngine/UE_4.27/Engine/Binaries/Win64/UE4Editor-Cmd.exe',
    [string]$GamePak = 'D:/SteamLibrary/steamapps/common/Pacific Drive/PenDriverPro/Content/Paks/pakchunk0-WindowsNoEditor.pak',
    [string]$Python = "$HOME/AppData/Local/Python/pythoncore-3.15-64/python.exe"
)
$ErrorActionPreference='Stop'
$root=(Resolve-Path "$PSScriptRoot/../..").Path
$work="$root/local/survivor-als"
& $Blender -b --factory-startup --python-exit-code 1 -P "$root/tools/blender/survivor_als.py"
if ($LASTEXITCODE) {throw 'Rogue preview generation failed'}
& $Blender -b --factory-startup "$work/Rogue_ALS.blend" --python-exit-code 1 -P "$root/tools/blender/export_rogue.py"
if ($LASTEXITCODE) {throw 'Rogue FBX export failed'}
$stage="$work/rigged"
New-Item -ItemType Directory -Force "$stage/Content","$stage/Config" | Out-Null
# Embed shaders in the material. The game never mounts a separate Rogue shader library.
"`n[/Script/UnrealEd.ProjectPackagingSettings]`nbShareMaterialShaderCode=False`nbSharedMaterialNativeLibraries=False" | Set-Content -Encoding ascii "$stage/Config/DefaultGame.ini"
Copy-Item "$work/SK_RogueHost.fbx","$work/SK_RogueGuest.fbx" $stage -Force
$project="$stage/Rogue.uproject"
'{"FileVersion":3,"Plugins":[{"Name":"PythonScriptPlugin","Enabled":true},{"Name":"EditorScriptingUtilities","Enabled":true}]}' | Set-Content -Encoding ascii $project
$flags=@('-unattended','-nullrhi','-nosound','-nop4','-UTF8Output')
& $Editor $project -run=pythonscript "-script=$PSScriptRoot/import_rogue.py" @flags
if ($LASTEXITCODE) {throw 'Rogue import failed'}
$assets='SK_RogueHost','SK_RogueGuest','SK_RogueHost_Skeleton','SK_RogueGuest_Skeleton','M_Rogue'
$paths=($assets | ForEach-Object { "/Game/PacificTogether/Players/$_" }) -join '+'
& $Editor $project -run=Cook -SkipGlobalShaders -CookSinglePackage "-map=$paths" -TargetPlatform=WindowsNoEditor "-CookDir=$stage/Content/PacificTogether" @flags
if ($LASTEXITCODE) {throw 'Rogue cooking failed'}
& $Python "$PSScriptRoot/bind_rogue.py" $GamePak
if ($LASTEXITCODE) {throw 'Rogue reference skeleton validation failed'}
& $Python "$PSScriptRoot/fix_rogue.py"
if ($LASTEXITCODE) {throw 'Rogue hole fix failed'}
