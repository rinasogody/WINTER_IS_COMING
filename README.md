# ❄︎ WinterIsComing ❄︎

A little snowfall for your desktop, on Mac, Windows and Linux ☃️

Snow drifts down and settles on your windows, the Dock and the taskbar. Roll it into snowballs, stack them into a snowman, and hang some fairy lights while you're at it.

<!-- ![demo](docs/demo.gif) -->

## 🎁 Download

| | |
|---|---|
| **Mac** | [WinterIsComing-mac-v1.1.zip](https://github.com/yike-shi/WINTER_IS_COMING/releases/tag/v1.1) · unzip, move it to Applications, open it |
| **Windows** (beta) | [WinterIsComing-windows-v0.1-beta.zip](https://github.com/yike-shi/WINTER_IS_COMING/releases/tag/windows-v0.1) · unzip, open `WinterIsComing.exe` |
| **Linux** (beta) | runs from the code, see [Linux version](#-linux-version-beta) below |

On the release page, grab the zip with the app's name (not the "Source code" ones).

**The first time you open it**, your computer may stop it, because the app isn't signed with a paid developer account yet:

- **Mac**: click **Done**, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Just once, and you're all set.
- **Windows**: click **More info → Run anyway**.

Don't worry, the app never connects to the internet, and all of its code is right here 💙

## ✨ What you can do

- **Watch it snow**: flakes drift down in three soft layers and pile up on your windows
- **Drag a window**: the snow on top slides right off
- **Roll a snowball**: move your mouse sideways over the snow, no clicking needed
- **Push it**: roll one snowball into another and give it a nudge
- **Carry it**: hold the left mouse button on a snowball and take it anywhere
- **Build a snowman**: stack three snowballs, and he gets a carrot nose and a red scarf ⛄
- **Hang fairy lights**: turn them on from the menu and watch them swing into place

Everything else lives in the ❄︎ menu: in the menu bar on Mac, in the system tray on Windows (click **^** if you don't see it). Pause, change how much snow falls, clear it, or peek at how to play again.

On Mac, for snow on the Dock too, allow **WinterIsComing** in System Settings → Privacy & Security → Accessibility.

## 🛠️ Build it yourself

**Mac** (needs `swiftc`; run `xcode-select --install` if you don't have it)

```sh
git clone https://github.com/yike-shi/WINTER_IS_COMING.git
cd WINTER_IS_COMING
zsh build.sh            # run it
zsh make_app.sh 1.0     # or package it as an .app
```

**Windows** (needs the [.NET 8 SDK](https://dotnet.microsoft.com/download))

```sh
cd WINTER_IS_COMING/windows
dotnet run -c Release
```

## 🐧 Linux version (beta)

Snow falls on your desktop and piles up on your windows and along the bottom of the screen, and dragging a window still sends it sliding off. Snowballs, snowmen and fairy lights aren't here yet.

It works best on **X11**. On Wayland the snow still falls, but it can't see your windows, so it won't pile up on them.

**1. Install what it needs**

```sh
# Ubuntu / Debian
sudo apt install python3 python3-gi python3-gi-cairo gir1.2-gtk-3.0 python3-xlib

# Fedora
sudo dnf install python3 python3-gobject python3-cairo gtk3 python3-xlib

# Arch
sudo pacman -S python gtk3 python-gobject python-cairo python-xlib
```

**2. Run it** from the project folder

```sh
python3 linux/winter_snow/main.py --snow medium
```

There's no tray icon on Linux. Instead, a small control window lets you pause, change the amount of snow, clear it or quit, and so do the keys `p`, `1` `2` `3`, `c` and `q`.

Something looks off? `python3 linux/winter_snow/main.py --diagnose` checks your setup without opening a window.

The Linux version was made by [@YuvrajVerma09arch](https://github.com/YuvrajVerma09arch) in [#12](https://github.com/yike-shi/WINTER_IS_COMING/pull/12). Thank you for bringing the snow to Linux 🐧💙

## 🎨 Make it yours

Every setting lives at the top of `WinterIsComing.swift` and `windows/Program.cs`: how much snow falls, how fast, how big a snowball can grow. Change a number and run it again.

## 💙 License

[MIT](LICENSE) · Made with 💙 and a little help from Claude
