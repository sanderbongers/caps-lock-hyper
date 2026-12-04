<img src="src/CapsLockHyper.svg" width="96" height="96" alt="">

# Caps Lock Hyper

Use Caps Lock for Raycast shortcuts and for typing in capitals. A brief tap turns Caps Lock on or off, with no minimum hold time.

## Install

Tested on one MacBook’s built-in keyboard. External keyboards aren’t supported. You’ll need Raycast and the Xcode Command Line Tools.

1. From this repository, run `bin/install`.
2. Enable **Caps Lock Hyper** in **System Settings → Privacy & Security → Input Monitoring**.
3. In **Raycast Settings → Keyboard**, set **Hyper Key** to **Caps Lock** and **Quick Press** to **Does Nothing**.

The helper starts at login. It uses Input Monitoring to tell a solo tap from a shortcut. It doesn’t save what you type.

## Uninstall

Run `bin/uninstall`, then set Raycast’s **Quick Press** back to **Trigger Caps Lock** if you want Raycast to handle solo taps again.
