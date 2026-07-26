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
import JSONSchema

// MARK: - Catalog

/// A function schema definition stored by a catalog before it is converted to
/// the wire-format `FunctionDefinition` used by client capabilities.
public struct CatalogFunctionApi {
    public let name: String
    public let description: String?
    public let parameters: Schema
    public let returnType: FunctionCallReturnType
    /// v1.0: the execution boundary emitted into the generated `FunctionDefinition`.
    public let callableFrom: CallableFrom?

    public init(
        name: String,
        description: String? = nil,
        parameters: Schema,
        returnType: FunctionCallReturnType,
        callableFrom: CallableFrom? = nil
    ) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.returnType = returnType
        self.callableFrom = callableFrom
    }
}

/// A collection of available component type names and optional function implementations.
/// Mirrors WebCore `Catalog` in catalog/types.ts.
public final class Catalog {
    /// The unique identifier for this catalog (e.g. "basic-catalog").
    public let id: String

    /// The set of known component type names (e.g. ["Button", "Text"]).
    public let componentNames: Set<String>

    /// JSON Schemas for component properties, keyed by component name.
    public let componentSchemas: [String: Schema]

    /// Named function implementations, keyed by function name.
    public let functions: [String: FunctionInvoker]

    /// v1.0: Per-function metadata (`callableFrom`, `returnType`), keyed by function name.
    /// The v1.0 catalog models `functions` as an object map of schema objects; this is the
    /// runtime projection of the `callableFrom`/`returnType` fields the server needs the
    /// client to honour. Functions without an entry default to `.clientOnly` — a server may
    /// only invoke functions the catalog *explicitly* marks remote-callable.
    public let functionMetadata: [String: FunctionMetadata]

    /// Function schemas and return-type metadata used for inline catalog generation.
    public let functionApis: [CatalogFunctionApi]

    /// v1.0: JSON Schema for the catalog's `surfaceProperties` (replaces the v0.9
    /// `themeSchema`), used for inline catalog generation.
    public let surfacePropertiesSchema: Schema?

    /// v1.0: Optional Markdown instructions for AI agents, replacing the external `rules.txt`.
    /// Mirrors WebCore `Catalog.instructions`.
    public let instructions: String?

    /// v1.0: The execution boundary declared for `name`, or `.clientOnly` when the catalog
    /// declares no metadata for it (the safe default for `callFunction` enforcement).
    public func callableFrom(_ name: String) -> CallableFrom {
        functionMetadata[name]?.callableFrom ?? .clientOnly
    }

    /// v1.0: Whether the server may invoke `name` via a `callFunction` message.
    /// True only for functions explicitly marked `.remoteOnly` or `.clientOrRemote`.
    public func isRemotelyCallable(_ name: String) -> Bool {
        switch callableFrom(name) {
        case .remoteOnly, .clientOrRemote: return true
        case .clientOnly: return false
        }
    }

    /// A ready-to-use FunctionInvoker that delegates to this catalog's registered functions.
    /// Mirrors WebCore `Catalog.invoker`.
    public var invoker: FunctionInvoker {
        return { [weak self] name, args, ctx in
            guard let self = self else { return nil }
            guard let fn = self.functions[name] else {
                throw A2uiExpressionError("Function not found in catalog '\(self.id)': \(name)", expression: name)
            }
            return try fn(name, args, ctx)
        }
    }

    public init(
        id: String,
        componentNames: Set<String> = [],
        componentSchemas: [String: Schema] = [:],
        functions: [String: FunctionInvoker] = [:],
        functionMetadata: [String: FunctionMetadata] = [:],
        functionApis: [CatalogFunctionApi] = [],
        surfacePropertiesSchema: Schema? = nil,
        instructions: String? = nil
    ) {
        self.id = id
        self.componentNames = componentNames.union(componentSchemas.keys)
        self.componentSchemas = componentSchemas
        self.functions = functions
        self.functionMetadata = functionMetadata
        self.functionApis = functionApis
        self.surfacePropertiesSchema = surfacePropertiesSchema
        self.instructions = instructions
    }
}

// MARK: - CallableFrom (v1.0)

/// v1.0: Restricts where a catalog function may be invoked.
/// Mirrors WebCore `CallableFrom` enum.
public enum CallableFrom: String, Codable, Sendable {
    /// The function can only be called from the client (local execution).
    case clientOnly
    /// The function can only be called from the server via `callFunction`.
    case remoteOnly
    /// The function can be called from either client or server.
    case clientOrRemote
}

// MARK: - FunctionMetadata (v1.0)

/// v1.0: Runtime metadata for a catalog function — the `callableFrom` execution
/// boundary and declared `returnType` from the catalog's `functions` object map.
public struct FunctionMetadata: Sendable {
    /// Where this function may be invoked from. Defaults to `.clientOnly`.
    public let callableFrom: CallableFrom
    /// The declared return type, if the catalog specifies one.
    public let returnType: FunctionCallReturnType?

    public init(callableFrom: CallableFrom = .clientOnly, returnType: FunctionCallReturnType? = nil) {
        self.callableFrom = callableFrom
        self.returnType = returnType
    }
}
