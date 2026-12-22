# Changelog

All notable changes to lidawake are documented in this file.

## Unreleased

- Fix a crash that made the menu bar app disappear after hours of use with network rates shown. Reuse one font instead of looking it up on every redraw.
- Stop the dashboard from reopening when a click at the very top of the screen closes it.
- Replace the manual one-shot battery session with an automatic post-unplug keep-awake grace period tied to the main “合盖运行” switch: defaults to 5 minutes after unplugging AC power, selectable from 关闭 / 5 / 10 / 15 / 30 minutes / 1 hour / 2 hours (capped at 2 hours), resets whenever AC power is reconnected, supports stopping the active countdown immediately, and bumps `LidAwakeHelper` to version 8.

- Put whole-system watts and a load estimate at the top of the desktop panel. Show the power breakdown, temperatures, fan speeds and network history together. Keep the notebook and menu bar layouts intact.
- Show the ADI-2 curve limit directly on the desktop volume card. Keep the hatched area outside the slider and use half-decibel steps for local arrow keys and wheel input.
- Complete the Sparkle update strategy: show a red dot on the “…” button and a one-click update row in the dashboard footer when a gentle reminder is pending, expose “自动检查更新” alongside “自动安装更新” with menu-item validation, defer silent relaunch while the dashboard, ADI-2 curve window or a modal alert is open, mark helper-upgrade boundaries with `sparkle:minimumAutoupdateVersion` so incompatible updates prompt instead of restarting into an admin dialog, embed release notes from `CHANGELOG.md`, verify the generated `appcast.xml` Ed25519 signature and exact enclosure URL prefix in `Scripts/release.sh` and `Scripts/check.sh`, and switch both `SUFeedURL` (`https://lidawake.kaye.fly/appcast.xml`) and release archive URLs (`https://lidawake.kaye.fly/releases/v<version>/LidAwake-<version>.zip`) to Cloudflare R2 via `Scripts/upload-r2.sh` to avoid GitHub rate limits.

- Restart the 30-second closed-lid battery grace period after each sleep so short background wakes cannot add up to a forced sleep request. Updating to helper version 7 requires administrator approval once.

- Restore the whole-system wattage next to the power bar on MacBooks and keep the power summary above.
- Show CPU and GPU temperatures and individual fan RPM gauges in the expanded dashboard. Read sensors only while the panel is open and keep the existing menu bar layout.
- Round both ends of the menu bar indicators and each power segment. Count the rounded tips within each arc’s share of the ring.
- Combine CPU and GPU in one menu bar ring. A full turn represents 100% combined load. Above that, both arcs shrink proportionally and deepen in color. The center shows memory usage by height and memory pressure by color.
- Align load, wattage and temperature in the CPU and GPU rows. Show used memory alongside its pressure color. Keep the ANE and whole-system wattages visible on both laptop and desktop layouts.
- Place volume and sleep controls below the network graphs. Hide the fan row on fanless Macs and keep missing readings distinct from stopped fans.
- Keep battery charge separate in both menu bar styles, with the exact level available on hover and in the dashboard.
- Group live input and adapter rating under one plug icon. Keep separate readings for system draw and net battery power.
- Move charge presets into one menu and combine sleep controls into one row. Hover for device names, memory capacity and detailed battery estimates.
- Group the battery and monitoring controls on light surfaces, improve text contrast and show remaining runtime after unplugging at full charge.
- Dismiss the dashboard and volume indicator on outside clicks without a global event tap. Keep controls, submenus and the volume curve shortcut interactive.

## 0.3.0 - 2026-12-18

- Use the display name **lidawake** in every language. The bundle ID, installation path, saved preferences and Sparkle feed remain unchanged.

