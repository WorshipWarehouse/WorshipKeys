# Universal Keys canonical instrument contract

Public Foundation-only metadata API for admission, source-byte preservation, instrument/controller/processing definitions, versioned fingerprints and explicit playback capability resolution. See [contract and validation](../../Docs/UNIVERSAL-KEYS-MODEL.md), [architecture](../../Docs/UNIVERSAL-KEYS-FOUNDATION.md) and [package proposal](../../Docs/UNIVERSAL-KEYS-PACKAGE.md).

```sh
swift test --package-path Proposals/UniversalKeys --scratch-path /private/tmp/ukeys-model-tests
```

For a restricted workspace, use the temporary compiler-cache command in the contract document. No external dependencies or private fixtures are needed. The public consumer test imports the package without `@testable`.

This contract is outside app targets pending review and downstream integration. It does not install packages, migrate existing libraries, instantiate plugins or render audio. Existing StageKeys formats and the committed Xcode project stay authoritative. Current execution is macOS-first; physical iPad development is deferred.
