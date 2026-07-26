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

import Foundation

// MARK: - CapabilitiesOptions

/// Options for client capability generation.
public struct CapabilitiesOptions: Sendable {
    public let includeInlineCatalogs: Bool

    public init(includeInlineCatalogs: Bool = false) {
        self.includeInlineCatalogs = includeInlineCatalogs
    }
}

// MARK: - MessageProcessor

/// The central processor for A2UI server-to-client messages.
/// Owns a `SurfaceGroupModel` and routes each `A2uiMessage` to the appropriate handler.
/// Mirrors WebCore `MessageProcessor`.
public final class MessageProcessor {
    /// The root state model holding all active surfaces.
    public let model: SurfaceGroupModel

    private let catalogs: [Catalog]

    /// Creates a new message processor.
    ///
    /// - Parameters:
    ///   - catalogs: The list of available catalogs.
    ///   - actionHandler: An optional global listener for actions from all surfaces.
    public init(
        catalogs: [Catalog],
        actionHandler: ((A2uiClientAction) -> Void)? = nil
    ) {
        self.catalogs = catalogs
        self.model = SurfaceGroupModel()
        if let handler = actionHandler {
            model.onAction.subscribe(handler)
        }
    }

    // MARK: - Subscription helpers (mirrors TS onSurfaceCreated / onSurfaceDeleted)

    /// Subscribes to surface creation events.
    @discardableResult
    public func onSurfaceCreated(_ handler: @escaping (SurfaceModel) -> Void) -> Subscription {
        model.onSurfaceCreated.subscribe(handler)
    }

    /// Subscribes to surface deletion events.
    @discardableResult
    public func onSurfaceDeleted(_ handler: @escaping (String) -> Void) -> Subscription {
        model.onSurfaceDeleted.subscribe(handler)
    }

    /// Subscribes to actions dispatched from any surface — attach these to your
    /// transport as outgoing `A2uiClientMessage.action`.
    @discardableResult
    public func onAction(_ handler: @escaping (A2uiClientAction) -> Void) -> Subscription {
        model.onAction.subscribe(handler)
    }

    /// v1.0: Subscribes to `functionResponse`s produced by server-initiated
    /// `callFunction`s — send these back as `A2uiClientMessage.functionResponse`.
    @discardableResult
    public func onFunctionResponse(_ handler: @escaping (A2uiFunctionResponse) -> Void) -> Subscription {
        model.onFunctionResponse.subscribe(handler)
    }

    /// v1.0: Subscribes to client errors (surface validation + function-call errors)
    /// — send these as `A2uiClientMessage.error`.
    @discardableResult
    public func onError(_ handler: @escaping (A2uiClientError) -> Void) -> Subscription {
        model.onError.subscribe(handler)
    }

    // MARK: - Client Data Model

    /// Returns the aggregated data model for all surfaces with `sendDataModel == true`.
    /// Returns `nil` if no such surfaces exist.
    public func getClientDataModel() -> A2uiClientDataModel? {
        var surfaces: [String: AnyCodable] = [:]
        for surface in model.surfacesMap.values where surface.sendDataModel {
            surfaces[surface.id] = surface.dataModel.get("/")
        }
        guard !surfaces.isEmpty else { return nil }
        return A2uiClientDataModel(version: "v1.0", surfaces: surfaces)
    }

    /// Returns the client capabilities for this renderer, populated from the loaded catalogs.
    /// Include this value as `a2uiClientCapabilities` in transport metadata with every
    /// outgoing message, per spec §823-838.
    ///
    /// Example (in your send callback):
    /// ```swift
    /// let capabilities = processor.clientCapabilities
    /// // Attach to your A2A/HTTP transport metadata
    /// ```
    public var clientCapabilities: A2uiClientCapabilities {
        getClientCapabilities()
    }

    /// Generates the client capabilities for this renderer.
    ///
    /// When `includeInlineCatalogs` is true, the processor converts catalog
    /// component/function/theme schemas into the inline catalog payload defined
    /// by the spec. Per spec, callers should only request inline catalogs when
    /// the agent has advertised `acceptsInlineCatalogs: true`.
    public func getClientCapabilities(
        options: CapabilitiesOptions = CapabilitiesOptions()
    ) -> A2uiClientCapabilities {
        A2uiClientCapabilities.make(
            from: catalogs,
            inlineCatalogs: options.includeInlineCatalogs
                ? catalogs.map(generateInlineCatalog)
                : nil
        )
    }

