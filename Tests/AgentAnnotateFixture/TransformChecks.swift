@testable import AgentAnnotateKit
import AppKit

@MainActor
enum TransformCheck {
    static let groqKey = "gsk_fixture-text-key"
    static let spelling = Transformation(instruction: "Correct spelling", provider: .openai, model: "gpt-6-luna")
    static let bullets = Transformation(instruction: "Rewrite as short bullet points", provider: .groq,
                                        model: "openai/gpt-oss-120b")

    static func rig(_ reply: String = "Fix the header.") throws -> VoiceRig {
        let rig = try VoiceRig(takes: [(speech(0.5, frequency: 0.1), 1_000)], replies: [.text(reply), .text(reply)])
        rig.keys.stored[.groq] = groqKey
        rig.textReply = { request in
            let tag = VoiceRig.bearer(request) == groqKey ? "two" : "one"
            return (200, VoiceRig.chat("\(tag)(\(VoiceRig.userText(request)))"))
        }
        return rig
    }

    static func store(_ list: [Transformation], in rig: VoiceRig) throws {
        rig.defaults.set(try JSONEncoder().encode(list), forKey: AnnotateApp.transformationsDefaultsKey)
    }

    static func record(_ rig: VoiceRig, typed: String = "") async throws -> (AnnotateApp, CaptureSession, RecordingDock) {
        let app = rig.app(voice: true)
        let session = try rig.session()
        session.text = typed
        let dock = app.attachVoiceFixture(session)
        try await VoiceCheck.mark(session)
        try await VoiceCheck.waitUntil("the microphone opens") { rig.microphone.isOpen }
        return (app, session, dock)
    }

    static func page(_ app: AnnotateApp) throws -> TransformationsPage {
        _ = try SettingsCheck.open(app, .transformations)
        guard let page = app.settings?.page as? TransformationsPage else {
            throw VoiceFailure(message: "Transformations did not open")
        }
        return page
    }
}

extension AnnotateApp {
    static func checkTransformations() async throws {
        try checkTextRequests()
        try await checkChainOrder()
        try await checkEmptyReplyAndNothingSent()
        try await checkTransformFailure()
        try await checkMissingKeyFails()
        try await checkTransformCache()
        try await checkTransformKeyChange()
        try checkTransformationsPage()
        try await checkUnknownRows()
        try await checkUnreadableList()
        print("Transformation requests, order, per-row keys, empty replies, failures, cache, key changes and the Settings list passed")
    }

