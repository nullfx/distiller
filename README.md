# Distiller

**The open-source, community-powered way to play Windows games on your Mac.**

Distiller is a free game launcher for Apple silicon Macs. Getting a Windows game to run well on a Mac means finding the right Wine build, graphics layer and Windows settings. Distiller turns a setup that works into a **recipe**. Players create recipes in the app, prove them on their own Macs and share them with the community. Anyone else can then install the same game, set up the same way, in a single click.

![My Library: Diablo Immortal, StarCraft II and World of Warcraft under Battle.net, Guild Wars and Guild Wars 2, and Steam with its games](site/assets/app-library.png)

> **Early development.** Every shared recipe comes from a player who got the game running on their own Mac, anything from an entry-level laptop to a high-end desktop. Its reports show how it ran on Macs like yours, so you can pick the recipe that fits your hardware. Steam, Battle.net and the games they install are supported. Expect rough edges.

## Download

**[Download Distiller](https://github.com/nullfx/distiller/releases/latest/download/Distiller.dmg)** (the latest release, signed and notarized), open `Distiller.dmg` and drag Distiller to Applications. [All releases](https://github.com/nullfx/distiller/releases) have notes and checksums.

You need an Apple silicon Mac with macOS 14 or later (macOS 27 is recommended for Apple's Game Porting Toolkit 4). On first launch, Distiller's Setup Assistant installs what games need: Rosetta, Wine and winetricks.

## Learn more

- **[Website and game catalogue](https://nullfx.github.io/distiller/):** browse the community's games and recipes, see how they ran on Macs like yours, and install them in Distiller.
- **[Wiki](https://github.com/nullfx/distiller/wiki):** how to use Distiller, from installing your first game to creating, checking and sharing recipes, plus the command-line reference and troubleshooting.
- **[Community recipes](https://github.com/nullfx/distiller-recipes):** where the recipes, reports and component sources live, and how to contribute to them.

## Building from source

You need Xcode 16 or later.

```sh
swift build
swift test
swift run DistillerApp      # opens the app without bundling it
Scripts/bundle-app.sh       # builds dist/Distiller.app
```

## Contributing

Changes arrive as pull requests: `main` is protected, a maintainer reviews every pull request, and the tests must pass. These files explain how:
- [CONTRIBUTING.md](CONTRIBUTING.md): how to contribute.
- [AGENTS.md](AGENTS.md): the architecture and the rules every change follows, for people and AI coding agents alike.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md): how everyone is expected to behave.
- [SECURITY.md](SECURITY.md): how to report security problems privately.
- [RELEASING.md](RELEASING.md): how releases are built and signed.

## License

Distiller is licensed under the [MIT License](LICENSE).

Components used to run games on a Mac, such as Wine and the graphics layers, are distributed under their own licences: Wine is LGPL, some graphics layers are GPL or LGPL, and Apple's D3DMetal is under Apple's Game Porting Toolkit licence. No components are bundled with Distiller. When a game or a launcher like Steam is set up, Distiller downloads the components it needs from their original publishers, or uses D3DMetal from your own Game Porting Toolkit download.
