# Bridge fixtures

Request/response pairs for the bridge contract (`../bridge-contract.md`). Both ends are tested
against these same files:

- Kotlin: `host/contract-tests.sh` (or `./gradlew contractTest`) sends every `NN-name.request.json`
  to the real `Bridge.call`, in order, against a test extension and a local server, and compares the
  answer with `NN-name.response.json`.
- Swift: `app/Packages/ShukanBridge` (`swift test`, no phone or Java needed). A replay transport
  serves each fixture's response; the tests check that the typed `ExtensionService` encodes the
  fixture's request (compared as JSON, ignoring `id`, since the Swift side numbers its own calls)
  and decodes the response into the expected values. Two fixtures cannot be produced from the typed
  API (`01-init-contract-mismatch` sends a version the service never sends, `03-unknown-method` is
  not a method it has); for those only the answer is checked. A separate test decodes every
  response and encodes it again, and requires the same JSON, so nothing (`memo` above all) is lost.

The files run in order, so later ones depend on earlier ones (`02-init` before anything else,
`06-load` before any `source.*` call, `36-unload` near the end).

## Placeholders

| Placeholder | Stands for |
|---|---|
| `${BASE}` | address of the local test server, such as `http://127.0.0.1:51234` |
| `${JAR}` | the test extension jar |
| `${DATA}` | the host's data folder; before the fixtures run, the runner writes `unsigned.jar`, `altered.jar` and `extra-entry.jar` there (copies of the signed test extension, for 39-41) |
| `${DEST}` | the folder images are written to |

## What is ignored when comparing

`elapsedMs`; the `message`, `exception` and `stack` texts inside an `error`; the `java` version in the
`host.init` answer. Everything else must be equal (object key order does not matter).

## Changing a fixture

Edit or add the request by hand. Record the answer with `host/contract-tests.sh --record`, then
**read it against the contract** before committing it: a recording only shows what the code does,
not what the contract says it should do.
