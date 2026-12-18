# Contributing

Thanks for helping improve LidAwake.

## Before opening a pull request

1. Keep changes focused on the reported behavior.
2. Do not broaden the root helper beyond power-source and lid detection, `pmset disablesleep`, `pmset sleepnow` for a lid that is shut on battery, configuration reads, and status writes.
3. Add or update tests for policy, parsing, path, or serialization changes.
4. Run `./Scripts/check.sh`.
5. For changes to the helper, the lid or display logic, installation or removal, run the hardware checks below on a MacBook and list the results in the pull request description.

## How sleep behavior is tested

Getting the value of `SleepDisabled` right is not enough: macOS only evaluates clamshell sleep when the lid closes or the power source changes, so the order of events decides whether the Mac actually sleeps. Unit tests of single functions cannot see that.

- The helper's decisions live in `HelperReconciler` and reach the system only through the `HelperSystem` protocol. `Tests/LidAwakeCoreTests/HelperScenarioTests.swift` replays event sequences (close the lid, pull the plug, wait) against a simulated Mac that models this macOS behavior. A new behavior or a reported incident gets a scenario there first, and it has to fail before the fix.
- Logic that reacts to the lid, the power source or displays must judge the current state on every pass (`LidClosedSleepEnforcer`, `LidDisplaySleepTrigger`) instead of acting once on a notification.
- `Scripts/test-uninstall.sh` runs the uninstall script against a throwaway bundle with the administrator step stubbed. Never run `Scripts/uninstall.sh` itself as a test: it removes the helper from the machine.

## Hardware checks

The simulated Mac is only as good as its model, so these are done on a real MacBook with the built app installed. After each step read `pmset -g log` for the matching `Sleep` entry rather than trusting the lid.

| # | Steps | Expected |
| --- | --- | --- |
| 1 | On AC, close the lid, wait 1 minute, unplug | Asleep within about 1 minute; the log shows `Software Sleep` or `Clamshell Sleep` on battery |
| 2 | On battery, start a 30 minute battery session, close the lid | Stays awake until the session expires, then asleep within about 1 minute |
| 3 | On AC, close the lid, leave for 10 minutes | Stays awake; no `Sleep` entry |
| 4 | On battery, lid open, leave it idle past the system sleep timer | LidAwake never forces sleep: no `Software Sleep` entry while the lid is open |
| 5 | On AC with no external display, close the lid | The built-in display sleeps within about 2 seconds (`Display is turned off`) |
| 6 | On battery, close the lid, then plug in | The Mac wakes and keeps running; the display sleeps again within a few seconds |
| 7 | Menu › 卸载 LidAwake…, cancel the administrator prompt | App, login item and helper are all still there and working |
| 8 | Install an update that bumps the helper version, cancel the administrator prompt | Menu says the old helper is still running and offers 重试安装后台服务… |

Changes involving helper installation, administrator authorization, private APIs, or shell command construction require an explicit security explanation.

Use GitHub private vulnerability reporting instead of a public issue for security-sensitive findings.
