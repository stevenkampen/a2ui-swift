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

@Suite("A2uiIdentifier (UAX #31)")
struct IdentifierTests {

    @Test("accepts valid UAX #31 identifiers")
    func acceptsValid() {
        #expect(A2uiIdentifier.isValid("Button"))
        #expect(A2uiIdentifier.isValid("not_equals"))
        #expect(A2uiIdentifier.isValid("greater_than"))
        #expect(A2uiIdentifier.isValid("_private"))
        #expect(A2uiIdentifier.isValid("value2"))
    }

    @Test("rejects non-conformant identifiers")
    func rejectsInvalid() {
        #expect(!A2uiIdentifier.isValid(""))            // empty
        #expect(!A2uiIdentifier.isValid("2leading"))    // starts with a digit
        #expect(!A2uiIdentifier.isValid("has space"))   // whitespace
        #expect(!A2uiIdentifier.isValid("has-hyphen"))  // '-' is not XID_Continue
        #expect(!A2uiIdentifier.isValid("@index"))      // '@' is not a plain identifier
        #expect(!A2uiIdentifier.isValid("a/b"))         // path separator
    }

    @Test("reserved @-system names")
    func systemNames() {
        #expect(A2uiIdentifier.isSystemName("@index"))
        #expect(!A2uiIdentifier.isSystemName("index"))    // no leading '@'
        #expect(!A2uiIdentifier.isSystemName("@"))         // '@' alone is not a name
        #expect(A2uiIdentifier.isValidCatalogEntity("@index"))
        #expect(A2uiIdentifier.isValidCatalogEntity("Button"))
        #expect(!A2uiIdentifier.isValidCatalogEntity("has-hyphen"))
    }

    @Test("the basic catalog is name-conformant")
    func basicCatalogConformant() {
        #expect(basicCatalog.invalidIdentifiers().isEmpty)
    }
}
