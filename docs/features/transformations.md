# Transformations

A user keeps an ordered list of instructions, such as "Fix grammar" or "Translate to English". Before spoken notes are shown in review or copied, each instruction rewrites them on a text model, in list order. History keeps the notes from before and after, and can run the list again on a new transcript. Typed instructions are never transformed.

## Sub-features

- `list` adds, edits, reorders and deletes instructions in `Settings → Transformations`. A deleted row comes back with Undo. The list is one encoded value in user defaults under `transformations`.
- `dialog` edits one instruction in a large text area with a model dropdown grouped by text providers with saved keys. Save needs a non-blank instruction.
- `run` sends each spoken line through every step as one chat-completions request, with the key read at that moment. The `<screenshot>` tag is never sent and is put back around the reply, which is collapsed to one line. An empty reply keeps the input. Results are cached while the notes and the list are unchanged.
- `failures` covers a provider error, a refusal, a cutoff at the output limit, an unreachable provider, a row whose provider lost its key, and a row whose provider or model this version does not know. At Finish each opens review with the reason and `Retry`; in History each shows an alert with the reason and `Retry`, and the new transcript is saved untransformed. The run never skips a step.
- `unreadable` covers a stored list that cannot be decoded at all. The section shows one row, "The saved transformations could not be read.", with `Delete all`, every run fails with that reason, and nothing overwrites the stored value until the user deletes it.

## How a user gets there

- `Settings… ⌘,` → Transformations: `Add transformation`, row controls `Edit transformation N`, `Run earlier`, `Run later`, `Delete transformation N` and `Model for transformation N`. A row whose provider has no key is ringed and reads "Key removed".
- Finish waits while steps run, with a spinner on the button and **Transforming…** in its tooltip.
- Review shows the transformed notes, or the failure with `Retry` and the untransformed notes. `Copy` in review copies what review shows.
- In [History](history.md), `Transcribe again` offers `Transcribe and transform`, and a session page switches between `Original` and `Transformed`.

## Where it lives

- [Transformation](../../Sources/AgentAnnotateKit/Transformations.swift#L3): the stored step. [TextClient](../../Sources/AgentAnnotateKit/Transformations.swift#L36): the request body per provider, output budget, timeout and reply parsing.
- [NoteTransformer](../../Sources/AgentAnnotateKit/Transformations.swift#L245): runs the chain per line, caches results, retries, and cancels on a key change.
- [AnnotateApp.transformNotes](../../Sources/AgentAnnotateKit/AppTransform.swift#L81): where copy and review wait for the run and open review on failure.
- [transformerWithCurrentSettings](../../Sources/AgentAnnotateKit/AppTransform.swift#L49): the list and keys History's runs use, read once when the run starts.
- [TransformationsPage](../../Sources/AgentAnnotateKit/TransformationsPage.swift#L161) and [InstructionDialog](../../Sources/AgentAnnotateKit/TransformationsPage.swift#L289): the Settings list and the add and edit dialog.
- The live transport is `sendText` in [AppEnvironment](../../Sources/AgentAnnotateKit/Environment.swift#L25), an ephemeral URLSession with one attempt and no streaming.

## How to prove it

Preconditions: `make check` builds; text requests go to a scripted transport in [VoiceRig](../../Tests/AgentAnnotateFixture/VoiceRig.swift), never the network.

- **Requests and chain.** `--transformations` checks each provider's request body, then runs a two-step chain on two providers with per-row keys and checks the order, the kept `<screenshot>` tags, that typed text is never sent and that History receives the notes from before and after.
- **Failures.** The same mode covers HTTP errors with the key scrubbed, refusals, cutoffs, an empty reply, a missing key, review with Retry, and Copy in review.
- **Unknown and unreadable.** It stores rows with an unknown provider and an unknown model and expects both marked, the run to fail and the stored value untouched, then stores an undecodable list and expects the one-row state, failing runs and `Delete all`.
- **In History.** `--history` covers `Transcribe and transform`, its failures and Retry. See [History](history.md#how-to-prove-it).
- **Cache, cancel, nothing sent.** It checks that an unchanged list sends nothing twice, that a key change cancels and resends, and that an empty list sends nothing. It prints `Transformation requests, order, per-row keys, empty replies, failures, cache, key changes and the Settings list passed`.
- **Live.** Owner only: a real transformation request on each text provider. See [the testing guide](../../test/TESTING.md#owner-only-checks).

Automated: `make check`.

## Gotchas

- Transcribed text leaves the Mac whenever the list has entries; the README and the North star say so. With an empty list nothing is sent.
- Rows decode one at a time with the provider kept as its stored text, so a provider removed or renamed in a later version leaves the other rows working.
- Transformations run per spoken line, so a step sees one screenshot's words at a time, not the whole block.
