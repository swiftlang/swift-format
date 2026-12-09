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

import Foundation
import SwiftFormat
import Testing
import _SwiftFormatTestSupport

private let nbsp = "\u{a0}"

@Suite
struct ParsingDiagnosticsTests {
  private let url = URL(fileURLWithPath: "/tmp/test.swift")

  @Test func formatsSourceWithParserWarnings() throws {
    let source = """
      func greet() {
      \(nbsp)\(nbsp)print("Hello")\(nbsp)
      }
      """
    let expected = """
      func greet() {
        print("Hello")
      }

      """

    var warningCount = 0
    var errorCount = 0
    let formatter = SwiftFormatter(configuration: Configuration.forTesting)
    var output = ""
    try formatter.format(
      source: source,
      assumingFileURL: url,
      selection: .infinite,
      to: &output,
      parsingDiagnosticHandler: { diagnostic, _ in
        if diagnostic.diagMessage.severity == .warning {
          warningCount += 1
        } else {
          errorCount += 1
        }
      }
    )

    #expect(output == expected)
    #expect(warningCount == 2)
    #expect(errorCount == 0)
  }

  @Test func lintsSourceWithParserWarnings() throws {
    let source = """
      func greet() {
      \(nbsp)\(nbsp)print("Hello")\(nbsp)
      }

      """

    var warningCount = 0
    var errorCount = 0
    let linter = SwiftLinter(configuration: Configuration.forTesting, findingConsumer: { _ in })
    try linter.lint(
      source: source,
      assumingFileURL: url,
      parsingDiagnosticHandler: { diagnostic, _ in
        if diagnostic.diagMessage.severity == .warning {
          warningCount += 1
        } else {
          errorCount += 1
        }
      }
    )

    #expect(warningCount == 2)
    #expect(errorCount == 0)
  }

  @Test func throwsForSourceWithParserErrors() {
    let source = """
      func greet() {
      \(nbsp)\(nbsp)print("Hello"
      }
      """

    var errorCount = 0
    let formatter = SwiftFormatter(configuration: Configuration.forTesting)
    var output = ""
    #expect(throws: SwiftFormatError.fileContainsInvalidSyntax) {
      try formatter.format(
        source: source,
        assumingFileURL: url,
        selection: .infinite,
        to: &output,
        parsingDiagnosticHandler: { diagnostic, _ in
          if diagnostic.diagMessage.severity == .error {
            errorCount += 1
          }
        }
      )
    }
    #expect(errorCount > 0)
  }
}