    private func generateInlineCatalog(_ catalog: Catalog) -> InlineCatalog {
        let components = catalog.componentSchemas.reduce(into: [String: AnyCodable]()) { result, pair in
            result[pair.key] = makeInlineComponentSchema(
                name: pair.key,
                propertiesSchema: processRefs(pair.value.anyCodableSchema)
            )
        }

        // v1.0: `functions` is an object map keyed by name, and each definition
        // carries its `callableFrom` execution boundary.
        let functions = catalog.functionApis.reduce(into: [String: FunctionDefinition]()) { result, api in
            result[api.name] = FunctionDefinition(
                name: api.name,
                description: api.description,
                parameters: processRefs(api.parameters.anyCodableSchema),
                returnType: api.returnType,
                callableFrom: api.callableFrom
            )
        }

        // v1.0: branding schema is emitted as `surfaceProperties` (replaces `theme`).
        let surfaceProperties = catalog.surfacePropertiesSchema
            .map { processRefs($0.anyCodableSchema) }
            .flatMap { $0.dictionaryValue?["properties"]?.dictionaryValue }

        return InlineCatalog(
            catalogId: catalog.id,
            components: components.isEmpty ? nil : components,
            functions: functions.isEmpty ? nil : functions,
            surfaceProperties: surfaceProperties
        )
    }

    private func makeInlineComponentSchema(name: String, propertiesSchema: AnyCodable) -> AnyCodable {
        let schema = propertiesSchema.dictionaryValue ?? [:]
        let required = schema["required"]?.arrayValue ?? []
        let properties = schema["properties"]?.dictionaryValue ?? [:]
        let userRequired = required.filter { $0.stringValue != "component" }

        return .dictionary([
            "allOf": .array([
                .dictionary(["$ref": .string("common_types.json#/$defs/ComponentCommon")]),
                .dictionary([
                    "properties": .dictionary(
                        properties.merging(["component": .dictionary(["const": .string(name)])]) { _, generated in
                            generated
                        }
                    ),
                    "required": .array([.string("component")] + userRequired),
                ]),
            ]),
        ])
    }

    private func processRefs(_ node: AnyCodable) -> AnyCodable {
        switch node {
        case .dictionary(let dictionary):
            if let description = dictionary["description"]?.stringValue,
               description.hasPrefix("REF:") {
                let raw = String(description.dropFirst(4))
                let parts = raw.split(separator: "|", omittingEmptySubsequences: false)
                var result: [String: AnyCodable] = [
                    "$ref": .string(String(parts.first ?? ""))
                ]
                if parts.count > 1, !parts[1].isEmpty {
                    result["description"] = .string(String(parts[1]))
                }
                return .dictionary(result)
            }
            return .dictionary(dictionary.mapValues(processRefs))
        case .array(let array):
            return .array(array.map(processRefs))
        default:
            return node
        }
    }

    // MARK: - Path Resolution

    /// Resolves a path relative to an optional context path.
    /// Absolute paths pass through unchanged; relative paths are joined with contextPath.
    /// Mirrors WebCore `resolvePath(path, contextPath?)`.
    public func resolvePath(_ path: String, contextPath: String? = nil) -> String {
        if path.hasPrefix("/") { return path }
        if let context = contextPath {
            let base = context.hasSuffix("/") ? context : "\(context)/"
            return "\(base)\(path)"
        }
        return "/\(path)"
    }

    // MARK: - Message Processing

    /// Processes a list of A2UI server-to-client messages in order.
    /// Per spec §76-82: if one message fails, logs the error and continues with the rest.
    /// Returns any errors that occurred during processing (empty if all succeeded).
    @discardableResult
    public func processMessages(_ messages: [A2uiMessage]) -> [Error] {
        var errors: [Error] = []
        for message in messages {
            do {
                try processMessage(message)
            } catch {
                errors.append(error)
            }
        }
        return errors
    }

    private func processMessage(_ message: A2uiMessage) throws {
        switch message {
        case .createSurface(let payload):
            try processCreateSurface(payload)
        case .updateComponents(let payload):
            try processUpdateComponents(payload)
        case .updateDataModel(let payload):
            try processUpdateDataModel(payload)
        case .deleteSurface(let payload):
            processDeleteSurface(payload)
        case .callFunction(let payload):
            try processCallFunction(payload)
        case .actionResponse(let payload):
            processActionResponse(payload)
        }
    }

    // MARK: - Handlers

    private func processCreateSurface(_ payload: CreateSurfacePayload) throws {
        guard let catalog = catalogs.first(where: { $0.id == payload.catalogId }) else {
            throw A2uiStateError("Catalog not found: \(payload.catalogId)")
        }

        if model.getSurface(payload.surfaceId) != nil {
            throw A2uiStateError("Surface \(payload.surfaceId) already exists.")
        }

        let surface = SurfaceModel(
            id: payload.surfaceId,
            catalog: catalog,
            surfaceProperties: payload.surfaceProperties,
            sendDataModel: payload.sendDataModel
        )
        model.addSurface(surface)

        // v1.0: inline createSurface — apply initial dataModel before components
        // so that data bindings in components can resolve during tree construction.
        if let initialData = payload.dataModel {
            try surface.dataModel.set("/", value: initialData)
        }

        // v1.0: inline createSurface — apply initial components.
        if let components = payload.components, !components.isEmpty {
            try processUpdateComponents(UpdateComponentsPayload(
                surfaceId: payload.surfaceId,
                components: components
            ))
        }
    }

