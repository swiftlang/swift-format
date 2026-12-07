//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(Rules) import SwiftFormat
import _SwiftFormatTestSupport

final class AvoidConjunctionsInSwiftTestingExpectationsTests: LintOrFormatRuleTestCase {
  func testConjunctions() {
    assertLint(
      AvoidConjunctionsInSwiftTestingExpectations.self,
      """
      @Test func f() {
        1️⃣#expect(a && b)
        2️⃣#expect(a == 1 && b != 2 && c > 3)
        3️⃣#expect((a || b) && c)
        4️⃣#expect((a && b))
        5️⃣#expect(a && b, "values match", sourceLocation: sourceLocation)
      }
      """,
      findings: [
        FindingSpec("1️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
        FindingSpec("2️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
        FindingSpec("3️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
        FindingSpec("4️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
        FindingSpec("5️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
      ]
    )
  }

  func testNonConjunctionsAreIgnored() {
    assertLint(
      AvoidConjunctionsInSwiftTestingExpectations.self,
      """
      @Test func f() {
        #expect(a || b && c)
        #expect(a && b || c)
        #expect(!(a && b))
        #expect(a && b ? c : d)
        #expect(a == 1)
        #expect(throws: MyError.self) {
          try throwingCall()
        }
        #expect(a && b) {
          doSomething()
        }
        #expect(condition: a && b)
        #require(a && b)
        XCTAssert(a && b)
      }
      """,
      findings: []
    )
  }

  func testUnknownOperatorsOutsideParenthesesAreIgnored() {
    assertLint(
      AvoidConjunctionsInSwiftTestingExpectations.self,
      """
      @Test func f() {
        #expect(a <~> b && c)
        #expect(a && b <~> c)
        1️⃣#expect((a <~> b) && c)
      }
      """,
      findings: [
        FindingSpec("1️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'")
      ]
    )
  }

  func testNestedExpectations() {
    assertLint(
      AvoidConjunctionsInSwiftTestingExpectations.self,
      """
      @Test func f() {
        #expect(throws: Never.self) {
          1️⃣#expect(a && b)
        }
      }
      """,
      findings: [
        FindingSpec("1️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'")
      ]
    )
  }

  func testEffectsAndNonStatementExpectations() {
    assertLint(
      AvoidConjunctionsInSwiftTestingExpectations.self,
      """
      @Test func f() async throws {
        try 1️⃣#expect(a() && b())
        await 2️⃣#expect(a() && b())
        3️⃣#expect(try a() && b())
        4️⃣#expect(await a() && b())
        let _ = 5️⃣#expect(a && b)
        6️⃣#expect((try a()) && b())
      }
      """,
      findings: [
        FindingSpec("1️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
        FindingSpec("2️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
        FindingSpec("3️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
        FindingSpec("4️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
        FindingSpec("5️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
        FindingSpec("6️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'"),
      ]
    )
  }

  func testTestingModuleQualifiedExpectation() {
    assertLint(
      AvoidConjunctionsInSwiftTestingExpectations.self,
      """
      @Test func f() {
        1️⃣#Testing::expect(a && b)
        #OtherModule::expect(a && b)
      }
      """,
      findings: [
        FindingSpec("1️⃣", message: "use a separate '#expect' for each condition instead of combining them with '&&'")
      ]
    )
  }
}
