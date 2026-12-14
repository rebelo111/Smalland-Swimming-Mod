# Smalland-Swimming-Mod
A UE4SS mod that teaches your character how to swim because apparently tiny people have the buoyancy of a lead ball.

SmallandFloatSwim v4 - a UE4SS Lua mod for Smalland: Survive the Wilds
=====================================================================

WHAT IT DOES
  * When you get deep enough in water that the game would start drowning you,
    you float up with your head at the surface and stay there, keeping the
    game's swimming animation. You can swim around freely.
  * Stamina (Energy) never runs out while you're in water.
  * Removes the game's deep-water drowning effects from your character.
  * Getting out: swim into the shore. On a sloping beach you start walking as
    soon as the bottom comes up under your feet; at a steeper bank you climb
    up onto it (up to 3 m). Or press Space to hop out.

HOTKEYS
  F9             turn the mod on/off
  Space          (while floating) hop up out of the water
  Ctrl+Shift+W   write a water/stamina report to ue4ss\UE4SS.log
  (Chosen so they don't clash with SmallandNameDumper F6/F7 or
   SmallandRandomizer F8 / Ctrl+Shift+R/D/T.)

INSTALL (UE4SS is already set up in your game)
  1. Copy this whole "SmallandFloatSwim" folder into
       D:\SteamLibrary\steamapps\common\SMALLAND\SMALLAND\Binaries\Win64\ue4ss\Mods
  2. It contains enabled.txt, so UE4SS starts it automatically.
  3. Start the game. UE4SS.log should show:
       [SmallandFloatSwim] Loaded v4. ...

SETTINGS (top of Scripts\main.lua)
  RiseSpeed               how fast you float up (cm/s)
  FloatBelowLine          how far under the "fully under" line you float (cm).
                          Smaller = head higher. Keep it above 0 or the swim
                          animation switches off.
  SettleStrength          how firmly you're held at the surface (lower =
                          smoother, higher = snappier)
  SwimSpeedMultiplier     surface swim speed vs. walking speed
  ClimbOutSpeed           how fast you climb onto a bank (cm/s)
  MaxClimbHeight          tallest bank you can climb (cm above your feet)
  ShoreCheckDistance      how far ahead it looks for ground (cm)
  HopSpeed                upward speed of the Space hop
  InfiniteStaminaEverywhere   true = unlimited stamina on land too
  RemoveDrowningEffects   false = keep the game's drowning (floats higher,
                          no swim animation)

HOW IT WORKS (from the game files)
  The player's WaterSubmersionComp sets a water level (None/Low/Medium/Full).
  At Full it applies GE_Water_Full, GE_Drown_StaminaDrain (-10 Energy every
  0.3 s) and GE_TryApplyDrowning (at 0 Energy: Weakness +30/s and a 999-damage
  drown tick every 5 s). The player's animation blueprint plays the swim
  animation at "Full". This mod clears the Full effect list, keeps Energy at
  MaxEnergy in water, and floats you just inside the Full line (head at the
  surface) so the swim animation stays on. Near the shore it line-traces for
  ground under and ahead of you and lets you walk or climb out.

NOTES
  * Single-player or as the host. On someone else's server the game's own
    rules win and you may rubber-band.
  * When you first surface, the swim animation may flicker for a moment while
    the mod finds the water line.
  * If something doesn't work, press Ctrl+Shift+W in water and send the
    report lines from UE4SS.log.

UNINSTALL
  Delete the SmallandFloatSwim folder (or the enabled.txt inside it).
