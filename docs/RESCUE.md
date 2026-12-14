# Rare Rescue

Rare Rescue is the repair mode on the Rare OS USB stick. Use it when a handheld does not start, stops at
the boot screen, or is stuck on an update screen. It works on devices running Rare OS or GameOS.

**Nothing is erased unless you pick "Erase and install Rare OS" and confirm it.**

## How to open it

1. Turn the handheld off. Plug in the Rare OS USB stick (the installer stick, see [INSTALL.md](INSTALL.md))
   and a USB-C keyboard.
2. Open the firmware boot menu and pick the stick ([INSTALL.md](INSTALL.md), "The firmware boot menu").
3. The stick's own boot menu stays hidden for 2 seconds. Tap **Esc** as the stick starts, then pick
   **Rare Rescue** (the second entry).
4. Missed it? The normal installer starts and shows a 20-second countdown before it erases anything. Hold
   the power button to turn off before the countdown ends (nothing has been written), then try again.

Rare Rescue then waits on its menu. With no input it never changes anything. The stick loads the driver for
the handheld's built-in controls; if they do not respond, use the keyboard.

### Controls

| | Handheld | USB keyboard |
|---|---|---|
| Move | D-pad or left stick | Arrow keys |
| Pick | **A** | Enter |
| Back | **B** | Esc |
| Confirm a change | **Hold A for 3 seconds** | Hold Enter for 3 seconds |

If the menu shows up in plain console mode, use the arrow keys, Enter to pick, Esc or `b` to go back, and
press Enter twice to confirm a change.

## The menu

1. **Check this device.** Shows the battery, the internal drive and its health, which system is installed,
   the versions kept on the drive, and whether the last start finished. Changes nothing.
2. **Start the previous version.** Pick which installed version starts next (the previous one is
   preselected). Also resets the loader's trial counter, so it does not switch back to the newer version.
3. **Cancel a stuck update.** Pick the version that last worked (preselected when the drive's log says
   which one ran). Newer, waiting or failing versions listed above it are removed, partly downloaded
   updates are deleted, the loader's trial counter is reset and the update cache is emptied. Pick "None of
   them" to only clean up partial downloads.
4. **Repair the boot loader.** Puts a system's own boot loader files back on the EFI partition. Each file is
   copied and checked first; nothing is replaced if a copy fails. Other files on the partition and the
   firmware's boot entries are left alone.
5. **Switch to Rare OS and keep my files.** Installs the Rare OS image on the stick next to the current
   system, keeping your home folder, games, Wi-Fi and settings. The current system stays installed as the
   previous version (option 2 brings it back). Needs about 20 GB free. If anything fails, the device is put
   back as it was. With Secure Boot on, the next start shows a blue key screen once: with the keyboard,
   pick **Enroll MOK**, **Continue**, **Yes**, type `rare`, **Reboot** (see [INSTALL.md](INSTALL.md)).
6. **Save a report.** Writes a text file for support (system status, the last start's log, drive and
   battery health, and every command Rare Rescue ran) to a FAT or exFAT USB drive or SD card, or to
   `/var/lib/rare` on the internal drive.
7. **Erase and install Rare OS.** After the confirmation, the normal installer takes over: it names the
   internal drive, counts down 20 seconds (hold the power button to cancel), then erases it and installs.
8. **Restart.**
9. **Turn off.**

An option that cannot run is marked "off", and the menu says why. Options 2 to 5 need an installed Rare OS
or GameOS system that Rare Rescue recognises; they are off for an empty or encrypted drive, or one with
several systems on it. Option 5 is off when Rare OS is already installed (use option 2).

## What is safe

- Nothing changes until you pick an option, read what it will change, and hold A for 3 seconds. B cancels
  at any point before that.
- While you only look, the internal drive is kept read-only. (A file system that was not shut down cleanly
  is first tidied up, as a normal start would do.)
- Only the internal drive is ever written, plus the one report file of option 6 on the drive you pick. The
  stick, other USB drives and SD cards are never touched.
- Options 1 to 6 keep your files, games and settings. Only option 7 erases the drive.
- Writing needs the charger or enough battery: 25% for options 2 to 4, 30% for option 5.
- Every command Rare Rescue runs is logged, and the report includes that log.
