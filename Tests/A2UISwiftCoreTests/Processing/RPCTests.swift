// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

@testable import A2UISwiftCore
import Testing
import Foundation

/// End-to-end coverage of the v1.0 bidirectional RPC surface: `callFunction`
/// execution-boundary enforcement, `functionResponse` emission, error reporting,
/// and `actionResponse` correlation. (Prior tests only exercised decode.)
@Suite("MessageProcessor v1.0 RPC")
struct RPCTests {

    /// A catalog whose three functions declare distinct execution boundaries.
    private func makeProcessor() -> MessageProcessor {
        let echo: FunctionInvoker = { _, args, _ in args["value"] ?? .null }
        let boom: FunctionInvoker = { _, _, _ in
            throw A2uiExpressionError("boom", expression: "explode")
        }
        let catalog = Catalog(
            id: "rpc-catalog",
            functions: ["localOnly": echo, "remoteEcho": echo, "explode": boom],
            functionMetadata: [
                "remoteEcho": FunctionMetadata(callableFrom: .clientOrRemote),
                "explode": FunctionMetadata(callableFrom: .remoteOnly),
                // "localOnly" has no metadata → defaults to clientOnly.
            ]
        )
        return MessageProcessor(catalogs: [catalog])
    }

    private func createSurface(_ id: String) -> A2uiMessage {
        .createSurface(CreateSurfacePayload(surfaceId: id, catalogId: "rpc-catalog"))
    }

    private func callFunction(
        _ name: String,
        id: String = "fc1",
        wantResponse: Bool = true,
        args: [String: AnyCodable] = [:]
    ) -> A2uiMessage {
        .callFunction(CallFunctionPayload(
            functionCallId: id,
            wantResponse: wantResponse,
            call: FunctionCall(call: name, args: args, returnType: .any)
        ))
    }

    // MARK: - callFunction

    @Test("remote-callable function emits a functionResponse and no error")
    func remoteCallableReturnsResponse() {
        let p = makeProcessor()
        var responses: [A2uiFunctionResponse] = []
        var errors: [A2uiClientError] = []
        p.onFunctionResponse { responses.append($0) }
        p.onError { errors.append($0) }

        p.processMessages([createSurface("s1")])
        p.processMessages([callFunction("remoteEcho", args: ["value": .string("hi")])])

        #expect(errors.isEmpty)
        #expect(responses.count == 1)
        #expect(responses.first?.functionCallId == "fc1")
        #expect(responses.first?.value == .string("hi"))
    }

    @Test("clientOnly function invoked from server is rejected (INVALID_FUNCTION_CALL)")
    func clientOnlyRejectedRemotely() {
        let p = makeProcessor()
        var responses: [A2uiFunctionResponse] = []
        var errors: [A2uiClientError] = []
        p.onFunctionResponse { responses.append($0) }
        p.onError { errors.append($0) }

        p.processMessages([createSurface("s1")])
        p.processMessages([callFunction("localOnly", args: ["value": .string("x")])])

        // Boundary violation → error, no execution, no response.
        #expect(responses.isEmpty)
        #expect(errors.count == 1)
        #expect(errors.first?.code == "INVALID_FUNCTION_CALL")
        // surfaceId XOR functionCallId: a function error carries functionCallId only.
        #expect(errors.first?.functionCallId == "fc1")
        #expect(errors.first?.surfaceId == nil)
    }

    @Test("unknown function is rejected (INVALID_FUNCTION_CALL)")
    func unknownFunctionRejected() {
        let p = makeProcessor()
        var errors: [A2uiClientError] = []
        p.onError { errors.append($0) }

        p.processMessages([createSurface("s1")])
        p.processMessages([callFunction("nope")])

        #expect(errors.count == 1)
        #expect(errors.first?.code == "INVALID_FUNCTION_CALL")
        #expect(errors.first?.functionCallId == "fc1")
    }

    @Test("execution failure emits an error, never a successful functionResponse")
    func executionFailureIsError() {
        let p = makeProcessor()
        var responses: [A2uiFunctionResponse] = []
        var errors: [A2uiClientError] = []
        p.onFunctionResponse { responses.append($0) }
        p.onError { errors.append($0) }

        p.processMessages([createSurface("s1")])
        p.processMessages([callFunction("explode")])

        // The regression this guards: a throwing function must NOT surface as a
        // functionResponse carrying the error text.
        #expect(responses.isEmpty)
        #expect(errors.count == 1)
        #expect(errors.first?.code == "FUNCTION_EXECUTION_ERROR")
        #expect(errors.first?.functionCallId == "fc1")
    }

    // MARK: - actionResponse correlation

    @Test("actionResponse routes to the issuing surface only; unknown ids are dropped")
    func actionResponseCorrelation() throws {
        let p = makeProcessor()
        p.processMessages([createSurface("s1"), createSurface("s2")])
        let s1 = try #require(p.model.getSurface("s1"))
        let s2 = try #require(p.model.getSurface("s2"))

        var mintedActionId: String?
        p.onAction { mintedActionId = $0.actionId }

        var s1Count = 0
        var s2Count = 0
        s1.onActionResponse.subscribe { _ in s1Count += 1 }
        s2.onActionResponse.subscribe { _ in s2Count += 1 }

        // wantResponse mints an actionId (actionId-iff-wantResponse invariant).
        s1.dispatchAction(name: "submit", sourceComponentId: "btn", wantResponse: true)
        let actionId = try #require(mintedActionId)

        p.processMessages([.actionResponse(ActionResponsePayload(actionId: actionId, value: .string("ok")))])
        #expect(s1Count == 1)   // delivered to the issuing surface
        #expect(s2Count == 0)   // not broadcast to others

        // An unknown actionId is dropped, not broadcast.
        p.processMessages([.actionResponse(ActionResponsePayload(actionId: "unknown", value: .string("x")))])
        #expect(s1Count == 1)
        #expect(s2Count == 0)
    }

    @Test("dispatchAction without wantResponse carries no actionId")
    func noActionIdWithoutWantResponse() {
        let p = makeProcessor()
        p.processMessages([createSurface("s1")])
        let s1 = p.model.getSurface("s1")!

        var captured: A2uiClientAction?
        p.onAction { captured = $0 }
        s1.dispatchAction(name: "tap", sourceComponentId: "btn", wantResponse: false)

        #expect(captured?.wantResponse == false)
        #expect(captured?.actionId == nil)
    }
}
