# Rare Rescue

Rare Rescue is a repair mode on the Rare OS USB stick. Use it when a SuiPlay does not start, stops at the
boot screen, or is stuck on a "Downloading system updates" screen. It works on devices running GameOS
(Playtron) and on devices running Rare OS. **Nothing is erased unless you pick "Erase and install" (item 7)
yourself and confirm it.**

> Status: unit-tested and run in virtual machines (an ISO built from Rare OS 0.1.5, driven with a virtual
> pad), **not yet on a SuiPlay**. See "Not yet confirmed" before relying on it.

## How to open it

1. Power off the handheld and plug in the Rare OS stick (the same stick as the installer, see
   [INSTALL.md](INSTALL.md)).
2. Open the firmware boot menu and pick the stick. Expected shortcut: hold **Volume Up** + **LC** (left
   shoulder/stick button) and press **Power**, as on the AYANEO 2S. Not confirmed on a SuiPlay.
3. The stick's own boot menu is hidden for 2 seconds and then starts the normal installer (which erases
   the internal drive after a 20-second countdown). To get Rare Rescue instead, plug in a USB-C keyboard,
   tap **Esc** as the stick starts, and pick **Rare Rescue** (the second entry). Not plugged in in time?
   Hold the power button during the countdown; nothing is written before it ends.
4. The Rare Rescue menu waits for you. With no input it never changes anything and never starts the erase
   countdown. The stick brings the driver of the SuiPlay's built-in pad (`xpad`, built for the stick's own
   kernel) and loads it for this menu; the keyboard works too.

### Controls

| | Handheld | USB keyboard |
|---|---|---|
| Move | D-pad or left stick | Arrow keys |
| Pick | **A** | Enter |
| Back | **B** | Esc |
| Confirm a change | **Hold A for 3 seconds** | Hold Enter for 3 seconds |

Every option that writes something first shows exactly what it will change, then asks for the 3-second
hold (a short press is refused). **B** cancels up to that final hold; once the hold has been made the
change runs. **B** on the main menu does nothing.

If the stick has no `python3` or no event device is found, the menu falls back to the plain console:
arrow keys or `k`/`j` to move, Enter to pick, `b` or Esc to go back, and **Enter twice** instead of the
3-second hold. That is the only mode where the hold is not used.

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
3. **Cancel a stuck update.** Shows a list of every installed system plus "None of them: only clean up
   partial downloads", and asks which system was the working one. Everything listed above the one you
   pick (the newer, waiting or failing systems) is removed. The system the journal on the internal drive
   says ran at the last start is preselected when that journal can be read; otherwise "None of them" is.
   It also deletes partly downloaded system data (`ostree admin cleanup`, plus leftover
   `repo/tmp/staging-*`), clears the loader's start counter, and empties `/var/cache/rpm-ostree` if there
   is one. It only reports (never edits) GameOS's `BASE`, `TAG` and `PROJECT` from
   `/etc/playtron-os.conf`. See "What the GameOS update screen waits on" below.
4. **Repair the boot loader.** Pick a system (the one that starts next is preselected); its own shim and
   GRUB are put back on the EFI partition as `EFI/fedora/shimx64.efi` and `EFI/fedora/grubx64.efi`, and
   also the fallback `EFI/BOOT/BOOTX64.EFI` when that system's image carries one, with MokManager
   (`mmx64.efi`) and the fallback loader (`fbx64.efi`) from the same shim build. GameOS's files are used
   for GameOS and Rare OS's for Rare OS; the two are never mixed, because all files come from the same
   system. Every file is first copied next to its target and checked (SHA-256); only if all of them are
   good are they renamed into place, so a failed copy replaces nothing. It refuses unless the internal
   drive has exactly one EFI partition (and is off, with the reason, if there is none). It does not touch
   other files on the partition or the firmware's boot entries. Needs 25% battery or the charger.
5. **Switch to Rare OS and keep my files.** Installs the Rare OS image the stick carries next to your
   current system with `ostree container image deploy` into the existing system store, keeping `/etc`
   and `/var` (home folder, games, Wi-Fi). The system that stays is pinned **before** the deploy, so the
   new Rare OS cannot push it out of the boot list; it remains the previous version (option 2 brings it
   back). It refuses if Rare OS is already installed (use option 2 then), needs about 20 GB free and 30%
   battery or the charger, and later updates follow the registry reference named in the installer's
   kickstart (default `ghcr.io/rare-market/rare-os:stable`), so updates need the network. If the deploy
   fails, or Secure Boot is on and Rare OS's key cannot be queued, the new deployment is removed again and
   the pin undone, so the device starts as before. With Secure Boot on it queues Rare OS's key for the
   blue key screen at the next start (needs a USB-C keyboard, password `rare`, see
   [INSTALL.md](INSTALL.md)); a key that is already trusted counts as success and no blue screen follows.
