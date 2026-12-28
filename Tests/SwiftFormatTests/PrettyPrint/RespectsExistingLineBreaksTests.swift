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

import SwiftFormat

/// Basic checks and regression tests for the `respectsExistingLineBreaks` configuration setting
/// in both true and false states.
final class RespectsExistingLineBreaksTests: PrettyPrintTestCase {
  func testExpressions() {
    let input =
      """
      a = b + c
        + d
        + e + f + g
        + h + i
      """

    let expectedRespecting =
      """
      a =
        b + c
        + d
        + e + f
        + g
        + h + i

      """

    assertPrettyPrintEqual(
      input: input,
      expected: expectedRespecting,
      linelength: 12,
      configuration: configuration(respectingExistingLineBreaks: true)
    )

    let expectedNotRespecting =
      """
      a =
        b + c + d + e + f + g
        + h + i

      """

    assertPrettyPrintEqual(
      input: input,
      expected: expectedNotRespecting,
      linelength: 25,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testCodeBlocksAndMemberDecls() {
    let input =
      """
      import Module
      import Other

      struct FitsOnOneLine {
        var x: Int
      }

      struct Foo {
        var storedProperty: Int =
          100
        var readOnlyProperty: Int {
          return
            200
        }
        var readWriteProperty: Int {
          get {
            return
              somethingElse
          }
          set {
            somethingElse =
              newValue
          }
        }

        func oneLiner() -> Int {
          return 500
        }
        func someFunction(
          x: Int
        ) {
          foo(x)
          bar(x)
        }
      }
      """

    // No changes expected when respecting existing newlines.
    assertPrettyPrintEqual(
      input: input,
      expected: input + "\n",
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: true)
    )

    let expectedNotRespecting =
      """
      import Module
      import Other

      struct FitsOnOneLine { var x: Int }

      struct Foo {
        var storedProperty: Int = 100
        var readOnlyProperty: Int { return 200 }
        var readWriteProperty: Int {
          get { return somethingElse }
          set { somethingElse = newValue }
        }

        func oneLiner() -> Int { return 500 }
        func someFunction(x: Int) {
          foo(x)
          bar(x)
        }
      }

      """

    assertPrettyPrintEqual(
      input: input,
      expected: expectedNotRespecting,
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testSemicolons() {
    let input =
      """
      foo(); bar();
      baz();

      struct Foo {
        var a: Int; var b: Int;
        var c: Int;
      }
      """

    // When respecting newlines, we should leave semicolon-delimited statements and declarations on
    // the same line if they were originally like that and likewise preserve newlines after
    // semicolons if present.
    assertPrettyPrintEqual(
      input: input,
      expected: input + "\n",
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: true)
    )

    let expectedNotRespecting =
      """
      foo();
      bar();
      baz();

      struct Foo {
        var a: Int;
        var b: Int;
        var c: Int;
      }

      """

    // When not respecting newlines every semicolon-delimited statement or declaration should end up
    // on its own line.
    assertPrettyPrintEqual(
      input: input,
      expected: expectedNotRespecting,
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testInvalidBreaksAreAlwaysRejected() {
    // Verify that newlines in places where a break would not be allowed are removed, regardless of
    // the configuration setting.
    let input =
      """
      func foo
        (bar
          : Int) ->
        Int {
        return bar * 2
      }
      """

    let expectedRespecting =
      """
      func foo(bar: Int) -> Int {
        return bar * 2
      }

      """

    assertPrettyPrintEqual(
      input: input,
      expected: expectedRespecting,
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: true)
    )

    let expectedNotRespecting =
      """
      func foo(bar: Int) -> Int { return bar * 2 }

      """

    assertPrettyPrintEqual(
      input: input,
      expected: expectedNotRespecting,
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testBlockCommentAtStartOfFileKeepsRequiredLineBreak() {
    let input =
      """
      /*
       Lorem ipsum dolor sit amet, consectetur adipiscing elit.
       In sed feugiat risus, eget feugiat nibh.
       */
      final class Repro {
        func foo() -> Int { return 0 }

        func bar() -> Int { return 0 }
      }

      """

    assertPrettyPrintEqual(
      input: input,
      expected: input,
      linelength: 100,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testBlockCommentAtStartOfLineKeepsRequiredLineBreak() {
    let input =
      """
      import Foundation

      /*
       Lorem ipsum dolor sit amet, consectetur adipiscing elit.
       In sed feugiat risus, eget feugiat nibh.
       */
      final class Repro {
        func foo() -> Int { return 0 }

        func bar() -> Int { return 0 }
      }

      """

    assertPrettyPrintEqual(
      input: input,
      expected: input,
      linelength: 100,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testIndentedBlockCommentBeforeNestedDeclarationKeepsRequiredLineBreak() {
    let input =
      """
      struct Foo {
        /*
        Lorem ipsum dolor sit amet, consectetur adipiscing elit.
        In sed feugiat risus, eget feugiat nibh.
        */
        struct Bar {}
      }

      """

    assertPrettyPrintEqual(
      input: input,
      expected: input,
      linelength: 100,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testLineCommentAtEndOfFunctionKeepsRequiredLineBreak() {
    let input =
      """
      func foo() {
        bar()
        // Comment
      }

      """

    assertPrettyPrintEqual(
      input: input,
      expected: input,
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testLineCommentAtEndOfMembersKeepsRequiredLineBreak() {
    let input =
      """
      struct Foo {
        var bar = 1
        // Comment
      }

      struct Baz {
        func quux() {}
        /// Doc comment
      }

      """

    assertPrettyPrintEqual(
      input: input,
      expected: input,
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testLineCommentAtEndOfArrayKeepsRequiredLineBreak() {
    let input =
      """
      let foo = [
        1, 2,
        // Comment
      ]

      """

    assertPrettyPrintEqual(
      input: input,
      expected: input,
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testLineCommentWithinExpressionKeepsRequiredLineBreak() {
    let input =
      """
      let foo =
        // First line
        // Second line
        bar
        // Comment
        + baz

      """

    assertPrettyPrintEqual(
      input: input,
      expected: input,
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testLineCommentIndentedWithNonBreakingSpacesKeepsRequiredLineBreak() {
    let input =
      """
      func foo() {
        bar()
      \u{a0}\u{a0}// Comment
      }

      """

    let expected =
      """
      func foo() {
        bar()
        // Comment
      }

      """

    assertPrettyPrintEqual(
      input: input,
      expected: expected,
      linelength: 80,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  func testIfConfigKeepsRequiredLineBreakAfterEndif() {
    let input =
      """
      #if FLAG
      @frozen
      #endif
      struct S {}

      switch x {
      #if A
      case 1: f()
      #endif
      #if B
      case 2: g()
      #endif
      }

      let x =
        base
        #if FLAG
        .foo()
        #endif
        .bar()

      """

    let expected =
      """
      #if FLAG
        @frozen
      #endif
      struct S {}

      switch x { #if A
        case 1: f()
      #endif
      #if B
        case 2: g()
      #endif
      }

      let x = base
        #if FLAG
          .foo()
        #endif
        .bar()

      """

    assertPrettyPrintEqual(
      input: input,
      expected: expected,
      linelength: 100,
      configuration: configuration(respectingExistingLineBreaks: false)
    )
  }

  /// Creates a new configuration with the given value for `respectsExistingLineBreaks` and default
  /// values for everything else.
  private func configuration(respectingExistingLineBreaks: Bool) -> Configuration {
    var config = Configuration.forTesting
    config.respectsExistingLineBreaks = respectingExistingLineBreaks
    return config
  }
}
