# Keyboard Companion

A menu bar app for my [Piantor Pro](https://github.com/beekeeb/piantor) and [Toucan2](https://beekeeb.com/introducing-toucan2/) keyboards. It shows the keyboard's layers, counts key use, keeps a clipboard history and takes dictation. Most of it needs a keyboard that runs my firmware. The clipboard search, dictation, the picture of a window and the jump to a waiting Claude also have shortcuts on the Mac's own keyboard, with Control and Option; Settings lists them.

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

- It talks to the Piantor over USB, to the Toucan2 over USB or Bluetooth, and sends nothing over the internet, except a picture or file you paste into a terminal that is connected to another machine by ssh or mosh: that goes to that machine over ssh. A switch on the Clipboard page turns this off. Updating the Toucan2 fetches its firmware from GitHub, or builds it with Docker where this Mac's git settings name one. For dictation, macOS may download Apple's speech files for your language.
- It counts how often each key is pressed, never what was typed. The only order it keeps is that of keys that type nothing, such as arrows, copy and paste. The keyboard carries these totals to your other Macs that have the app. They aren't encrypted on the keyboard.
- While the app runs, it has macOS move the pointer and scroll for the Toucan2's trackpad the way it does for the Mac's own. This needs no permission, and Settings has the switch. For swipes it reads which shortcuts this Mac has for Mission Control and the Spaces.
- It keeps how full the Toucan2's batteries were, and per day how the trackpad was used: how many clicks, scrolls and swipes, how often the pointer went too far or not far enough, and which parts of the pad were touched. It doesn't keep where on the screen you were, or what you clicked.
- With a few lines in Alacritty's settings, which the Clipboard page shows, Cmd + O opens a file or a localhost page from the machine you are connected to. That also goes over ssh, and only when you pick one.
- Enter with G tapped twice puts a picture of the window in front on the clipboard. macOS asks to allow Screen Recording the first time you do that; without it the rest works as before.
- Pictures pasted into a terminal, and files opened from another machine, become files in `/tmp` that only you can read. They aren't encrypted, and are deleted after a day.
- Clipboard history is off until you switch it on. It is saved encrypted, with the key in your login keychain, and skips copies that password managers mark as private.
- A key in the clipboard popup can paste the newest file in Downloads. That is off until you switch it on, and macOS then asks to allow the folder.
- With Claude's Mac app installed, it reads the times, states and titles of its conversations from the files that app keeps, to show how many wait for you. It never reads what was said.
- A switch in Settings lets you answer Claude's multiple-choice questions from a popup. It is off at first. Switched on, it adds a hook to `~/.claude/settings.json` that passes each question to this app on the same Mac; the question is shown and forgotten. Switched off, the hook is taken out.
- For the Mac's own keyboard it can press Cmd + V for you, if you allow Accessibility. Without that you press it yourself.
- Dictation is off until you switch it on. Apple's speech engine on the Mac does the listening. Neither the sound nor the words are saved.
- The Firmware page runs the `qmk` tool for the Piantor and GitHub's `gh` for the Toucan2, only when you press its button. It does nothing on a Mac without my keymap.
- The app has no Apple developer certificate. Some companies block such apps, so ask before you use it on a work Mac.