6. **Save a report.** Writes a text file for support: system status, the loader's start record, the last
   boot's log from the internal drive, the drive list, battery and drive health, and every command the
   rescue ran. A list asks where it goes: each FAT or exFAT partition on a USB drive or SD card (never
   the stick itself, never an EFI partition) and, as the last entry, "the internal drive
   (`/var/lib/rare`)". A USB or SD target is preselected when one is present. The internal drive is
   refused when no system was recognized there. It then shows what it will write and where, and needs the
   3-second hold; the file is `rescue-report-YYYYMMDD-HHMMSS.txt`, and the screen shows where it went.
   Writing the report is the only thing that ever writes to a USB drive or SD card. It does not need a
   system to be recognized to save to USB.
7. **Erase and install Rare OS.** First a screen that needs the 3-second hold. Then the existing
   installer, unchanged: it names the internal drive, counts down 20 seconds (hold the power button to
   cancel), then erases the drive and installs. Before that, Rare Rescue unmounts everything it mounted;
   if something is still mounted it refuses, returns to the menu and erases nothing.
8. **Restart.**
9. **Turn off.**

Options 8 and 9 follow the seven in the list; they do not change anything.

### Options that can be unavailable

If the internal drive is empty, encrypted (LUKS), not a recognised ostree system, or holds more than one
candidate system, options 2 to 5 are off and say why. They never guess. Tool checks are not made by every
option, so exactly:

- Options 2 to 5 are off, with a reason, if the stick has no `ostree`.
- Option 2 is also off if `ostree admin set-default` is missing.
- Option 4 is also off if the internal drive has no single EFI partition.
- Option 5 is also off if the stick carries no Rare OS image (`container/index.json`), if
  `ostree container image deploy` is missing, or if Secure Boot is on and `mokutil` is missing.

Other missing tools (`nvme`, `journalctl`, `grub2-editenv`) are not an error: the check or report says the
information is not available, or the built-in writer for the loader's record is used. The check and the
report also work when no system is recognized or none can be read. The loader's record (`grubenv`) is
looked for in `/boot/grub2`, `/boot/efi/EFI/fedora` and on the EFI partition.

## Safety rules

- The default selection and any timeout never change anything.
- While the menu only looks, the internal drive's partitions are read-only at the block layer, not only
  mounted read-only (a read-only XFS mount can still write its log). An option that writes lifts this for
  the partitions it writes and restores it afterwards. A filesystem whose journal needs replaying is
  mounted the way a normal start would, replaying it; the log says so.
- Every write, including saving a report and the step before the erase screen, shows what it changes and
  needs a deliberate 3-second hold.
- The internal drive is chosen by the installer's rules: an NVMe drive first, never USB, SD, eMMC,
  removable media or the stick itself.
- The stick, other USB drives and SD cards are never touched, except to write the option 6 report.
- Writes need the charger or enough battery: options 2, 3 and 4 need 25%, option 5 needs 30%. Option 6
  has no battery gate. A device with no battery passes.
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
  and the Secure Boot handling; one GRUB entry more, which only adds a kernel argument. Anaconda is Python, so stage2 has `python3` and
  the ostree stack that `ostreecontainer` installs need. The pad is read straight from
  `/dev/input/event*` with the Python standard library (no python-evdev). Tools that may be missing
  (`nvme`, `mokutil`, `grub2-editenv`, `journalctl`) are feature-detected, and the option says it is
  unavailable.
- **(b) A separate small live image** (mkosi or bootc-image-builder) as a second entry. Costs: a second
  image to build, sign and test, a bigger ISO, a second boot entry that `finish-iso.sh` must add, and no
  extra hardware access over (a).

**Decision: (a)**, opened only from its own boot entry so the default install needs no input, as before.

## For developers

- `image/installer/rescue/rescue.sh` (menu and actions), `lib.sh` (parsing and decisions, no side
  effects), `input.py` (event reader: pad and keyboard, hold-to-confirm).
- `image/installer/finish-iso.sh` copies the folder to `/rescue` on the ISO, adds the "Rare Rescue" GRUB entry
  (the install entry plus the kernel argument `rare.rescue`) and puts the pad driver in `/rescue/modules/<kernel
  version>/` (`pad-modules.sh`). `image/installer/config.toml` `%pre` runs `rescue.sh` only with
  `rare.rescue`, and continues to the unchanged erase flow only on exit code 42 (option 7). Any other exit,
  crash included, never continues to the erase. Without `rare.rescue` it is the installer as before.
- Tests: `image/tests/rescue-lib.sh` and `image/tests/rescue-input.py` (unit tests);
  `image/vm/test.sh rescue` (VM scenarios: the rescue entry picked in GRUB, the menu driven with `vpad.py`).
  `image/vm/test.sh usbiso` checks that the default entry installs with no input.
