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
import JSONSchema
import JSONSchemaBuilder

// MARK: - Helpers

@Schemable
@ObjectOptions(.additionalProperties { false })
struct GeneratedChartProperties {
    let title: String
    let data: [Double]
    let xAxisLabel: String

    enum CodingKeys: String, CodingKey {
        case title
        case data
        case xAxisLabel = "x_axis_label"
    }
}

private func makeProcessor(
    catalogId: String = "test-catalog",
    actionHandler: ((A2uiClientAction) -> Void)? = nil
) -> MessageProcessor {
    let catalog = Catalog(id: catalogId)
    return MessageProcessor(catalogs: [catalog], actionHandler: actionHandler)
}

private func makeSchema(_ json: String) throws -> Schema {
    try Schema(instance: json)
}

private func createSurfaceMsg(
    surfaceId: String,
    catalogId: String = "test-catalog",
    sendDataModel: Bool = false
) -> A2uiMessage {
    .createSurface(CreateSurfacePayload(
        surfaceId: surfaceId,
        catalogId: catalogId,
        sendDataModel: sendDataModel
    ))
}

// MARK: - Tests

@Suite("MessageProcessor")
struct MessageProcessorTests {

    // MARK: Surface Creation

    @Test("creates surface")
    func createsSurface() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])

        let surface = processor.model.getSurface("s1")
        #expect(surface != nil)
        #expect(surface?.id == "s1")
        #expect(surface?.sendDataModel == false)
    }

    @Test("creates surface with sendDataModel enabled")
    func createsSurfaceWithSendDataModel() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1", sendDataModel: true)])

        #expect(processor.model.getSurface("s1")?.sendDataModel == true)
    }

    // MARK: getClientDataModel

    @Test("getClientDataModel filters surfaces correctly")
    func clientDataModelFilters() {
        let processor = makeProcessor()
        processor.processMessages([
            createSurfaceMsg(surfaceId: "s1", sendDataModel: true),
            createSurfaceMsg(surfaceId: "s2", sendDataModel: false),
            .updateDataModel(UpdateDataModelPayload(
                surfaceId: "s1",
                path: "/",
                value: .dictionary(["user": .string("Alice")])
            )),
            .updateDataModel(UpdateDataModelPayload(
                surfaceId: "s2",
                path: "/",
                value: .dictionary(["secret": .string("Bob")])
            )),
        ])

        let dm = processor.getClientDataModel()
        #expect(dm != nil)
        #expect(dm?.version == "v1.0")
        #expect(dm?.surfaces["s1"] != nil)
        #expect(dm?.surfaces["s2"] == nil)
    }

    @Test("getClientDataModel returns undefined if no surfaces have sendDataModel enabled")
    func clientDataModelNilWhenNoSendDataModel() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1", sendDataModel: false)])

        #expect(processor.getClientDataModel() == nil)
    }

    @Test("getClientDataModel includes latest data model values")
    func clientDataModelIncludesLatestValues() {
        let processor = makeProcessor()
        processor.processMessages([
            createSurfaceMsg(surfaceId: "form", sendDataModel: true),
            .updateDataModel(UpdateDataModelPayload(
                surfaceId: "form",
                path: "/email",
                value: .string("user@example.com")
            )),
        ])

        let dm = processor.getClientDataModel()
        #expect(dm != nil)
        #expect(dm?.surfaces["form"] != nil)
    }

    // MARK: Component Updates

    @Test("updates components on correct surface")
    func updatesComponents() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])
        processor.processMessages([
            .updateComponents(UpdateComponentsPayload(
                surfaceId: "s1",
                components: [RawComponent(id: "root", component: "Box")]
            ))
        ])

        #expect(processor.model.getSurface("s1")?.componentsModel.get("root") != nil)
    }

    @Test("updates existing components via message")
    func updatesExistingComponentProperties() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])

        processor.processMessages([
            .updateComponents(UpdateComponentsPayload(
                surfaceId: "s1",
                components: [RawComponent(id: "btn", component: "Button",
                                          properties: ["label": .string("Initial")])]
            ))
        ])

        let btn = processor.model.getSurface("s1")?.componentsModel.get("btn")
        #expect(btn?.properties["label"] == .string("Initial"))

        processor.processMessages([
            .updateComponents(UpdateComponentsPayload(
                surfaceId: "s1",
                components: [RawComponent(id: "btn", component: "Button",
                                          properties: ["label": .string("Updated")])]
            ))
        ])

        #expect(btn?.properties["label"] == .string("Updated"))
    }

    // MARK: Surface Deletion

    @Test("deletes surface")
    func deletesSurface() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])
        #expect(processor.model.getSurface("s1") != nil)

        processor.processMessages([
            .deleteSurface(DeleteSurfacePayload(surfaceId: "s1"))
        ])
        #expect(processor.model.getSurface("s1") == nil)
    }

    // MARK: Data Model Updates

    @Test("routes data model updates")
    func routesDataModelUpdates() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])

        processor.processMessages([
            .updateDataModel(UpdateDataModelPayload(
                surfaceId: "s1",
                path: "/foo",
                value: .string("bar")
            ))
        ])

        #expect(processor.model.getSurface("s1")?.dataModel.get("/foo") == .string("bar"))
    }

    // MARK: Lifecycle Listeners

    @Test("notifies lifecycle listeners")
    func lifecycleListeners() {
        let processor = makeProcessor()
        var created: SurfaceModel?
        var deletedId: String?

        let sub1 = processor.onSurfaceCreated { created = $0 }
        let sub2 = processor.onSurfaceDeleted { deletedId = $0 }

        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])
        #expect(created?.id == "s1")

        processor.processMessages([.deleteSurface(DeleteSurfacePayload(surfaceId: "s1"))])
        #expect(deletedId == "s1")

        // Verify unsubscribe stops notifications
        created = nil
        sub1.unsubscribe()
        processor.processMessages([createSurfaceMsg(surfaceId: "s2")])
        #expect(created == nil)

        sub2.unsubscribe()
    }

    // MARK: throws on message with multiple update types

    @Test("throws on message with multiple update types")
    func throwsMultipleUpdateTypes() {
        // NOTE: WebCore casts this as any under JSON's type system,
        // but Swift guarantees enum exclusivity during JSON decoding,
        // so this is caught as a decoding failure (DecodingError).
        let json = """
        {
            "version": "v1.0",
            "updateComponents": { "surfaceId": "s1", "components": [] },
            "updateDataModel": { "surfaceId": "s1", "path": "/" }
        }
        """
        #expect(throws: Error.self) {
            let _ = try JSONDecoder().decode(A2uiMessage.self, from: json.data(using: .utf8)!)
        }
    }

    // MARK: Recreate Component on Type Change

    @Test("recreates component when type changes")
    func recreatesComponentOnTypeChange() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])

        processor.processMessages([
            .updateComponents(UpdateComponentsPayload(
                surfaceId: "s1",
                components: [RawComponent(id: "comp1", component: "Button",
                                          properties: ["label": .string("Btn")])]
            ))
        ])
        #expect(processor.model.getSurface("s1")?.componentsModel.get("comp1")?.type == "Button")

        processor.processMessages([
            .updateComponents(UpdateComponentsPayload(
                surfaceId: "s1",
                components: [RawComponent(id: "comp1", component: "Label",
                                          properties: ["text": .string("Lbl")])]
            ))
        ])

        let comp = processor.model.getSurface("s1")?.componentsModel.get("comp1")
        #expect(comp?.type == "Label")
        #expect(comp?.properties["text"] == .string("Lbl"))
        #expect(comp?.properties["label"] == nil)
    }

    // MARK: Error Cases
    // Per spec §76-82, processMessages no longer throws — errors are returned in the array.

    @Test("reports error when catalog not found")
    func throwsCatalogNotFound() {
        let processor = makeProcessor()
        let errors = processor.processMessages([
            createSurfaceMsg(surfaceId: "s1", catalogId: "unknown-catalog")
        ])
        #expect(errors.count == 1)
        #expect(errors.first is A2uiStateError)
    }

    @Test("reports error when duplicate surface created")
    func throwsDuplicateSurface() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])

        let errors = processor.processMessages([createSurfaceMsg(surfaceId: "s1")])
        #expect(errors.count == 1)
        #expect(errors.first is A2uiStateError)
    }

    @Test("reports error when updating non-existent surface")
    func throwsUpdateComponentsNonExistentSurface() {
        let processor = makeProcessor()
        let errors = processor.processMessages([
            .updateComponents(UpdateComponentsPayload(surfaceId: "unknown-s", components: []))
        ])
        #expect(errors.count == 1)
        #expect(errors.first is A2uiStateError)
    }

    @Test("reports error when creating component without type")
    func throwsComponentWithoutType() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])

        let errors = processor.processMessages([
            .updateComponents(UpdateComponentsPayload(
                surfaceId: "s1",
                components: [RawComponent(id: "comp1", component: "")]
            ))
        ])
        #expect(errors.count == 1)
        #expect(errors.first is A2uiValidationError)
        #expect(processor.model.getSurface("s1")?.componentsModel.get("comp1") == nil)
    }

    @Test("throws when component is missing id")
    func throwsComponentMissingId() {
        // WebCore checks for a missing 'id' at runtime and throws A2uiValidationError.
        // In Swift, RawComponent.id is a required Codable property,
        // so a missing id produces DecodingError during JSON decoding.
        // The result is equivalent because both prevent creating the invalid component, but the error type differs.
        let json = """
        [{
            "version": "v1.0",
            "updateComponents": {
                "surfaceId": "s1",
                "components": [{ "component": "Button" }]
            }
        }]
        """
        #expect(throws: Error.self) {
            let _ = try JSONDecoder().decode([A2uiMessage].self, from: json.data(using: .utf8)!)
        }
    }

    @Test("reports error when updating data on non-existent surface")
    func throwsUpdateDataModelNonExistentSurface() {
        let processor = makeProcessor()
        let errors = processor.processMessages([
            .updateDataModel(UpdateDataModelPayload(surfaceId: "unknown-s", path: "/"))
        ])
        #expect(errors.count == 1)
        #expect(errors.first is A2uiStateError)
    }

    // MARK: Root component validation (spec §179)

    @Test("dispatches error when root component missing")
    func warnsWhenRootMissing() {
        let processor = makeProcessor()
        var receivedError: A2uiClientError?
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])

        let sub = processor.model.getSurface("s1")!.onError.subscribe { receivedError = $0 }

        processor.processMessages([
            .updateComponents(UpdateComponentsPayload(
                surfaceId: "s1",
                components: [RawComponent(id: "btn", component: "Button")]
            ))
        ])
        
        #expect(receivedError != nil)
        #expect(receivedError?.code == "VALIDATION_FAILED")
        #expect(receivedError?.path == "/updateComponents/components")
        sub.unsubscribe()
    }

    @Test("does not error when root component present")
    func noErrorWhenRootPresent() {
        let processor = makeProcessor()
        var receivedError: A2uiClientError?
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])

        let sub = processor.model.getSurface("s1")!.onError.subscribe { receivedError = $0 }

        processor.processMessages([
            .updateComponents(UpdateComponentsPayload(
                surfaceId: "s1",
                components: [RawComponent(id: "root", component: "Column")]
            ))
        ])

        #expect(receivedError == nil)
        sub.unsubscribe()
    }

    // MARK: resolvePath

    @Test("resolves paths correctly via resolvePath")
    func resolvesPaths() {
        let processor = makeProcessor()
        #expect(processor.resolvePath("/foo", contextPath: "/bar") == "/foo")
        #expect(processor.resolvePath("foo", contextPath: "/bar") == "/bar/foo")
        #expect(processor.resolvePath("foo", contextPath: "/bar/") == "/bar/foo")
        #expect(processor.resolvePath("foo") == "/foo")
    }

    // MARK: Client capabilities

    @Test("clientCapabilities omits inline catalogs by default")
    func clientCapabilitiesOmitsInlineCatalogsByDefault() throws {
        let catalog = Catalog(
            id: "custom-catalog",
            componentSchemas: ["Custom": try makeSchema(#"{"type":"object"}"#)]
        )
        let processor = MessageProcessor(catalogs: [catalog])

        let capabilities = processor.clientCapabilities

        #expect(capabilities.v10.supportedCatalogIds == ["custom-catalog"])
        #expect(capabilities.v10.inlineCatalogs == nil)
    }

    @Test("getClientCapabilities includes inline component catalogs when requested")
    func getClientCapabilitiesIncludesInlineComponentCatalogs() throws {
        let catalog = Catalog(
            id: "custom-catalog",
            componentSchemas: [
                "Custom": try makeSchema(
                    """
                    {
                      "type": "object",
                      "properties": {
                        "title": { "type": "string" },
                        "child": {
                          "description": "REF:common_types.json#/$defs/ComponentId|Child component id"
                        },
                        "noPipe": {
                          "description": "REF:common_types.json#/$defs/NoPipe"
                        },
                        "multiPipe": {
                          "description": "REF:common_types.json#/$defs/MultiPipe|First|Second"
                        },
                        "component": {
                          "const": "WrongComponent"
                        }
                      },
                      "required": ["component", "title"]
                    }
                    """
                )
            ]
        )
        let processor = MessageProcessor(catalogs: [catalog])

        let capabilities = processor.getClientCapabilities(
            options: CapabilitiesOptions(includeInlineCatalogs: true)
        )

        guard let inline = capabilities.v10.inlineCatalogs?.first,
              let custom = inline.components?["Custom"]?.dictionaryValue,
              let allOf = custom["allOf"]?.arrayValue,
              allOf.count == 2,
              let componentEnvelope = allOf[0].dictionaryValue,
              let customSchema = allOf[1].dictionaryValue,
              let properties = customSchema["properties"]?.dictionaryValue,
              let component = properties["component"]?.dictionaryValue,
              let child = properties["child"]?.dictionaryValue,
              let noPipe = properties["noPipe"]?.dictionaryValue,
              let multiPipe = properties["multiPipe"]?.dictionaryValue,
              let required = customSchema["required"]?.arrayValue
        else {
            Issue.record("expected inline component schema")
            return
        }

        #expect(inline.catalogId == "custom-catalog")
        #expect(componentEnvelope["$ref"] == .string("common_types.json#/$defs/ComponentCommon"))
        #expect(component["const"] == .string("Custom"))
        #expect(child["$ref"] == .string("common_types.json#/$defs/ComponentId"))
        #expect(child["description"] == .string("Child component id"))
        #expect(noPipe["$ref"] == .string("common_types.json#/$defs/NoPipe"))
        #expect(noPipe["description"] == nil)
        #expect(multiPipe["$ref"] == .string("common_types.json#/$defs/MultiPipe"))
        #expect(multiPipe["description"] == .string("First"))
        #expect(required == [.string("component"), .string("title")])
        #expect(required.filter { $0 == .string("component") }.count == 1)
    }

    @Test("getClientCapabilities accepts component schemas generated from Swift models")
    func getClientCapabilitiesIncludesGeneratedModelSchemas() throws {
        let catalog = Catalog(
            id: "custom-catalog",
            componentSchemas: [
                "Chart": GeneratedChartProperties.schema.definition()
            ]
        )
        let processor = MessageProcessor(catalogs: [catalog])

        let capabilities = processor.getClientCapabilities(
            options: CapabilitiesOptions(includeInlineCatalogs: true)
        )

        guard let inline = capabilities.v10.inlineCatalogs?.first,
              let chart = inline.components?["Chart"]?.dictionaryValue,
              let allOf = chart["allOf"]?.arrayValue,
              allOf.count == 2,
              let commonEnvelope = allOf[0].dictionaryValue,
              let chartSchema = allOf[1].dictionaryValue,
              let properties = chartSchema["properties"]?.dictionaryValue,
              let component = properties["component"]?.dictionaryValue,
              let title = properties["title"]?.dictionaryValue,
              let data = properties["data"]?.dictionaryValue,
              let xAxisLabel = properties["x_axis_label"]?.dictionaryValue,
              let dataItems = data["items"]?.dictionaryValue,
              let required = chartSchema["required"]?.arrayValue
        else {
            Issue.record("expected generated model schema in inline component catalog")
            return
        }

        #expect(inline.catalogId == "custom-catalog")
        #expect(commonEnvelope["$ref"] == .string("common_types.json#/$defs/ComponentCommon"))
        #expect(component["const"] == .string("Chart"))
        #expect(title["type"] == .string("string"))
        #expect(data["type"] == .string("array"))
        #expect(dataItems["type"] == .string("number"))
        #expect(xAxisLabel["type"] == .string("string"))
        #expect(chartSchema["additionalProperties"] == nil)
        #expect(required == [
            .string("component"),
            .string("title"),
            .string("data"),
            .string("x_axis_label"),
        ])
    }

    @Test("getClientCapabilities includes functions and surfaceProperties schemas when requested")
    func getClientCapabilitiesIncludesFunctionsAndSurfacePropertiesSchemas() throws {
        let catalog = Catalog(
            id: "custom-catalog",
            functions: [
                "format": { _, _, _ in .string("ok") }
            ],
            functionApis: [
                CatalogFunctionApi(
                    name: "format",
                    description: "Formats a value",
                    parameters: try makeSchema(
                        """
                        {
                          "type": "object",
                          "properties": { "value": { "type": "string" } },
                          "required": ["value"]
                        }
                        """
                    ),
                    returnType: .string,
                    callableFrom: .clientOrRemote
                )
            ],
            surfacePropertiesSchema: try makeSchema(
                """
                {
                  "type": "object",
                  "properties": {
                    "primaryColor": { "type": "string" }
                  }
                }
                """
            )
        )
        let processor = MessageProcessor(catalogs: [catalog])

        let capabilities = processor.getClientCapabilities(
            options: CapabilitiesOptions(includeInlineCatalogs: true)
        )

        // v1.0: functions is an object map keyed by name; branding is surfaceProperties.
        guard let inline = capabilities.v10.inlineCatalogs?.first,
              let function = inline.functions?["format"],
              let parameters = function.parameters.dictionaryValue,
              let surfaceProperties = inline.surfaceProperties
        else {
            Issue.record("expected inline function and surfaceProperties schemas")
            return
        }

        #expect(function.name == "format")
        #expect(function.description == "Formats a value")
        #expect(function.returnType == .string)
        #expect(function.callableFrom == .clientOrRemote)
        #expect(parameters["type"] == .string("object"))
        #expect(surfaceProperties["primaryColor"]?.dictionaryValue?["type"] == .string("string"))
    }

    // MARK: Version compatibility (v1.0 only)
    // This fork is a hard cut to A2UI v1.0: the decoder accepts only "v1.0".
    // v0.9 / v0.9.1 messages are rejected.

    @Test("rejects v0.9 version string")
    func rejectsV09Version() {
        let json = #"{"version":"v0.9","deleteSurface":{"surfaceId":"s1"}}"#
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(A2uiMessage.self, from: json.data(using: .utf8)!)
        }
    }

    @Test("rejects v0.9.1 version string")
    func rejectsV091Version() {
        let json = #"{"version":"v0.9.1","deleteSurface":{"surfaceId":"s1"}}"#
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(A2uiMessage.self, from: json.data(using: .utf8)!)
        }
    }

    @Test("accepts v1.0 version string")
    func acceptsV10Version() throws {
        let json = #"{"version":"v1.0","deleteSurface":{"surfaceId":"s1"}}"#
        let msg = try JSONDecoder().decode(A2uiMessage.self, from: json.data(using: .utf8)!)
        if case .deleteSurface(let payload) = msg {
            #expect(payload.surfaceId == "s1")
        } else {
            Issue.record("expected deleteSurface message")
        }
    }

    @Test("rejects unsupported version string")
    func rejectsUnsupportedVersion() {
        let json = #"{"version":"v0.8","deleteSurface":{"surfaceId":"s1"}}"#
        #expect(throws: Error.self) {
            let _ = try JSONDecoder().decode(A2uiMessage.self, from: json.data(using: .utf8)!)
        }
    }

    // MARK: surfaceId uniqueness (v1.0)
    // surfaceId must be globally unique; re-creating a live surface is still an error.

    @Test("allows reusing a surfaceId after the surface is deleted")
    func reusesSurfaceIdAfterDelete() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])
        processor.processMessages([.deleteSurface(DeleteSurfacePayload(surfaceId: "s1"))])
        #expect(processor.model.getSurface("s1") == nil)

        let errors = processor.processMessages([createSurfaceMsg(surfaceId: "s1")])
        #expect(errors.isEmpty)
        #expect(processor.model.getSurface("s1") != nil)
    }

    // MARK: - v1.0 New Features

    @Test("accepts surfaceProperties in createSurface (v1.0)")
    func acceptsSurfaceProperties() throws {
        let json = #"{"version":"v1.0","createSurface":{"surfaceId":"s1","catalogId":"test-catalog","surfaceProperties":{"agentDisplayName":"My Agent"}}}"#
        let msg = try JSONDecoder().decode(A2uiMessage.self, from: json.data(using: .utf8)!)
        guard case .createSurface(let payload) = msg else {
            Issue.record("expected createSurface"); return
        }
        #expect(payload.surfaceProperties != nil)
    }

    @Test("inline createSurface with components and dataModel")
    func inlineCreateSurface() throws {
        let processor = makeProcessor()
        let json = """
        {
          "version": "v1.0",
          "createSurface": {
            "surfaceId": "s1",
            "catalogId": "test-catalog",
            "dataModel": { "greeting": "Hello" },
            "components": [
              { "id": "root", "component": "Text", "text": "Hello" }
            ]
          }
        }
        """
        let msg = try JSONDecoder().decode(A2uiMessage.self, from: json.data(using: .utf8)!)
        let errors = processor.processMessages([msg])
        #expect(errors.isEmpty)
        let surface = processor.model.getSurface("s1")
        #expect(surface != nil)
        #expect(surface?.dataModel.get("/greeting") == .string("Hello"))
        #expect(surface?.componentsModel.get("root") != nil)
    }

    @Test("actionResponse message decoded correctly")
    func actionResponseDecoded() throws {
        let json = #"{"version":"v1.0","actionId":"act-1","actionResponse":{"value":"done"}}"#
        let msg = try JSONDecoder().decode(A2uiMessage.self, from: json.data(using: .utf8)!)
        guard case .actionResponse(let payload) = msg else {
            Issue.record("expected actionResponse"); return
        }
        #expect(payload.actionId == "act-1")
        #expect(payload.value == .string("done"))
    }

    @Test("callFunction message decoded correctly")
    func callFunctionDecoded() throws {
        let json = #"{"version":"v1.0","functionCallId":"fc-1","wantResponse":true,"callFunction":{"call":"add","args":{"a":1,"b":2}}}"#
        let msg = try JSONDecoder().decode(A2uiMessage.self, from: json.data(using: .utf8)!)
        guard case .callFunction(let payload) = msg else {
            Issue.record("expected callFunction"); return
        }
        #expect(payload.functionCallId == "fc-1")
        #expect(payload.wantResponse == true)
        #expect(payload.call.call == "add")
    }

    @Test("updateDataModel null value deletes key (v1.0 semantics)")
    func nullValueDeletesKey() {
        let processor = makeProcessor()
        processor.processMessages([createSurfaceMsg(surfaceId: "s1")])
        processor.processMessages([
            .updateDataModel(UpdateDataModelPayload(surfaceId: "s1", path: "/foo", value: .string("bar")))
        ])
        #expect(processor.model.getSurface("s1")?.dataModel.get("/foo") == .string("bar"))

        // Setting to explicit null should delete the key.
        processor.processMessages([
            .updateDataModel(UpdateDataModelPayload(surfaceId: "s1", path: "/foo", value: .null))
        ])
        #expect(processor.model.getSurface("s1")?.dataModel.get("/foo") == nil)
    }

    @Test("functionResponse round-trips correctly")
    func functionResponseRoundTrip() throws {
        let response = A2uiFunctionResponse(
            functionCallId: "fc-1",
            call: "add",
            value: .number(3)
        )
        let msg = A2uiClientMessage.functionResponse(response)
        let data = try JSONEncoder().encode(msg)
        let jsonString = try #require(String(data: data, encoding: .utf8))
        #expect(jsonString.contains("\"version\":\"v1.0\""))
        #expect(jsonString.contains("\"functionCallId\":\"fc-1\""))

        let decoded = try JSONDecoder().decode(A2uiClientMessage.self, from: data)
        guard case .functionResponse(let decodedFR) = decoded else {
            Issue.record("Expected .functionResponse"); return
        }
        #expect(decodedFR.functionCallId == "fc-1")
        #expect(decodedFR.call == "add")
        #expect(decodedFR.value == .number(3))
    }

    @Test("action with wantResponse and actionId")
    func actionWithWantResponse() throws {
        let action = A2uiClientAction(
            name: "submit",
            surfaceId: "s1",
            sourceComponentId: "btn1",
            timestamp: "2026-01-01T00:00:00Z",
            context: [:],
            wantResponse: true,
            actionId: "action-uuid-1"
        )
        let msg = A2uiClientMessage.action(action)
        let data = try JSONEncoder().encode(msg)
        let jsonString = try #require(String(data: data, encoding: .utf8))
        #expect(jsonString.contains("\"wantResponse\":true"))
        #expect(jsonString.contains("\"actionId\":\"action-uuid-1\""))
    }
}
