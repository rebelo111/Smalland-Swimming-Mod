# Smalland-Swimming-Mod
A UE4SS mod that teaches your character how to swim because apparently tiny people have the buoyancy of a lead ball.

SmallandFloatSwim v5.1 - a UE4SS Lua mod for Smalland: Survive the Wilds
=====================================================================

WHAT IT DOES
  * Deep water: you float up with your head at the surface and stay there,
    with the game's swimming animation. Swim around freely.
  * Diving: hold Left Ctrl to dive, hold Space to swim up. Let go and you
    float back up to the surface.
  * No drowning, no stamina drain, unlimited stamina in water.
  * Stamina regen works again after you leave the water: any water effect
    the game left behind (they block regen) is cleaned up.
  * No screen shake in water (the game's drowning camera shake is stopped).
  * Animals don't die in water any more.
  * Getting out: swim into the shore. On a sloping beach you walk out as soon
    as the bottom comes up under your feet; at a steeper bank you climb up
    onto it (up to 3 m). Or press Space at the surface to hop out.

CONTROLS
  Left Ctrl (hold)   dive
  Space (hold)       swim up; at the surface: hop out of the water
  F9                 turn the mod on/off
  Ctrl+Shift+W       write a water report to ue4ss\UE4SS.log

INSTALL (assuming UE4SS is already set up in your game)
  1. Copy this whole "SmallandFloatSwim" folder into
       \SteamLibrary\steamapps\common\SMALLAND\SMALLAND\Binaries\Win64\ue4ss\Mods
  2. It contains enabled.txt, so UE4SS starts it automatically.
  3. Start the game. UE4SS.log should show:
       [SmallandFloatSwim] Loaded v5.1. ...

SETTINGS (top of Scripts\main.lua)
  DiveKey / SwimUpKey     keys for diving / swimming up (Unreal key names,
                          e.g. "LeftControl", "C", "LeftShift", "SpaceBar")
  DiveSpeed / SwimUpSpeed how fast you dive / swim up (cm/s)
  RiseSpeed               how fast you float back up (cm/s)
  FloatBelowLine          how far under the "fully under" line you float (cm);
                          smaller = head higher (keep above 0 for the swim
                          animation)
  SettleStrength          how firmly you're held at the surface
  SwimSpeedMultiplier     swim speed vs. walking speed
  IgnoreRootMotionInWater stops the drowning animation dragging you down
  StopDrownShake          stop the game's drowning camera shake in water
  StopAllShakesInWater    stop every camera shake while in water
  AnimalsSurviveWater     animals don't die in water
  ClimbOutSpeed, MaxClimbHeight, ShoreCheckDistance, HopSpeed   getting out
  InfiniteStaminaEverywhere   true = unlimited stamina on land too
  CleanUpLeftoverWaterEffects remove leftover water effects after you get out
                          (fixes stamina not regenerating)
  Debug                   logs what the mod does in water to UE4SS.log

HOW IT WORKS (from the game files)
  Every character (player and animals) has a WaterSubmersionComp that sets a
  water level (None/Low/Medium/Full) and applies the gameplay effects for
  that level. At Full the player gets GE_Water_Full, GE_Drown_StaminaDrain
  and GE_TryApplyDrowning (Weakness, then 999 damage every 5 s); the game
  also plays its drowning/swim animation and the BP_CS_Drown camera shake.
  This mod clears the deadly effects, floats you just inside the Full line
  (swim animation on), ignores the animation's root motion so it can't drag
  you down, stops the drown shake, and handles diving/surfacing itself.
  For animals it removes the deadly effects and raises their depth limits so
  they never count as "fully under".

NOTES
  * Single-player or as the host.
  * If something's off, play a bit in water, press Ctrl+Shift+W, and send the
    [SmallandFloatSwim] lines from UE4SS.log.

UNINSTALL
  Delete the SmallandFloatSwim folder (or the enabled.txt inside it).
