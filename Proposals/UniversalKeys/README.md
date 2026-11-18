# Universal Keys model review prototype

See [architecture and migration](../../Docs/UNIVERSAL-KEYS-FOUNDATION.md) and [package proposal](../../Docs/UNIVERSAL-KEYS-PACKAGE.md).

This isolated Swift package is not linked into StageKeys. It tests a partial metadata contract, not playback, migration, archive security or sonic compatibility. No external package dependencies or private fixtures are required. Existing app formats and Xcode targets remain authoritative.

Run on macOS with Xcode:

```sh
swift test --package-path Proposals/UniversalKeys --scratch-path /private/tmp/stagekeys-foundation-build
```

For a restricted workspace where default compiler caches are unwritable:

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/stagekeys-foundation-clang SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/stagekeys-foundation-modules swift test --disable-sandbox --manifest-cache none --package-path Proposals/UniversalKeys --scratch-path /private/tmp/stagekeys-foundation-build
```

Review is required before promoting this prototype into app modules. Complete the capability, controller, plugin, fingerprint, source-hash and preservation contracts described in the architecture before admitting real instruments.