- Integrate Nano CPU, memory, GPU and network monitoring in a single configurable status item. Show usage gauges, power readings including ANE, system power and network history in a native popover.
- Keep audio controls visible with or without an ADI-2. Use the default Core Audio output when the DAC is disconnected.
- Keep separate battery, adapter rating, live input and system power readings and add a compact charge limit selector on supported laptops.
- Support holding volume up or down on Magic Keyboard and the panel. Start immediately, repeat after 350 ms and stop on release, a limit, or output changes. Mute toggles once per press.
- Replace the keyboard mode menu and trial dialog with one switch in the volume curve window. Preserve the user's existing key selection. Release the temporary F18–F20 mappings when inactive.
- Remove global event taps and permission requests from ADI-2 keyboard control. The previous interception preference cannot enable a new mapping. Keep the upper-right ADI-2 indicator and leave volume keys to macOS on other outputs.
- Open the volume curve editor directly from the ADI-2 row or on-screen volume indicator when the level reaches the configured ceiling.
- Check the first adjustment against the DAC, read back missing replies, and reconnect without replaying a write.
- Process MIDI replies while a status menu is tracking. Move the ADI-2 indicator aside only if the open menu overlaps it.
- Prevent a delayed reply from undoing a newer volume step during rapid key presses. Keep the slider in sync after pressing a menu button or releasing a drag.
- Add volume down, volume up, and mute buttons alongside the slider. All of these controls work without keyboard access. Clear stale readings and release shortcuts if the device goes silent.
- On Macs without an internal battery, show only the selected metrics in the menu bar and put volume controls first. Hide the battery placeholders, battery timers, and battery settings.

## 0.2.8 - 2026-12-18

- Fix the Mac staying awake until the battery is empty when the power adapter is unplugged while the lid is already shut. macOS only evaluates clamshell sleep when the lid or the power source changes, so clearing `SleepDisabled` afterwards never put it to sleep, and apps holding idle-sleep assertions kept it running. The helper now runs `pmset sleepnow` once the Mac has been awake for about 30 seconds on battery with sleep allowed and the lid shut. The same gap affected a battery session that expired or hit the low-battery threshold behind a shut lid, which made the 20% protection ineffective there.
- The built-in display is now put to sleep whenever "lid shut, sleep disabled, no external display" becomes true, not only in the second after the lid closes. Closing the lid and then plugging in, unplugging the external display with the lid shut, and launching the app with the lid already shut are all covered.
- Cancelling the administrator prompt during uninstall no longer leaves the helper running without an app: the authorization comes first, and on failure the login item is restored and nothing is removed.
- When a helper update is cancelled, the menu says the previous helper is still running instead of “后台服务未安装”, and the app keeps reading its status so the lid display logic continues to work. “重试安装后台服务…” is also offered when the helper stops responding.
- With a missing or unreadable configuration file, the first click on “插电时合盖保持运行” now turns the policy on instead of writing “off” again, and starting or stopping a battery session no longer switches the policy on as a side effect.
- The helper's decisions moved into `HelperReconciler` behind a `HelperSystem` protocol, with scenario tests that replay event sequences against a simulated Mac; `Scripts/test-uninstall.sh` exercises the uninstall script with the administrator step stubbed. `CONTRIBUTING.md` gains a hardware checklist. Helper version 6: the first launch after updating asks for administrator authorization once.

## 0.2.7 - 2026-11-12

- Fix a startup crash on Mac Studio and other Macs where PowerUI rejects charge-limit queries. The runtime bridge now treats all three `NSError **` outputs as autoreleasing, preventing an error object from being released twice when the autorelease pool drains.
- Skip charge-limit initialization entirely when the Mac has no internal battery.
- Add regression coverage for successful charge-limit reads/writes and all three error paths, including draining the Objective-C autorelease pool before inspecting the error.

## 0.2.6 - 2026-10-16

- The ADI-2 DAC volume keys, slider and volume HUD bar now follow a volume curve instead of fixed 4 dB key steps and a bar that ran linearly in dB. Every key press moves the bar by the same amount, and by default the steps get finer the louder it already is: 25 presses from the unit's minimum up to -25 dB, where the first three skip the inaudible bottom to about -61 dB, then about 3 dB per press around -50 dB, 2 dB around -35 dB and 1 dB or less near the top. ⌥⇧ moves a quarter of a press. Levels still land on the 0.5 dB grid of the unit's knob, which is unchanged.
- Add “ADI-2 音量曲线…”, a window that draws the curve on a presses-by-dB chart with every press marked. Drag the round handle to reshape the curve, and the square end handle up and down for the maximum volume or left and right for how many presses reach it (16 to 96); hovering shows the level and step of each press, and the DAC's current level is drawn as a line. Changes apply while dragging; “恢复默认” restores the default curve, maximum volume included.
- The end handle's height in the curve window caps how far the volume keys and the slider raise the DAC, in whole dB from -60 dB to the unit's +6 dB maximum; the default is -25 dB. The bar is full at the cap and the presses spread over the range below it. Turning the unit's own knob is not limited; a level above the cap shows a full bar and the keys only lower it.

