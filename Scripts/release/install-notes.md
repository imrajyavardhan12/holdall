
## Installing

Needs macOS 14 or later, on Apple silicon or Intel. Open the `.dmg` and drag Holdall onto Applications.

**macOS will say it could not verify Holdall the first time.** Holdall isn't notarized by Apple, which needs a paid
developer account. Click **Done**, open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway**
next to Holdall. This is needed again after each update.

Shortcuts actions don't work in this download, because macOS only runs them from apps signed by a registered developer.

To check that the file was built from this repository's source by GitHub, with the
[GitHub CLI](https://cli.github.com):

```sh
gh attestation verify Holdall-*.dmg --repo imrajyavardhan12/holdall
```
