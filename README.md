# Jabake VPN

## Install on a Mac from scratch

First time only, and wait for it to finish:

    xcode-select --install

Then:

    git clone https://github.com/kandjgameing824/jabake-vpn && jabake-vpn/install.sh

## Build the Mac installer

On a Mac:

    ./build.sh

The result is `dist/Jabake VPN Installer.dmg`. It has no key inside, so each person pastes their own.
You need Apple's Command Line Tools (`xcode-select --install`) and about 1.2 GB free.

No Mac handy? Open **Actions > Build installer > Run workflow** and download the installer from the finished run.

## Folders

- `mac/`: the Mac app, its launcher and the server setup script
- `windows/`: source for the Windows app (`build.sh` doesn't build this one yet)
- `phone-web/`: the iPhone home-screen page

## New versions

`VERSION` and `BUILD` are at the top of `build.sh`. Keep them the same as the newest build on the update feed, or new installs will miss updates.

Never commit keys or the update-signing key.
