# Rare Rescue

Rare Rescue is a repair mode on the Rare OS USB stick. Use it when a SuiPlay does not start, stops at the
boot screen, or is stuck on a "Downloading system updates" screen. It works on devices running GameOS
(Playtron) and on devices running Rare OS. **Nothing is erased unless you pick the last repair option
yourself.**

> Status: written and unit-tested logic, but **not yet run in a virtual machine or on a SuiPlay**. See
> "Not yet confirmed" below before relying on it.

## How to open it

1. Power off the handheld and plug in the Rare OS stick (the same stick as the installer, see
   [INSTALL.md](INSTALL.md)).
2. Open the firmware boot menu and pick the stick. Expected shortcut: hold **Volume Up** + **LC** (left
   shoulder/stick button) and press **Power**, as on the AYANEO 2S. Not confirmed on a SuiPlay.
3. The stick shows the Rare Rescue menu first. It waits for you. With no input it never changes anything
   and never starts the erase countdown.

### Controls

| | Handheld | USB keyboard |
|---|---|---|
| Move | D-pad or left stick | Arrow keys |
| Pick | **A** | Enter |
| Back | **B** | Esc |
| Confirm a change | **Hold A for 3 seconds** | Hold Enter for 3 seconds |

Every option that writes something first shows exactly what it will change, then asks for the 3-second
hold. **B** cancels at any point.

## The menu

1. **Check this device.** Reads only. Shows the battery and whether it is charging, the internal drive
   (model, size, health if the drive reports it), which system is installed (GameOS, Rare OS or other),
   its deployments (versions kept on the drive), and whether the last start finished. It says plainly what
   it means, for example "Battery 2%: charge for 1-2 hours before anything else" or "The drive reports
   errors: this is hardware". Changes nothing.
2. **Start the previous version.** Lets you pick which installed version starts next (the previous one is
   pre-selected) and makes it the default. Also clears the "start a new version, then fall back" counter,
   so the loader does not switch back to the version you just left. Changes: the next-start choice and the
   loader's start record. Files and games are untouched.
3. **Cancel a stuck update.** Removes a pending update the device has already booked, cleans partly
   downloaded system data, clears the start counter, and empties the package-metadata cache. It lists
   the pending version first and removes it only when you confirm. It only reports (never edits)
   GameOS's update settings. See "What the GameOS update screen waits on" below.
4. **Repair the boot loader.** Puts the chosen system's own shim and GRUB back on the EFI partition.
   GameOS's files are used for GameOS and Rare OS's for Rare OS; the two are never mixed. Changes: the
   boot loader files on the EFI partition. It does not touch the firmware's boot entries.
5. **Switch to Rare OS and keep my files.** Installs the Rare OS image the stick carries next to your
   current system, keeping `/etc` and `/var` (home folder, games, Wi-Fi). The old system stays as the
   previous version, so options 2 and "restore previous system" in Rare OS bring it back. With Secure
   Boot on it queues Rare OS's key for the blue key screen at the next start (needs a USB-C keyboard,
   password `rare`, see [INSTALL.md](INSTALL.md)). Needs about 20 GB free and 30% battery or the
   charger. Same result as `tools/get-rare-os.sh`, done from the stick without the network.
6. **Save a report.** Writes a text file for support: system status, the loader's start record, the last
   boot's log from the internal drive, the drive list, battery and drive health, and every command the
   rescue ran. It goes to a FAT/exFAT USB drive or SD card if one is present (you choose if there is
   more than one), else to `/var/lib/rare/rescue-report-<date>.txt` on the internal drive. The screen
   shows where it went. This is the only thing that ever writes to a USB drive or SD card.
7. **Erase and install Rare OS.** The existing installer, unchanged: it names the internal drive, then
   counts down 20 seconds (hold the power button to cancel), then erases the drive and installs.
8. **Restart.**
9. **Turn off.**

### Options that can be unavailable

