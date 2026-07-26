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

// MARK: - A2uiIdentifier (v1.0)

/// v1.0 catalog-entity identifier rules (UAX #31).
///
/// Component names, function names and property names must match
/// `^[\p{XID_Start}_][\p{XID_Continue}]*$`, and the `@` prefix is reserved for
/// universal system functions (e.g. `@index`). This mirrors the v1.0
/// "Catalog Entity Naming" constraints.
public enum A2uiIdentifier {
    /// True if `name` is a valid UAX #31 identifier: it begins with an
    /// `XID_Start` scalar or `_`, and every subsequent scalar is `XID_Continue`.
    public static func isValid(_ name: String) -> Bool {
        var scalars = name.unicodeScalars.makeIterator()
        guard let first = scalars.next() else { return false }        // empty is invalid
        guard first.properties.isXIDStart || first == "_" else { return false }
        while let scalar = scalars.next() {
            guard scalar.properties.isXIDContinue else { return false }
        }
        return true
    }

    /// True if `name` is a reserved system name: a leading `@` followed by a
    /// valid identifier (e.g. `@index`).
    public static func isSystemName(_ name: String) -> Bool {
        guard name.unicodeScalars.first == "@" else { return false }
        return isValid(String(name.dropFirst()))
    }

    /// True if `name` is a legal catalog entity name — either a plain UAX #31
    /// identifier or a reserved `@`-system name.
    public static func isValidCatalogEntity(_ name: String) -> Bool {
        isValid(name) || isSystemName(name)
    }
}

// MARK: - Catalog identifier self-check

extension Catalog {
    /// v1.0: Returns any component or function names in this catalog that violate
    /// the UAX #31 identifier rules (`@`-system names are permitted for functions).
    /// Empty means the catalog is name-conformant. Opt-in — call from catalog
    /// authoring/validation, not on the render hot path.
    public func invalidIdentifiers() -> [String] {
        var offenders: [String] = []
        for name in componentNames where !A2uiIdentifier.isValid(name) {
            offenders.append(name)
        }
        for name in functions.keys where !A2uiIdentifier.isValidCatalogEntity(name) {
            offenders.append(name)
        }
        return offenders
    }
}
