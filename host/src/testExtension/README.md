# Contract test extension

A tiny extension used only by the bridge contract tests (`../../contract-tests.sh`). It talks to a
server on 127.0.0.1 that the tests start; it never contacts an outside site.

`test-signing.p12` is a **test-only** signing key (password `contracttest`, alias `contracttest`).
The build signs the test extension jar with it, so the fixtures can check `extension.inspect`'s
`signingKey` against a fixed value. It protects nothing: the app trusts only the signing keys of
repositories the user adds, never this one.


The signed APK copies in `../test/resources/apk/` exercise the same extension classes in DEX form.
To regenerate them, build `unsignedTestExtensionJar`. Run Android SDK `aapt2 link` on this manifest
with the SDK's `android.jar`, minimum API 24 and target API 28. Run `d8 --min-api 24` on the unsigned
jar and add its `classes.dex` at the APK root. Use `apksigner` with the test key to sign two copies,
one with only v1 enabled and one with only v2 enabled.
