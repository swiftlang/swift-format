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

final class AmbiguousTrailingClosureOverloadTests: LintOrFormatRuleTestCase {
  func testAmbiguousOverloads() {
    assertLint(
      AmbiguousTrailingClosureOverload.self,
      """
      func 1️⃣strong(mad: () -> Int) {}
      func 2️⃣strong(bad: (Bool) -> Bool) {}
      func 3️⃣strong(sad: (String) -> Bool) {}

      class A {
        static func 4️⃣the(cheat: (Int) -> Void) {}
        class func 5️⃣the(sneak: (Int) -> Void) {}
        func 6️⃣the(kingOfTown: () -> Void) {}
        func 7️⃣the(cheatCommandos: (Bool) -> Void) {}
        func 8️⃣the(brothersStrong: (String) -> Void) {}
      }

      struct B {
        func 9️⃣hom(estar: () -> Int) {}
        func 🔟hom(sar: () -> Bool) {}

        static func baleeted(_ f: () -> Void) {}
        func baleeted(_ f: () -> Void) {}
      }
      """,
      findings: [
        FindingSpec(
          "1️⃣",
          message: "rename 'strong(mad:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("2️⃣", message: "ambiguous overload 'strong(bad:)' is here"),
            NoteSpec("3️⃣", message: "ambiguous overload 'strong(sad:)' is here"),
          ]
        ),
        FindingSpec(
          "4️⃣",
          message: "rename 'the(cheat:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("5️⃣", message: "ambiguous overload 'the(sneak:)' is here")
          ]
        ),
        FindingSpec(
          "6️⃣",
          message: "rename 'the(kingOfTown:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("7️⃣", message: "ambiguous overload 'the(cheatCommandos:)' is here"),
            NoteSpec("8️⃣", message: "ambiguous overload 'the(brothersStrong:)' is here"),
          ]
        ),
        FindingSpec(
          "9️⃣",
          message: "rename 'hom(estar:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("🔟", message: "ambiguous overload 'hom(sar:)' is here")
          ]
        ),
      ]
    )
  }

  func testOverloadsDifferingByClosureAsyncnessAreNotAmbiguous() {
    assertLint(
      AmbiguousTrailingClosureOverload.self,
      """
      public func closeAfter<R>(_ body: () throws -> R) throws -> R {}
      public func closeAfter<R>(_ body: () async throws -> R) async throws -> R {}

      struct A {
        func run(sync: () -> Void) {}
        func run(async: () async -> Void) async {}

        static func 1️⃣go(first: () async -> Void) async {}
        static func 2️⃣go(second: () async -> Void) async {}
        static func go(third: () -> Void) {}
      }
      """,
      findings: [
        FindingSpec(
          "1️⃣",
          message: "rename 'go(first:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("2️⃣", message: "ambiguous overload 'go(second:)' is here")
          ]
        )
      ]
    )
  }

  func testOverloadsDifferingOnlyByOuterAsyncnessAreAmbiguous() {
    assertLint(
      AmbiguousTrailingClosureOverload.self,
      """
      func 1️⃣perform(sync: () -> Void) {}
      func 2️⃣perform(async: () -> Void) async {}
      """,
      findings: [
        FindingSpec(
          "1️⃣",
          message: "rename 'perform(sync:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("2️⃣", message: "ambiguous overload 'perform(async:)' is here")
          ]
        )
      ]
    )
  }

  func testSyncAndAsyncClosureOverloadsAreDiagnosedSeparately() {
    assertLint(
      AmbiguousTrailingClosureOverload.self,
      """
      func 1️⃣fetch(a: () -> Void) {}
      func 2️⃣fetch(b: () -> Void) {}
      func 3️⃣fetch(c: () async -> Void) {}
      func 4️⃣fetch(d: () async -> Void) {}
      """,
      findings: [
        FindingSpec(
          "1️⃣",
          message: "rename 'fetch(a:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("2️⃣", message: "ambiguous overload 'fetch(b:)' is here")
          ]
        ),
        FindingSpec(
          "3️⃣",
          message: "rename 'fetch(c:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("4️⃣", message: "ambiguous overload 'fetch(d:)' is here")
          ]
        ),
      ]
    )
  }

  func testOverloadsDifferingByClosureThrowsAreNotAmbiguous() {
    assertLint(
      AmbiguousTrailingClosureOverload.self,
      """
      func run(sync: () -> Void) {}
      func run(throwing: () throws -> Void) rethrows {}
      func run(typed: () throws(MyError) -> Void) throws(MyError) {}
      func run(asyncThrowing: () async throws -> Void) async rethrows {}
      func run(async: () async -> Void) async {}
      """,
      findings: []
    )
  }

  func testOverloadsWithEquivalentOrTypedClosureThrowsAreAmbiguous() {
    assertLint(
      AmbiguousTrailingClosureOverload.self,
      """
      func 1️⃣never(a: () -> Void) {}
      func 2️⃣never(b: () throws(Never) -> Void) {}

      func 3️⃣anyError(a: () throws -> Void) {}
      func 4️⃣anyError(b: () throws(any Error) -> Void) {}

      func 5️⃣typed(a: () throws(ErrorA) -> Void) {}
      func 6️⃣typed(b: () throws(ErrorB) -> Void) {}

      func 7️⃣outer(a: () -> Void) {}
      func 8️⃣outer(b: () -> Void) throws {}
      """,
      findings: [
        FindingSpec(
          "1️⃣",
          message: "rename 'never(a:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("2️⃣", message: "ambiguous overload 'never(b:)' is here")
          ]
        ),
        FindingSpec(
          "3️⃣",
          message: "rename 'anyError(a:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("4️⃣", message: "ambiguous overload 'anyError(b:)' is here")
          ]
        ),
        FindingSpec(
          "5️⃣",
          message: "rename 'typed(a:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("6️⃣", message: "ambiguous overload 'typed(b:)' is here")
          ]
        ),
        FindingSpec(
          "7️⃣",
          message: "rename 'outer(a:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("8️⃣", message: "ambiguous overload 'outer(b:)' is here")
          ]
        ),
      ]
    )
  }

  func testQualifiedStandardLibraryErrorTypesInClosureThrows() {
    assertLint(
      AmbiguousTrailingClosureOverload.self,
      """
      func 1️⃣never(a: () -> Void) {}
      func 2️⃣never(b: () throws(Swift.Never) -> Void) {}
      func 3️⃣never(c: () throws(Swift::Never) -> Void) {}

      func 4️⃣anyError(a: () throws -> Void) {}
      func 5️⃣anyError(b: () throws(Swift.Error) -> Void) {}
      func 6️⃣anyError(c: () throws(Swift::Error) -> Void) {}
      func 7️⃣anyError(d: () throws(any Swift::Error) -> Void) {}

      func otherModule(a: () -> Void) {}
      func otherModule(b: () throws -> Void) {}
      func otherModule(c: () throws(Foo::Never) -> Void) {}
      """,
      findings: [
        FindingSpec(
          "1️⃣",
          message: "rename 'never(a:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("2️⃣", message: "ambiguous overload 'never(b:)' is here"),
            NoteSpec("3️⃣", message: "ambiguous overload 'never(c:)' is here"),
          ]
        ),
        FindingSpec(
          "4️⃣",
          message: "rename 'anyError(a:)' so it is no longer ambiguous when called with a trailing closure",
          notes: [
            NoteSpec("5️⃣", message: "ambiguous overload 'anyError(b:)' is here"),
            NoteSpec("6️⃣", message: "ambiguous overload 'anyError(c:)' is here"),
            NoteSpec("7️⃣", message: "ambiguous overload 'anyError(d:)' is here"),
          ]
        ),
      ]
    )
  }
}
