# Hibernate Control

A native macOS menu bar app for **deep hibernate**, **lid-closed keep-awake**, and **screen/keyboard/trackpad lock**. Built from a custom `pmset` workflow and packaged as a Swift app with settings, global shortcuts, and a one-time privileged helper.

![Hibernate Control app icon](Resources/AppIcon-1024.png)

## What it does

- **Keep Awake** — large glowing button that holds the Mac awake with `caffeinate -ims` and disables lid-close sleep, so encodes keep running with the lid open or closed. On battery, Keep Awake hibernates at 10% so memory is saved and you can plug in
- **Screen & Keyboard Lock** — covers every display with a black screen, and if a display wakes while the lock is still on it goes back to sleep after about 7 seconds
- **Hibernate now** via global keyboard shortcut or menu bar
- **Normal lid-close sleep** stays separate when Keep Awake is off (optional restore to `hibernatemode 3` after wake)
- **One-time password** to install a privileged helper — no password on every power change after that
- **Countdown popup** when macOS cooldown or leftover keep-awake state would block hibernate
- **Menu bar moon icon** keeps the shortcuts alive after you close Settings

## Download

**[Latest release (DMG)](https://github.com/PreparedToBeReckless/hibernate-control/releases/latest)**

1. Download `Hibernate Control-x.x.x.dmg`
2. Open the DMG and drag **Hibernate Control** to **Applications**
3. Open the app from Applications
4. Configure settings, then close the window — the app stays in the menu bar

On first hibernate or Keep Awake use, macOS will ask for your password **once** to install the privileged helper. After that, power changes are passwordless.

Screen & Keyboard Lock also needs **Accessibility** permission: System Settings → Privacy & Security → Accessibility → Hibernate Control.

## Settings

| Option | Description |
|--------|-------------|
| **Keep Awake** | Holds `caffeinate -ims` and `pmset disablesleep 1` so the Mac stays awake, including with the lid closed. Turns itself off after reboot, hibernate, or wake so sleep returns to normal. On battery, it hibernates at 10% even if hibernate is otherwise turned off |
| **Screen & Keyboard Lock** | Puts a black cover over every display so other apps cannot be seen. If a trackpad or key wake lights the panel while the lock is still on, it goes back to sleep after about 7 seconds. Works with Keep Awake: the Mac stays awake, and unlocking does not turn Keep Awake off |
| **Enable hibernate** | Master on/off for the hibernate shortcut and Hibernate Now |
| **Restore normal sleep after wake** | Returns to `hibernatemode 3` after shortcut hibernate so lid-close stays standard sleep |
| **Eject external drives** | Safely ejects USB, Thunderbolt, and SD volumes before hibernating |
| **Keep awake on power adapter** | Sets `pmset -c sleep 0` while plugged in |
| **Start on login** | Launches hidden to the menu bar at login |

### Keyboard shortcuts

These three sit in a row on the keyboard:

| Action | Shortcut |
|--------|----------|
| **Keep Awake** on/off | Control + Option + Command + `[` |
| **Hibernate** | Control + Option + Command + `\` |
| **Screen & Keyboard Lock** on/off | Control + Option + Command + `]` |

While Screen & Keyboard Lock is on, the black cover stays up so the desktop and running work cannot be seen. If a trackpad or key wake lights the panel while the lock is still on, Hibernate Control puts it back to sleep after about 7 seconds. Control + Option + Command + `]` unlocks and wakes the display, even if the display was asleep. Keep Awake can stay on during a lock so encodes keep running.

Hibernate automatically turns Keep Awake and Screen & Keyboard Lock off first, then waits until sleep is allowed again. After reboot, hibernate, or wake, Keep Awake stays off until you turn it on again, and sleep settings return to normal.

If Keep Awake is on and the laptop is running on battery, Hibernate Control hibernates at 10% battery regardless of the Enable hibernate setting. That writes memory to disk so you can plug in power and resume.

### Window & service controls

- **Cmd+Q** or red close button — hides Settings; app keeps running in menu bar
- **Stop Background Service** — disables menu bar icon and shortcuts; Settings stays open
- **Restart App** — re-enables menu bar and shortcuts
- **Quit App** — fully exits

Restart and shutdown are allowed to quit the app, so macOS should not ask you to try again.

## How hibernate works

When triggered, the app:

1. Unlocks the screen/keyboard and turns Keep Awake off
2. Waits until sleep is no longer disabled and post-wake cooldown has passed
3. Pauses known sleep-blocking processes (e.g. Grok agent, AMP agents)
4. Sets `hibernatemode 25` and disables standby/power nap
5. Runs `pmset sleepnow`
6. Optionally restores `hibernatemode 3` after wake, and restores again from the app if needed

Logs: `~/Library/Logs/HibernateControl/hibernate.log`

## Requirements

- macOS 13.0 or later
- Apple Silicon or Intel Mac

## Build from source

```bash
git clone https://github.com/PreparedToBeReckless/hibernate-control.git
cd hibernate-control

# Build app bundle
./build-app.sh

# Build DMG installer
./build-dmg.sh
```

Outputs:

- `dist/Hibernate Control.app` — latest build
- `releases/Hibernate Control-<version>.app` — archived build
- `releases/Hibernate Control-<version>.dmg` — installer

## Project structure

```
Sources/HibernateControl/   Main app (settings UI, menu bar, hotkeys, keep-awake, clean mode)
Sources/HibernateHelper/    Privileged helper (root pmset execution)
Sources/Shared/             XPC protocol shared by app and helper
Resources/                  App icon (.icns)
build-app.sh                Compile and bundle the app
build-dmg.sh                Package DMG for distribution
```

## Troubleshooting

**Shortcut not working after boot**  
Wait ~30 seconds after login, or open Settings once and close it. The app re-registers the hotkeys on a schedule after login launch.

**Keep Awake does not survive lid close**  
`caffeinate` alone cannot block lid-close sleep. Hibernate Control also sets `SleepDisabled` through the privileged helper. Check Settings for helper status.

**Screen & Keyboard Lock does nothing**  
Grant Accessibility access, then quit and reopen Hibernate Control. If the switch already looks on, turn it off and back on. macOS ties that permission to the app signature, so an older grant can stay visible after an update.

**Unlock shortcut**  
While locked, press Control + Option + Command + `]`. Hold Control, Option, and Command, then press `]`. The black cover lifts, the display wakes if it was asleep, and input returns. Keep Awake stays in whatever state it was in. If the app is force-quit, the lock lifts with it.

**Keep Awake stays on after reboot**  
Keep Awake is meant for the current session. After reboot, hibernate, or wake, it turns itself off and sleep returns to normal until you turn Keep Awake on again.

**Second hibernate only sleeps (not full hibernate)**  
macOS enforces a cooldown after wake before another full hibernate will stick. On battery this is about **2 minutes** (`hibernate user wake`); on AC it is shorter (`acwakelinger`). The countdown popup waits for this automatically — let it finish, or cancel and retry later.

**Privileged helper not installed**  
Check Settings for the orange/green helper status. First power change prompts for your password once to install.

**Move app to Applications**  
Use **Quit App** before copying to `/Applications`, then toggle **Start on login** off and on to refresh the Launch Agent path.

## License

Personal utility project. Use at your own risk — hibernate and keep-awake affect power state and open work.