If the internal drive is empty, locked (LUKS) or is not a recognised ostree system, options 2 to 5 are
greyed out and say why. They never guess. Option 5 is also unavailable with Secure Boot on when the stick
cannot queue the key, and each option says if a tool it needs is missing from the stick.

## Safety rules

- The default selection and any timeout never change anything.
- Every write shows what it changes and needs a deliberate 3-second hold.
- The internal drive is chosen by the installer's rules: an NVMe drive first, never USB, SD, eMMC,
  removable media or the stick itself.
- The stick, other USB drives and SD cards are never touched, except to write the option 6 report.
- Writes need the charger or enough battery (options 4 and 5).
- Every command the rescue runs is logged and included in the report.

## What the GameOS "Downloading system updates" screen waits on

Source: Playtron's open-source `gameos` repository (`rootfs/usr/bin/playtronos-update`,
`tests/playtronos-update`, polkit rules). The screen itself is drawn by Playtron's closed-source client
(`grid`/`playserve`), which is not in the repository.

- The update is `/usr/bin/playtronos-update`, run through `pkexec`. It is a thin wrapper over
  `rpm-ostree upgrade`, or `rpm-ostree rebase $BASE` when a rebase is needed, and prints JSON progress
  (`done_mb`, `total_mb`, `done_parts`, `total_parts`).
- Its state is `/etc/playtron-os.conf` (`BASE`, `PROJECT`, `TAG`), `/etc/ostree/remotes.d/playtron-os.conf`
  and `/etc/ostree/auth.json`.
- `__rebase_status` compares `BASE` with the next deployment's origin: "needed" means rebase again,
  "completed" means a reboot is due, "none" means plain upgrade.
- The rpm-ostree transaction and a staged deployment live in `/run`, which is gone after a reboot. What
  survives a reboot: a pending deployment already in the boot entries, partial objects in
  `/ostree/repo` (`tmp/staging-*`), `/var/cache/rpm-ostree`, and the loader's `boot_counter`.
- **Not confirmed:** the screen's own waiting condition (closed source) and the real files on a stock
  device; none was available. Option 3 therefore handles the surviving state above and only reports
  `BASE`. After option 5, restart before using GameOS again: its updater would otherwise rebase back
  (the same warning `get-rare-os.sh` prints).

## Design: where the menu runs

- **(a) In the existing anaconda `%pre`, before the countdown.** Reuses the ISO build, the OCI payload,
  the Secure Boot handling and the single GRUB entry. Anaconda is Python, so stage2 has `python3` and
  the ostree stack that `ostreecontainer` installs need. The pad is read straight from
  `/dev/input/event*` with the Python standard library (no python-evdev). Tools that may be missing
  (`nvme`, `mokutil`, `grub2-editenv`, `journalctl`) are feature-detected, and the option says it is
  unavailable.
- **(b) A separate small live image** (mkosi or bootc-image-builder) as a second entry. Costs: a second
  image to build, sign and test, a bigger ISO, a second boot entry that `finish-iso.sh` must add, and no
  extra hardware access over (a).

**Decision: (a).** The stage2 contents are unverified here (no VM could be run); if a needed tool turns
out to be missing, the fix is to feature-detect around it or revisit (b).

## For developers

- `image/installer/rescue/rescue.sh` (menu and actions), `lib.sh` (parsing and decisions, no side
  effects), `input.py` (event reader: pad and keyboard, hold-to-confirm).
- `image/installer/finish-iso.sh` copies the folder to `/rescue` on the ISO. `image/installer/config.toml`
  `%pre` runs `rescue.sh` before the countdown and continues to the unchanged erase flow only on exit
  code 42 (option 7). Any other exit, crash included, never continues to the erase.
- Tests: `image/tests/rescue-lib.sh` and `image/tests/rescue-input.py` (unit tests);
  `image/vm/test.sh rescue` (VM scenarios driven with `vpad.py`). The VM case has not been run.
