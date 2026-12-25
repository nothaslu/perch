<p align="center"><img src="docs/icon.png" width="128" alt="Perch icon"></p>

<h1 align="center">Perch</h1>

<p align="center">Puts your MacBook's notch to work. Free.</p>

<p align="center"><a href="https://github.com/nothaslu/perch/raw/main/Perch.zip"><b>Download Perch</b></a></p>

![The notch opened up, with Spotify, a shelf for files, and the latest screenshots](docs/perch.png)

Hold your cursor on the notch for two seconds and it opens up:

- **Spotify.** See what's playing. Play, pause and skip.
- **Shelf.** Drop files in, then AirDrop them later. Drag a file near the notch and it opens by itself.
- **Screenshots.** Your latest ones, ready to copy or drag out.

Right-click the notch to open Perch at login or to quit.

## Install

You need a MacBook with an Apple chip and macOS 14 or newer.

1. [Download Perch.zip](https://github.com/nothaslu/perch/raw/main/Perch.zip) and open it.
2. Drag Perch into your Applications folder and open it.
3. macOS will say it can't check Perch. That's because it isn't registered with Apple. Click **Done**, go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. You only do this once per version.
4. Say yes when it asks about Spotify and your folders. It needs them to show your music, your screenshots and files you get by AirDrop.

Rather not skip Apple's check? Build it yourself instead, below.

## Privacy

No account and no tracking. Perch only goes online to get the cover art of the song that's playing. Files on the shelf stay on your Mac.

## Build it yourself

You need Apple's Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/nothaslu/perch.git
cd perch
./build.sh
```

This puts Perch in the Applications folder inside your home folder.

## About

I vibe-coded this. If something breaks, or you have an idea for what should go in the notch next, [open an issue](https://github.com/nothaslu/perch/issues).

Free to use, change and share under the [MIT license](LICENSE).

Perch is not affiliated with Apple or Spotify. The picture above is an illustration with made-up songs and files.
