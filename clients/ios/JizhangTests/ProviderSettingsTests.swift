import XCTest
@testable import Jizhang

final class ProviderSettingsTests: XCTestCase {
    private func configuration(configured: Bool = true, enabled: Bool = true, hasSecret: Bool = true,
                               model: String = "example-chat", mode: String = "chat-completions",
                               template: Any = NSNull(), timeout: Int = 20_000) throws -> ProviderConfiguration {
        let object: [String: Any] = [
            "configured": configured, "enabled": enabled, "encryptionKeyConfigured": true, "hasSecret": hasSecret,
            "mode": mode, "name": "Saved provider", "url": "https://example.com/gateway/v1/chat/completions?route=one",
            "method": "POST", "model": model, "timeoutMs": timeout, "headers": ["x-route": "one"],
            "auth": ["kind": "bearer"], "bodyTemplate": template, "responsePath": "choices[0].message.content", "updatedAt": 1_000
        ]
        return try JSONDecoder().decode(ProviderConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testBasicEditOmitsSecretAndRedactedTemplate() throws {
        let saved = try configuration()
        var draft = ProviderDraft(saved)
        draft.model = "another-model"
        let body = try draft.payload(saved: saved)
        XCTAssertEqual(body["model"].stringValue, "another-model")
        XCTAssertNil(body.objectValue?["secret"])
        XCTAssertNil(body.objectValue?["bodyTemplate"])
        XCTAssertNil(body.objectValue?["headers"])
        XCTAssertNil(body.objectValue?["auth"])
        XCTAssertNil(body.objectValue?["responsePath"])
    }

    func testBasicEditPreservesReadableCustomTemplate() throws {
        let saved = try configuration(mode: "custom", template: "{\"input\":\"{{input}}\"}")
        var draft = ProviderDraft(saved)
        draft.model = "new-custom-model"
        let body = try draft.payload(saved: saved)
        XCTAssertNil(body.objectValue?["bodyTemplate"])
        XCTAssertNil(body.objectValue?["mode"])
    }

    func testBootstrapExplicitlySavesDisabledConnectionWithoutModel() throws {
        let saved = try configuration(configured: false, enabled: false, hasSecret: false, model: "")
        var draft = ProviderDraft(saved)
        draft.url = "https://example.com"
        draft.secret = "new-key"
        draft.enabled = true
        let body = try draft.payload(saved: saved, forceEnabled: false)
        XCTAssertEqual(body["enabled"].boolValue, false)
        XCTAssertEqual(body["model"].stringValue, "")
        XCTAssertEqual(body["url"].stringValue, "https://example.com/v1/chat/completions")
        XCTAssertEqual(body["secret"].stringValue, "new-key")
    }

    func testEnabledConfigurationRequiresModelAndCredential() throws {
        let saved = try configuration(configured: false, enabled: false, hasSecret: false, model: "")
        var draft = ProviderDraft(saved); draft.enabled = true
        XCTAssertThrowsError(try draft.payload(saved: saved)) { XCTAssertEqual($0 as? ProviderValidationError, .model) }
        draft.model = "test-model"
        XCTAssertThrowsError(try draft.payload(saved: saved)) { XCTAssertEqual($0 as? ProviderValidationError, .secret) }
    }

    func testExplicitKeyClearDoesNotAccidentallyReenableCredentialedProvider() throws {
        let saved = try configuration()
        var draft = ProviderDraft(saved); draft.clearSecret = true
        XCTAssertThrowsError(try draft.payload(saved: saved))
        draft.enabled = false
        let body = try draft.payload(saved: saved)
        XCTAssertEqual(body["clearSecret"].boolValue, true)
        XCTAssertNil(body.objectValue?["secret"])
    }

    func testRootAndVersionPathNormalizeWithoutLosingQueryOrPrefix() throws {
        XCTAssertEqual(try ProviderDraft.normalizedURL(" https://example.com?route=x ", mode: "chat-completions"), "https://example.com/v1/chat/completions?route=x")
        XCTAssertEqual(try ProviderDraft.normalizedURL("https://example.com/gateway/v1/", mode: "responses"), "https://example.com/gateway/v1/responses")
        XCTAssertEqual(try ProviderDraft.normalizedURL("https://example.com/custom/complete?x=1", mode: "chat-completions"), "https://example.com/custom/complete?x=1")
    }

    func testCustomURLIsNotRewrittenAndCredentialURLsAreRejected() throws {
        XCTAssertEqual(try ProviderDraft.normalizedURL("https://example.com/v1?route=x", mode: "custom"), "https://example.com/v1?route=x")
        XCTAssertThrowsError(try ProviderDraft.normalizedURL("https://user:password@example.com", mode: "chat-completions"))
        XCTAssertThrowsError(try ProviderDraft.normalizedURL("https://example.com/#fragment", mode: "chat-completions"))
    }

    func testTemplateURLSurvivesAnUnrelatedBasicEdit() throws {
        let saved = try configuration(mode: "custom", template: "{\"input\":\"{{input}}\"}")
        var draft = ProviderDraft(saved)
        draft.url = "https://example.com/run?model={{model}}&input={{input}}&route=a%2Fb"
        draft.model = "replacement-model"
        XCTAssertEqual(try draft.payload(saved: saved)["url"].stringValue, draft.url)
        XCTAssertEqual(try ProviderDraft.normalizedURL("https://example.com/v1?model={{model}}", mode: "responses"),
                       "https://example.com/v1/responses?model={{model}}")
    }

    func testModelOnlyEditDoesNotInvalidateSavedConnection() throws {
        let saved = ProviderDraft(try configuration())
        var draft = saved; draft.model = "new-model"
        XCTAssertTrue(draft.hasSameConnection(as: saved))
        draft.secret = "replacement"
        XCTAssertFalse(draft.hasSameConnection(as: saved))
    }

    func testModeChangeUpdatesOnlyRecognizedDefaults() throws {
        var draft = ProviderDraft(try configuration())
        draft.mode = "responses"; draft.applyModeDefaults(from: "chat-completions")
        XCTAssertEqual(draft.url, "https://example.com/gateway/v1/responses?route=one")
        XCTAssertEqual(draft.responsePath, "output_text")
        draft.responsePath = "my.custom.path"
        draft.mode = "chat-completions"; draft.applyModeDefaults(from: "responses")
        XCTAssertEqual(draft.responsePath, "my.custom.path")
    }

    func testAnthropicRootAndVersionPathsPreserveQueriesAndTemplates() throws {
        XCTAssertEqual(try ProviderDraft.normalizedURL("https://api.anthropic.com", mode: "anthropic"), "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(try ProviderDraft.normalizedURL("https://example.com/gateway/v1/?route={{model}}", mode: "anthropic"), "https://example.com/gateway/v1/messages?route={{model}}")
        XCTAssertEqual(try ProviderDraft.normalizedURL("https://example.com/custom?x=1", mode: "anthropic"), "https://example.com/custom?x=1")
    }

    func testAnthropicModeChangesRecognizedDefaultsAndKeepsTheStoredSecret() throws {
        let saved = try configuration()
        var draft = ProviderDraft(saved)
        draft.mode = "anthropic"; draft.applyModeDefaults(from: "chat-completions")
        XCTAssertEqual(draft.url, "https://example.com/gateway/v1/messages?route=one")
        XCTAssertEqual(draft.responsePath, "content[0].text")
        XCTAssertEqual(draft.authKind, "header")
        XCTAssertEqual(draft.headerName, "x-api-key")
        let body = try draft.payload(saved: saved)
        XCTAssertEqual(body["mode"].stringValue, "anthropic")
        XCTAssertEqual(body["auth"]["headerName"].stringValue, "x-api-key")
        XCTAssertNil(body.objectValue?["secret"])
        XCTAssertNil(body.objectValue?["bodyTemplate"])
        XCTAssertNil(body.objectValue?["headers"])
        draft.mode = "responses"; draft.applyModeDefaults(from: "anthropic")
        XCTAssertEqual(draft.url, "https://example.com/gateway/v1/responses?route=one")
        XCTAssertEqual(draft.responsePath, "output_text")
        XCTAssertEqual(draft.authKind, "bearer")
        XCTAssertTrue(draft.headerName.isEmpty)
    }

    func testProtocolSwitchPreservesExplicitGatewayAndAuthenticationOverrides() throws {
        var draft = ProviderDraft(try configuration())
        draft.url = "https://example.com/inference?route=one"
        draft.responsePath = "gateway.answer"
        draft.authKind = "header"; draft.headerName = "x-gateway-token"
        draft.mode = "anthropic"; draft.applyModeDefaults(from: "chat-completions")
        XCTAssertEqual(draft.url, "https://example.com/inference?route=one")
        XCTAssertEqual(draft.responsePath, "gateway.answer")
        XCTAssertEqual(draft.headerName, "x-gateway-token")
        draft.mode = "responses"; draft.applyModeDefaults(from: "anthropic")
        XCTAssertEqual(draft.authKind, "header")
        XCTAssertEqual(draft.headerName, "x-gateway-token")
    }

    func testAnthropicSwitchRecognizesTrailingSlashAndCaseInsensitiveKeyHeader() throws {
        var draft = ProviderDraft(try configuration())
        draft.mode = "anthropic"; draft.url = "https://example.com/proxy/v1/messages/?route=one"
        draft.authKind = "header"; draft.headerName = "X-API-Key"; draft.responsePath = "content[0].text"
        draft.mode = "chat-completions"; draft.applyModeDefaults(from: "anthropic")
        XCTAssertEqual(draft.url, "https://example.com/proxy/v1/chat/completions?route=one")
        XCTAssertEqual(draft.authKind, "bearer")
        XCTAssertEqual(draft.responsePath, "choices[0].message.content")
    }

    func testExistingMillisecondTimeoutIsPreservedUntilEdited() throws {
        let saved = try configuration(timeout: 20_500)
        var draft = ProviderDraft(saved)
        XCTAssertNil(try draft.payload(saved: saved).objectValue?["timeoutMs"])
        draft.timeoutSeconds = "30.25"
        XCTAssertEqual(try draft.payload(saved: saved)["timeoutMs"].intValue, 30_250)
        draft.timeoutSeconds = "30.2501"
        XCTAssertThrowsError(try draft.payload(saved: saved))
    }

    func testInvalidHeaderObjectFailsWithoutARequest() throws {
        let saved = try configuration()
        var draft = ProviderDraft(saved); draft.headersText = "{\"x-route\":123}"
        XCTAssertThrowsError(try draft.payload(saved: saved)) { XCTAssertEqual($0 as? ProviderValidationError, .headers) }
    }

    func testModelListDeduplicatesAndRejectsMalformedIDs() throws {
        let models = try ProviderModelList.validated([.init(id: " model-a "), .init(id: "model-a"), .init(id: "model-b")])
        XCTAssertEqual(models.map(\.id), ["model-a", "model-b"])
        XCTAssertThrowsError(try ProviderModelList.validated([.init(id: "bad\nmodel")]))
        XCTAssertThrowsError(try ProviderModelList.validated([.init(id: "")]))
    }
}
