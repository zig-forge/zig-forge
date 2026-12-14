# ADR-0010: Provider registry, manifests and the language-independent SDK

Status: accepted for the investigation.

## Decision

- Installed components live in the kernel database (`provider_instances`):
  manifest JSON, version, executable path, socket, data path, declared
  capability and an explicit `approved` bit. The kernel never imports a
  provider's source or opens its database.
- Manifests are strict JSON. IDs are lowercase dotted identifiers (no path
  separators), entrypoints are bare executable names, and the operator
  supplies the resolved executable at install time. Unknown fields are
  rejected rather than ignored.
- Adding a component requires no kernel change: `zigforge provider install`
  validates the manifest, records it, and `provider bind` selects it for a
  repository or the instance. `ProviderManager.reload` picks up the registry.
- Before any domain call, the kernel negotiates through `provider.hello`:
  protocol major, identity consistency and capability presence.
- The contract is documented in `sdk/protocol.md` with a JSON Schema and
  examples. A Python provider (`sdk/examples/issues_minimal.py`) proves the
  contract is language-independent, and `sdk/conformance.py` runs the same
  behavioral suite against every implementation.

## Consequences

Components are only as isolated as their OS identity and filesystem
permissions; the protocol does not itself sandbox a provider. Provider
callbacks to the kernel are not implemented yet (the kernel authorizes before
dispatch). Event subscription manifests are recorded but delivery is not yet
implemented.