    private func processDeleteSurface(_ payload: DeleteSurfacePayload) {
        model.deleteSurface(payload.surfaceId)
    }

    private func processUpdateComponents(_ payload: UpdateComponentsPayload) throws {
        guard let surface = model.getSurface(payload.surfaceId) else {
            throw A2uiStateError("Surface not found for message: \(payload.surfaceId)")
        }

        for rawComp in payload.components {
            let id = rawComp.id
            let componentType = rawComp.component
            let properties = rawComp.properties

            if let existing = surface.componentsModel.get(id) {
                if !componentType.isEmpty && componentType != existing.type {
                    // Type changed — remove old, create new
                    surface.componentsModel.removeComponent(id)
                    let newComp = ComponentModel(id: id, type: componentType, properties: properties)
                    try surface.componentsModel.addComponent(newComp)
                } else {
                    // Same type — update properties
                    existing.properties = properties
                }
            } else {
                // New component
                if componentType.isEmpty {
                    throw A2uiValidationError("Cannot create component \(id) without a type.")
                }
                let newComp = ComponentModel(id: id, type: componentType, properties: properties)
                try surface.componentsModel.addComponent(newComp)
            }
        }

        // Per spec §179: warn if surface has components but no root yet.
        // Root may arrive in a later message, so this is a warning only (not an error).
        if surface.componentsModel.get("root") == nil {
            surface.dispatchError(
                code: "VALIDATION_FAILED",
                message: "Surface '\(payload.surfaceId)' has no root component yet. Rendering will be deferred until a component with id=\"root\" is received.",
                path: "/updateComponents/components"
            )
        }
    }

    private func processUpdateDataModel(_ payload: UpdateDataModelPayload) throws {
        guard let surface = model.getSurface(payload.surfaceId) else {
            throw A2uiStateError("Surface not found for message: \(payload.surfaceId)")
        }

        let path = payload.path ?? "/"
        try surface.dataModel.set(path, value: payload.value)
    }

    // MARK: - v1.0 Handlers

    /// v1.0: Processes a server-initiated function call.
    /// Looks up the function in the catalog, executes it, and emits a `functionResponse`
    /// if `wantResponse` is true.
    /// Rejects calls to unregistered functions with an error.
    private func processCallFunction(_ payload: CallFunctionPayload) throws {
        let functionName = payload.call.call

        // Find the catalog that declares this function.
        guard let catalog = catalogs.first(where: { $0.functions[functionName] != nil }),
              let fn = catalog.functions[functionName] else {
            // Unknown function → INVALID_FUNCTION_CALL. Not tied to a surface, so the
            // error carries `functionCallId` (surfaceId XOR functionCallId).
            model.emitError(A2uiClientError(
                code: "INVALID_FUNCTION_CALL",
                message: "Function '\(functionName)' not found in any loaded catalog.",
                functionCallId: payload.functionCallId
            ))
            return
        }

        // v1.0 execution-boundary enforcement: a server may only invoke functions the
        // catalog explicitly marks remote-callable (`remoteOnly` / `clientOrRemote`).
        guard catalog.isRemotelyCallable(functionName) else {
            model.emitError(A2uiClientError(
                code: "INVALID_FUNCTION_CALL",
                message: "Function '\(functionName)' is not callable from the server "
                    + "(callableFrom: \(catalog.callableFrom(functionName).rawValue)).",
                functionCallId: payload.functionCallId
            ))
            return
        }

        // Remote calls have no inherent surface binding; the first surface's context is
        // used as a best-effort execution environment when one exists.
        guard let surface = model.surfacesMap.values.first else {
            model.emitError(A2uiClientError(
                code: "FUNCTION_EXECUTION_ERROR",
                message: "No surface available to execute remote function '\(functionName)'.",
                functionCallId: payload.functionCallId
            ))
            return
        }
        let context = DataContext(surface: surface, path: "/")

        do {
            let result = try fn(functionName, payload.call.args, context)
            if payload.wantResponse {
                model.emitFunctionResponse(A2uiFunctionResponse(
                    functionCallId: payload.functionCallId,
                    call: functionName,
                    value: result ?? .null
                ))
            }
        } catch {
            // Execution failure is reported as a client `error`, never as a
            // "successful" functionResponse carrying the error text.
            model.emitError(A2uiClientError(
                code: "FUNCTION_EXECUTION_ERROR",
                message: "Error executing function '\(functionName)': \(error.localizedDescription)",
                functionCallId: payload.functionCallId
            ))
        }
    }

    /// v1.0: Routes an `actionResponse` to the surface that issued the originating
    /// action, matched by `actionId` via the group's pending-action registry.
    /// Unmatched responses are dropped (not broadcast).
    private func processActionResponse(_ payload: ActionResponsePayload) {
        if !model.routeActionResponse(payload) {
            NSLog("[A2UI] Dropping actionResponse for unknown actionId '\(payload.actionId)'.")
        }
    }
}