    private static func checkTextRequests() throws {
        let luna = try TextClient.request(TransformCheck.spelling, key: "sk-one", text: "Fix teh header")
        let body = try JSONSerialization.jsonObject(with: luna.httpBody ?? Data()) as? [String: Any] ?? [:]
        try VoiceCheck.expect(luna.url?.absoluteString == "https://api.openai.com/v1/chat/completions"
                              && luna.httpMethod == "POST" && VoiceRig.bearer(luna) == "sk-one",
                              "OpenAI transformations post to chat/completions with the row's key")
        try VoiceCheck.expect(VoiceRig.systemText(luna).contains("Correct spelling") && VoiceRig.userText(luna) == "Fix teh header",
                              "The system message carries the instruction and the user message carries the text")
        try VoiceCheck.expect(body["max_completion_tokens"] as? Int == 4_096 && body["max_tokens"] == nil
                              && body["temperature"] == nil && body["reasoning_effort"] as? String == "none"
                              && body["stream"] == nil, "OpenAI GPT-6 Luna takes max_completion_tokens, no temperature and no streaming")
        let mistral = Transformation(instruction: "Shorten", provider: .mistral, model: "mistral-small-latest")
        let small = try JSONSerialization.jsonObject(with: try TextClient.request(mistral, key: "m", text: "x").httpBody ?? Data())
            as? [String: Any] ?? [:]
        try VoiceCheck.expect(small["max_tokens"] as? Int == 4_096 && small["max_completion_tokens"] == nil
                              && small["temperature"] as? Double == 0.3,
                              "Mistral takes max_tokens and a temperature")
        try VoiceCheck.expect(luna.timeoutInterval == 30, "A short note gets the 30 second floor")

        func failure(_ status: Int, _ data: Data) -> String {
            do {
                _ = try TextClient.reply(data, response: HTTPURLResponse(url: URL(fileURLWithPath: "/"), statusCode: status,
                                                                         httpVersion: nil, headerFields: nil) ?? URLResponse(),
                                         step: TransformCheck.spelling, budget: 4_096)
                return ""
            } catch {
                return error.localizedDescription
            }
        }
        try VoiceCheck.expect(failure(200, VoiceRig.chat("half", finish: "length")).contains("output limit"),
                              "A length cutoff must fail instead of returning half a rewrite")
        let refusal = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["refusal": "No."], "finish_reason": "stop"]]])
        try VoiceCheck.expect(failure(200, refusal) == "OpenAI refused the request.", "A refusal must fail")
        let denied = try JSONSerialization.data(withJSONObject: ["error": ["message": "Invalid API key."]])
        try VoiceCheck.expect(failure(401, denied) == "OpenAI returned HTTP 401: Invalid API key.",
                              "An HTTP error must carry the provider's reason")
        try VoiceCheck.expect(failure(200, VoiceRig.chat("")).isEmpty, "An empty reply is not a failure")
    }

    private static func checkChainOrder() async throws {
        let rig = try TransformCheck.rig()
        defer { rig.finish() }
        try TransformCheck.store([TransformCheck.spelling, TransformCheck.bullets], in: rig)
        rig.holdingText = true
        let (app, _, dock) = try await TransformCheck.record(rig, typed: "Typed note.")
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the first transformation is sent") { rig.textRequests.count == 1 }
        try VoiceCheck.expect(app.pendingCopy != nil && rig.pasteboard.pasteboardItems?.isEmpty != false,
                              "Copy must wait while transformations run")
        try VoiceCheck.expect(dock.waiting == "Transforming…" && dock.noticeText == nil,
                              "The dock must say Transforming… with a spinner while copy waits")
        rig.releaseText()
        try await VoiceCheck.waitUntil("the copy finishes") { app.pendingCopy == nil && app.session == nil }
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == "Typed note.\n\n" + VoiceCheck.notes("two(one(Fix the header.))"),
                              "Transformations must run in order on the spoken notes, got \(VoiceCheck.copiedText(rig) ?? "nil")")
        try VoiceCheck.expect(rig.archive.saved.last?.originalNotes == VoiceCheck.notes("Fix the header.")
                              && rig.archive.saved.last?.spokenNotes == VoiceCheck.notes("two(one(Fix the header.))"),
                              "History must receive the notes before and after the transformations")
        try VoiceCheck.expect(rig.textRequests.map { VoiceRig.bearer($0) } == [fixtureKey, TransformCheck.groqKey],
                              "Each step must use its own provider's key")
        try VoiceCheck.expect(rig.textRequests.allSatisfy { !VoiceRig.userText($0).contains("Typed note.") },
                              "Typed instructions are never transformed")
    }

    private static func checkEmptyReplyAndNothingSent() async throws {
        let rig = try TransformCheck.rig()
        defer { rig.finish() }
        try TransformCheck.store([TransformCheck.spelling, TransformCheck.bullets], in: rig)
        rig.textReply = { request in
            VoiceRig.bearer(request) == TransformCheck.groqKey ? (200, VoiceRig.chat("  \n ")) : (200, VoiceRig.chat("Fix the heading."))
        }
        let (app, _, _) = try await TransformCheck.record(rig)
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the copy finishes") { VoiceCheck.copiedText(rig) != nil }
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == VoiceCheck.notes("Fix the heading."),
                              "An empty reply must keep its input, got \(VoiceCheck.copiedText(rig) ?? "nil")")

        let plain = try TransformCheck.rig()
        defer { plain.finish() }
        let (copying, _, _) = try await TransformCheck.record(plain)
        _ = copying.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the copy finishes") { VoiceCheck.copiedText(plain) != nil }
        try VoiceCheck.expect(plain.textRequests.isEmpty && VoiceCheck.copiedText(plain) == VoiceCheck.notes("Fix the header."),
                              "With no transformations nothing is sent")
        try await VoiceCheck.waitUntil("History receives the session") { !plain.archive.saved.isEmpty }
        try VoiceCheck.expect(plain.archive.saved.last?.originalNotes == nil, "Without transformations there is one version to keep")
    }

    private static func checkTransformFailure() async throws {
        let rig = try TransformCheck.rig()
        defer { rig.finish() }
        try TransformCheck.store([TransformCheck.spelling], in: rig)
        rig.textReply = { _ in
            (401, (try? JSONSerialization.data(withJSONObject: ["error": ["message": "Incorrect API key \(fixtureKey)."]])) ?? Data())
        }
        let (app, session, dock) = try await TransformCheck.record(rig)
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("a failed transformation opens review") { app.review != nil && session.phase == .review }
        guard let review = app.review else { throw VoiceFailure(message: "A failed transformation must open review") }
        let status = review.voiceStatusText ?? ""
        try VoiceCheck.expect(status == "Transformation 1 failed: OpenAI returned HTTP 401: Incorrect API key [key].",
                              "Review must show the provider's reason without the key, got \(status)")
        try VoiceCheck.expect(review.spokenText == VoiceCheck.notes("Fix the header."), "Review must show the untransformed notes")
        try VoiceCheck.expect(rig.pasteboard.pasteboardItems?.isEmpty != false, "A failed transformation must not copy")
        try VoiceCheck.expect(try VoiceCheck.button("Retry", in: review.view).isHidden == false, "Review must offer Retry")
        try VoiceCheck.expect(![dock.noticeText ?? "", app.dockNotice?.text ?? ""].contains { $0.contains(fixtureKey) },
                              "The key leaked into a notice")
        rig.textReply = { request in (200, VoiceRig.chat("Fixed: \(VoiceRig.userText(request))")) }
        try VoiceCheck.button("Retry", in: review.view).performClick(nil)
        try await VoiceCheck.waitUntil("Retry finishes") { app.notesOutcome != .running }
        try VoiceCheck.expect(review.voiceStatusText == nil && review.spokenText == VoiceCheck.notes("Fixed: Fix the header."),
                              "A successful retry must show the transformed notes")
        try VoiceCheck.button("Copy", in: review.view).performClick(nil)
        await app.landingJob?.value
        try VoiceCheck.expect(VoiceCheck.copiedText(rig) == VoiceCheck.notes("Fixed: Fix the header."),
                              "Review copy after retry produced \(VoiceCheck.copiedText(rig) ?? "nil")")
        app.teardown()

        let failing = try TransformCheck.rig()
        defer { failing.finish() }
        try TransformCheck.store([TransformCheck.spelling], in: failing)
        failing.textReply = { _ in (500, Data()) }
        let (plain, _, _) = try await TransformCheck.record(failing)
        _ = plain.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the failure opens review") { plain.review != nil && plain.notesOutcome != .running }
        guard let shown = plain.review else { throw VoiceFailure(message: "A failed transformation must open review") }
        try VoiceCheck.button("Copy", in: shown.view).performClick(nil)
        await plain.landingJob?.value
        try VoiceCheck.expect(VoiceCheck.copiedText(failing) == VoiceCheck.notes("Fix the header."), "Copy in review copies what review shows")
        try VoiceCheck.expect(failing.archive.saved.last?.originalNotes == nil
                              && failing.archive.saved.last?.spokenNotes == VoiceCheck.notes("Fix the header."),
                              "A failed transformation must not be kept as a transformed version")
        plain.teardown()
    }

    private static func checkMissingKeyFails() async throws {
        let rig = try TransformCheck.rig()
        defer { rig.finish() }
        let mistral = Transformation(instruction: "Shorten", provider: .mistral, model: "mistral-small-latest")
        try TransformCheck.store([TransformCheck.spelling, mistral], in: rig)
        let (app, _, _) = try await TransformCheck.record(rig)
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the failure opens review") { app.review != nil }
        try VoiceCheck.expect(app.review?.voiceStatusText == "Transformation 2 failed: no Mistral key is saved.",
                              "A row without a key must fail visibly, got \(app.review?.voiceStatusText ?? "nil")")
        try VoiceCheck.expect(app.review?.spokenText == VoiceCheck.notes("Fix the header.") && rig.textRequests.count == 1,
                              "A failed chain shows the untransformed notes")
        app.teardown()
    }

    private static func checkTransformCache() async throws {
        let rig = try TransformCheck.rig()
        defer { rig.finish() }
        try TransformCheck.store([TransformCheck.spelling], in: rig)
        let (app, _, _) = try await TransformCheck.record(rig)
        await app.openReview()
        guard let review = app.review else { throw VoiceFailure(message: "Review must open") }
        try await VoiceCheck.waitUntil("review shows transformed notes") { review.spokenText == VoiceCheck.notes("one(Fix the header.)") }
        app.setTransformations([TransformCheck.spelling, TransformCheck.bullets])
        try await VoiceCheck.waitUntil("the longer list runs") { review.spokenText == VoiceCheck.notes("two(one(Fix the header.))") }
        try VoiceCheck.expect(rig.textRequests.count == 3, "A changed list must run again")
        app.setTransformations([TransformCheck.spelling])
        try await VoiceCheck.quiet()
        try VoiceCheck.expect(rig.textRequests.count == 3 && review.spokenText == VoiceCheck.notes("one(Fix the header.)"),
                              "An unchanged list and notes must reuse the cached result")
        try VoiceCheck.button("Copy", in: review.view).performClick(nil)
        await app.landingJob?.value
        try VoiceCheck.expect(rig.textRequests.count == 3 && VoiceCheck.copiedText(rig) == VoiceCheck.notes("one(Fix the header.)"),
                              "Copy must reuse the transformed notes")
        app.teardown()
    }

    private static func checkTransformKeyChange() async throws {
        let rig = try TransformCheck.rig()
        defer { rig.finish() }
        try TransformCheck.store([TransformCheck.spelling], in: rig)
        rig.holdingText = true
        rig.textReply = { request in (200, VoiceRig.chat("with \(VoiceRig.bearer(request) ?? "")")) }
        let (app, _, _) = try await TransformCheck.record(rig)
        await app.openReview()
        try await VoiceCheck.waitUntil("the request is in flight") { rig.textRequests.count == 1 }
        rig.keys.stored[.openai] = "sk-replaced"
        app.providerKeyChanged(.openai)
        try await VoiceCheck.waitUntil("the request is resent") { rig.textRequests.count == 2 }
        rig.releaseText()
        try await VoiceCheck.waitUntil("the resend finishes") { app.notesOutcome != .running }
        try VoiceCheck.expect(rig.textCancelled == 1 && VoiceRig.bearer(rig.textRequests[1]) == "sk-replaced"
                              && app.review?.spokenText == VoiceCheck.notes("with sk-replaced"),
                              "A key change must cancel the request in flight and resend with the new key")
        app.teardown()
    }

    private static func checkTransformationsPage() throws {
        let rig = try VoiceRig(key: nil)
        defer { rig.finish() }
        let app = rig.app(voice: false)
        var page = try TransformCheck.page(app)
        try VoiceCheck.expect(SettingsCheck.shows("Transformations need a provider key.", in: page.view)
                              && (try? SettingsCheck.control("Add transformation", in: page.view)) == nil,
                              "Without a text key the page asks for one")
        try SettingsCheck.press("Open Providers", in: page.view)
        try VoiceCheck.expect(app.settings?.section == .providers, "Open Providers must open Providers")
        rig.keys.stored[.openai] = fixtureKey
        rig.keys.stored[.xai] = "xai-key"
        page = try TransformCheck.page(app)
        try SettingsCheck.press("Add transformation", in: page.view)
        guard let dialog = app.settings?.dialog else { throw VoiceFailure(message: "Add must open the dialog") }
        try VoiceCheck.expect(SettingsCheck.shows("Add transformation", in: dialog) && !dialog.save.isEnabled,
                              "A blank instruction cannot be saved")
        try VoiceCheck.expect(dialog.model.groups.map(\.title) == ["OpenAI"] && dialog.model.selection == "openai|gpt-6-luna",
                              "The model list offers only text providers with saved keys")
        dialog.type("  \n ")
        try VoiceCheck.expect(!dialog.save.isEnabled, "Whitespace is blank")
        dialog.type("Correct spelling")
        dialog.save.press()
        try VoiceCheck.expect(app.settings?.dialog == nil && app.transformations == [TransformCheck.spelling],
                              "Save must store the transformation")
        app.setTransformations([TransformCheck.spelling, Transformation(instruction: "Remove filler words", provider: .openai,
                                                                        model: "gpt-6.2-sol")])
        try SettingsCheck.press("Edit transformation 2", in: page.view)
        try VoiceCheck.expect(app.settings?.dialog?.textView.string == "Remove filler words"
                              && SettingsCheck.shows("Edit transformation", in: app.settings?.dialog ?? NSView()),
                              "Clicking a row opens the same dialog with its instruction")
        app.settings?.dialog?.cancel.press()
        guard page.rows.count == 2 else { throw VoiceFailure(message: "The list must show two rows") }
        try VoiceCheck.expect(!page.rows[0].up.isEnabled && !page.rows[1].down.isEnabled, "Ends cannot move further")
        page.rows[1].up.press()
        try VoiceCheck.expect(app.transformations.map(\.instruction) == ["Remove filler words", "Correct spelling"],
                              "Run earlier must move the row up")
        page.rows[1].model.choose("openai|gpt-6.1-terra")
        try VoiceCheck.expect(app.transformations[1].model == "gpt-6.1-terra", "The row's model choice must be stored")
        page.rows[0].delete.press()
        try VoiceCheck.expect(app.transformations.map(\.instruction) == ["Correct spelling"]
                              && app.settings?.toast.visibleText == "Deleted “Remove filler words”",
                              "Delete removes the row alone and offers Undo")
        app.settings?.toast.runUndo()
        try VoiceCheck.expect(app.transformations.map(\.instruction) == ["Remove filler words", "Correct spelling"],
                              "Undo must restore the row in place")
        rig.keys.stored[.groq] = TransformCheck.groqKey
        app.setTransformations(app.transformations + [TransformCheck.bullets])
        try VoiceCheck.expect(page.rows.count == 3 && !page.rows[2].broken, "A row with a key is not marked")
        rig.keys.stored[.groq] = nil
        app.providerKeyChanged(.groq)
        try VoiceCheck.expect(page.rows[2].broken && page.rows[2].model.shownLabel == "Key removed",
                              "A row whose provider lost its key must be marked")
        try VoiceCheck.expect(app.transformations.count == 3, "Losing a key must not drop the row")
        app.settings?.window.close()
    }

    private static func checkUnknownRows() async throws {
        let rig = try TransformCheck.rig()
        defer { rig.finish() }
        let stored = Data(#"""
            [{"instruction":"Correct spelling","provider":"openai","model":"gpt-6-luna"},
             {"instruction":"Shorten","provider":"futurelab","model":"future-1"},
             {"instruction":"Translate","provider":"openai","model":"gpt-retired"}]
            """#.utf8)
        rig.defaults.set(stored, forKey: AnnotateApp.transformationsDefaultsKey)
        let (app, _, _) = try await TransformCheck.record(rig)
        let page = try TransformCheck.page(app)
        try VoiceCheck.expect(page.rows.count == 3 && !page.rows[0].broken
                              && page.rows[1].broken && page.rows[1].model.shownLabel == "Unknown provider"
                              && page.rows[2].broken && page.rows[2].model.shownLabel == "Unknown model",
                              "Rows with an unknown provider or model must stay in the list, marked")
        app.settings?.window.close()
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the unknown row opens review") { app.review != nil }
        try VoiceCheck.expect(app.review?.voiceStatusText == "Transformation 2 failed: “futurelab” is not a provider this version knows."
                              && rig.pasteboard.pasteboardItems?.isEmpty != false,
                              "An unknown provider must fail the run visibly, got \(app.review?.voiceStatusText ?? "nil")")
        try VoiceCheck.expect(rig.defaults.data(forKey: AnnotateApp.transformationsDefaultsKey) == stored,
                              "Unknown rows must not be rewritten")
        app.teardown()
    }

    private static func checkUnreadableList() async throws {
        let rig = try TransformCheck.rig()
        defer { rig.finish() }
        let stored = Data("[{\"instruction\": 7}]".utf8)
        rig.defaults.set(stored, forKey: AnnotateApp.transformationsDefaultsKey)
        let (app, _, _) = try await TransformCheck.record(rig)
        var page = try TransformCheck.page(app)
        try VoiceCheck.expect(SettingsCheck.shows(AnnotateApp.unreadableTransformations, in: page.view)
                              && SettingsCheck.hidden(page.add), "An unreadable list must say so and offer no Add")
        app.settings?.window.close()
        _ = app.key(try VoiceCheck.enter())
        try await VoiceCheck.waitUntil("the unreadable list opens review") { app.review != nil }
        guard let review = app.review else { throw VoiceFailure(message: "Review must open") }
        try VoiceCheck.expect(review.voiceStatusText?.hasPrefix(AnnotateApp.unreadableTransformations) == true
                              && rig.textRequests.isEmpty && rig.pasteboard.pasteboardItems?.isEmpty != false,
                              "An unreadable list must fail visibly and send nothing, got \(review.voiceStatusText ?? "nil")")
        try VoiceCheck.button("Retry", in: review.view).performClick(nil)
        try VoiceCheck.expect(app.transformFailure != nil, "Retry must keep failing until the user acts")
        try VoiceCheck.expect(rig.defaults.data(forKey: AnnotateApp.transformationsDefaultsKey) == stored,
                              "An unreadable list must never be overwritten silently")
        page = try TransformCheck.page(app)
        try SettingsCheck.press("Delete all", in: page.view)
        try VoiceCheck.expect(rig.defaults.object(forKey: AnnotateApp.transformationsDefaultsKey) == nil
                              && app.transformFailure == nil && review.voiceStatusText == nil,
                              "Delete all must clear the list and the failure")
        app.settings?.window.close()
        app.teardown()
    }
}