## 0.2.5 - 2026-10-13

- Add hardware volume control for an RME ADI-2 DAC attached over USB. LidAwake talks to the DAC over its USB MIDI port with RME's ADI-2 protocol, the same channel ADI-2 Remote uses, so the level is changed inside the DAC exactly like turning its knob and the audio stream is never touched. The menu gains an ADI-2 DAC row with the active output (line, phones or IEM), its level and a slider; the row only appears while the DAC is connected.
- Add “用音量键控制 ADI-2 DAC”: while the ADI-2 DAC is the default output, the keyboard volume up/down/mute keys adjust the DAC's active output in 4 dB steps like the built-in volume keys (⌥⇧ for 1 dB, the system's quarter step), landing on the step grid and show a small HUD; with any other output device the keys behave as usual. Swallowing the keys needs the Accessibility permission, which the toggle requests when it is first turned on.
- Turning or pressing the ADI-2 DAC's own knob shows the same volume HUD with the new level or mute state, so changes made on the unit are visible on the Mac too.

## 0.2.4 - 2026-09-18

- A published LidAwake now has to live at `/Applications/LidAwake.app`: the login item and the system helper are both registered against the app's own path, so running from anywhere else would leave them pointing at a stale location.
- The app checks its own location at launch and, when it is somewhere else, offers to move itself to `/Applications` and reopen from there (asking for administrator authorization only when `/Applications` is not writable). Builds running out of `.build` are left alone so debugging still works.
- Add a “卸载 LidAwake…” menu item that runs the bundled uninstall script after a confirmation, so end users can remove the app, the background service, the login item and the configuration without the Terminal. The privileged step now also deletes the app bundle itself when the current user cannot.
- `Scripts/install-app.sh` and `Scripts/uninstall.sh` default to `/Applications/LidAwake.app` instead of `~/Applications/LidAwake.app`; the installer fails with a clear message when `/Applications` is not writable instead of silently escalating.

## 0.2.3 - 2026-09-17

- Background update checks now download, install and relaunch on their own: `SUAutomaticallyUpdate` is on by default and the app takes over Sparkle's install-on-quit handler, running it as soon as the status menu is closed instead of waiting for a quit that a menu bar app rarely sees. The red dot and “有新版本 X.Y.Z…” item remain as the fallback when automatic install is off or not allowed, and a new “自动安装更新” menu item toggles it.

## 0.2.2 - 2026-09-17

- Scheduled Sparkle update checks no longer interrupt with a window: a new version now shows up as a red dot on the menu bar battery icon and a “有新版本 X.Y.Z…” menu item that opens Sparkle's usual update dialog when clicked; the dot clears once the update has been seen or the update session ends. Manual “检查更新…” is unchanged.
- `Scripts/release.sh` now signs only the archive built by the current run into `dist/appcast.xml`, by generating the appcast from a staging directory instead of scanning all of `dist/`; older archives left in `dist/` no longer add bogus appcast items or binary deltas.

## 0.2.1 - 2026-09-17

- Ship in-app updates through Sparkle 2.10: the app checks a GitHub Releases appcast once a day and offers a manual "检查更新…" menu item.
- Sleep the built-in display immediately (`pmset displaysleepnow`) when the lid closes while sleep is disabled and no external display is attached, instead of leaving the screen lit until the display sleep timer fires; the behavior needs the menu bar app to be running.

## 0.2.0 - 2026-09-17

- Add a time-boxed "keep awake with the lid closed on battery" session (30 minutes, 1 hour, or 2 hours) from the menu bar.
- End the battery session automatically on expiry, when the charge drops to 20%, or when stopped by hand; a session stopped by low battery does not resume after recharging.
- Bump the helper to version 5, so the app reinstalls the system helper on first launch.

## 0.1.0 - 2026-08-06

- Initial public release.
- Keep the Mac running with the lid closed while connected to AC power.
- Restore normal sleep on battery power, on errors, or when the policy is disabled.
- Start the system helper before login and reconcile power state every 10 seconds.
- Replace the system battery menu item with compact battery status and power telemetry.
- Read and set the native macOS charge limit when the system supports it.
- Add portable install and safe uninstall scripts, CI checks, and notarized release tooling.
