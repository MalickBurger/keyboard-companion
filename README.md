# Keyboard Companion

A menu bar app for my [Piantor Pro](https://github.com/beekeeb/piantor) keyboard. It shows the keyboard's layers, counts key use, keeps a clipboard history and takes dictation. It only works with a keyboard that runs my firmware.

It needs macOS 14 or later, and macOS 26 or later for dictation. Building it needs Apple's Command Line Tools with Swift 6.2 or later; `swift --version` shows yours.

## Build it

There is nothing ready-made to download: your Mac builds the app from the source here. It uses no other packages, and no administrator password is needed.

```bash
git clone https://github.com/MalickBurger/keyboard-companion.git
cd keyboard-companion
swift build -c release
```

Then put the program in the app's folder, sign it for this Mac, and open it:

```bash
ditto .build/release/KeyboardCompanion "Keyboard Companion.app/Contents/MacOS/KeyboardCompanion"
codesign --force --sign - "Keyboard Companion.app"
open "Keyboard Companion.app"
```

You can drag the app to any folder, such as Applications in your home folder.

To update, quit the app, run `git pull` and do the same again. To remove it, quit the app, then delete it and the folder `~/Library/Application Support/PiantorCompanion`, where it keeps its data.

## What it does on your Mac

- It talks to the keyboard over USB and sends nothing over the internet, except a picture you paste into a terminal that is connected to another machine by ssh or mosh: that goes to that machine over ssh. A switch on the Clipboard page turns this off. For dictation, macOS may download Apple's speech files for your language.
- It counts how often each key is pressed, never what was typed or in what order. The keyboard carries these totals to your other Macs that have the app. They aren't encrypted on the keyboard.
- Pictures pasted into a terminal become files in `/tmp` that only you can read. They aren't encrypted, and are deleted after a day.
- Clipboard history is off until you switch it on. It is saved encrypted, with the key in your login keychain, and skips copies that password managers mark as private.
- Dictation is off until you switch it on. Apple's speech engine on the Mac does the listening. Neither the sound nor the words are saved.
- The Firmware page runs the `qmk` tool, only when you press its button. It does nothing on a Mac without my keymap.
- The app has no Apple developer certificate. Some companies block such apps, so ask before you use it on a work Mac.
