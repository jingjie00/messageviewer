# Message Viewer

Message Viewer is a native Mac app for reading WhatsApp export ZIPs. Browse conversations and attachments, search messages with highlighted matches, and keep imported chats on your device.

## Open the app

Visit the [Message Viewer website](https://the-message-viewer.web.app/) for the [Mac download](https://the-message-viewer.web.app/downloads/Message-Viewer-macOS-arm64.zip) and getting-started guide. The build requires Apple silicon and macOS 14 or later. Unzip the download, open Message Viewer, and import a WhatsApp ZIP. Choose your name to put your messages on the right.

### Install with Homebrew

```sh
brew install --cask jingjie00/tap/message-viewer
```

Homebrew installs the app in Applications. For the short command `brew install message-viewer`, first add the tap and trust its cask once.

```sh
brew tap jingjie00/tap
brew trust --cask jingjie00/tap/message-viewer
brew install message-viewer
```

See the [Homebrew tap](https://github.com/jingjie00/homebrew-tap) and the [macOS first-launch guide](https://the-message-viewer.web.app/#first-launch).

## Project folders

- [code/](code/) contains the Xcode project, Swift sources, assets, and tests. The [project README](code/README.md) has build and test instructions.
- [website/](website/) contains the promotional page in plain HTML and CSS. Open [index.html](website/index.html) in a browser to preview it locally.

Firebase Hosting serves only the `website/` folder. From the project root, run `firebase deploy --only hosting --project the-message-viewer` to publish changes. [Firebase Hosting documentation](https://firebase.google.com/docs/hosting/quickstart)
