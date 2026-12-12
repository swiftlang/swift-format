//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(Rules) import SwiftFormat
import _SwiftFormatTestSupport

final class OmitReturnsTests: LintOrFormatRuleTestCase {
  func testOmitReturnInFunction() {
    assertFormatting(
      OmitExplicitReturns.self,
      input: """
          func test() -> Bool {
            1️⃣return false
          }
        """,
      expected: """
          func test() -> Bool {
            false
          }
        """,
      findings: [
        FindingSpec("1️⃣", message: "'return' can be omitted because body consists of a single expression")
      ]
    )
  }

  func testOmitReturnWithExpressionOnNextLine() {
    assertFormatting(
      OmitExplicitReturns.self,
      input: """
          var description: String {
            1️⃣return
              "a long string literal"
          }
          func test() -> Int {
            2️⃣return
              // A comment.
              1 + 2
          }
        """,
      expected: """
          var description: String {
            "a long string literal"
          }
          func test() -> Int {
            // A comment.
              1 + 2
          }
        """,
      findings: [
        FindingSpec("1️⃣", message: "'return' can be omitted because body consists of a single expression"),
        FindingSpec("2️⃣", message: "'return' can be omitted because body consists of a single expression"),
      ]
    )
  }

  func testOmitReturnInClosure() {
    assertFormatting(
      OmitExplicitReturns.self,
      input: """
          vals.filter {
            1️⃣return $0.count == 1
          }
        """,
      expected: """
          vals.filter {
            $0.count == 1
          }
        """,
      findings: [
        FindingSpec("1️⃣", message: "'return' can be omitted because body consists of a single expression")
      ]
    )
  }

  func testOmitReturnInSubscript() {
    assertFormatting(
      OmitExplicitReturns.self,
      input: """
          struct Test {
            subscript(x: Int) -> Bool {
              1️⃣return false
            }
          }

          struct Test {
            subscript(x: Int) -> Bool {
              get {
                2️⃣return false
              }
              set { }
            }
          }
        """,
      expected: """
          struct Test {
            subscript(x: Int) -> Bool {
              false
            }
          }

          struct Test {
            subscript(x: Int) -> Bool {
              get {
                false
              }
              set { }
            }
          }
        """,
      findings: [
        FindingSpec("1️⃣", message: "'return' can be omitted because body consists of a single expression"),
        FindingSpec("2️⃣", message: "'return' can be omitted because body consists of a single expression"),
      ]
    )
  }

  func testOmitReturnInComputedVars() {
    assertFormatting(
      OmitExplicitReturns.self,
      input: """
          var x: Int {
            1️⃣return 42
          }

          struct Test {
            var x: Int {
              get {
                2️⃣return 42
              }
              set { }
            }
          }
        """,
      expected: """
          var x: Int {
            42
          }

          struct Test {
            var x: Int {
              get {
                42
              }
              set { }
            }
          }
        """,
      findings: [
        FindingSpec("1️⃣", message: "'return' can be omitted because body consists of a single expression"),
        FindingSpec("2️⃣", message: "'return' can be omitted because body consists of a single expression"),
      ]
    )
  }

  func testInVariableBindings() {
    assertFormatting(
      OmitExplicitReturns.self,
      input: """
          var f = l.filter { 1️⃣return $0.a != o }
          var bar = l.filter {
            2️⃣return $0.a != o
          }
        """,
      expected: """
          var f = l.filter { $0.a != o }
          var bar = l.filter {
            $0.a != o
          }
        """,
      findings: [
        FindingSpec("1️⃣", message: "'return' can be omitted because body consists of a single expression"),
        FindingSpec("2️⃣", message: "'return' can be omitted because body consists of a single expression"),
      ]
    )
  }

  func testInVariableBindingWithTrailingTrivia() {
    assertFormatting(
      OmitExplicitReturns.self,
      input: """
          var f = l.filter {
            1️⃣return $0.a != o // comment
          }
        """,
      expected: """
          var f = l.filter {
            $0.a != o // comment
          }
        """,
      findings: [
        FindingSpec("1️⃣", message: "'return' can be omitted because body consists of a single expression")
      ]
    )
  }

}
