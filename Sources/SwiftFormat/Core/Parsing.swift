//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2022 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Foundation
import SwiftDiagnostics
import SwiftOperators
@_spi(ExperimentalLanguageFeatures) import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

/// Parses the given source code and returns a valid `SourceFileSyntax` node.
///
/// This helper function automatically folds sequence expressions using the given operator table,
/// ignoring errors so that formatting can do something reasonable in the presence of unrecognized
/// operators.
///
/// - Parameters:
///   - source: The Swift source code to be formatted.
///   - operatorTable: The operator table to use for sequence folding.
///   - url: A file URL denoting the filename/path that should be assumed for this syntax tree,
///     which is associated with any diagnostics emitted during formatting. If this is nil, a
///     dummy value will be used.
///   - experimentalFeatures: The set of experimental features that should be enabled in the parser.
///     These names must be from the set of parser-recognized experimental language features in
///     `SwiftParser`'s `Parser.LanguageFeatures` enum, which match the spelling defined in the
///     compiler's `Features.def` file.
///   - parsingDiagnosticHandler: An optional callback that will be notified if there are any
///     errors or warnings when parsing the source code.
/// - Throws: If an unrecoverable error occurs when formatting the code, or if parsing produced any
///   errors and a `parsingDiagnosticHandler` was provided.
func parseAndEmitDiagnostics(
  source: String,
  operatorTable: OperatorTable,
  assumingFileURL url: URL?,
  experimentalFeatures: Set<String>,
  parsingDiagnosticHandler: ((Diagnostic, SourceLocation) -> Void)? = nil
) throws -> SourceFileSyntax {
  var experimentalFeaturesSet: Parser.LanguageFeatures = []
  for featureName in experimentalFeatures {
    guard let featureValue = Parser.LanguageFeatures(name: featureName) else {
      throw SwiftFormatError.unrecognizedExperimentalFeature(featureName)
    }
    experimentalFeaturesSet.formUnion(featureValue)
  }
  var source = source
  let sourceFile = source.withUTF8 { sourceBytes in
    operatorTable.foldAll(Parser.parse(source: sourceBytes, languageFeatures: experimentalFeaturesSet)) { _ in }
      .as(SourceFileSyntax.self)!
  }
  let diagnostics = ParseDiagnosticsGenerator.diagnostics(for: sourceFile)
  var hasErrors = false
  if let parsingDiagnosticHandler = parsingDiagnosticHandler {
    let expectedConverter =
      SourceLocationConverter(fileName: url?.path ?? "<unknown>", tree: sourceFile)
    for diagnostic in diagnostics {
      let location = diagnostic.location(converter: expectedConverter)

      // Ignore editor placeholders, because it is useful to support formatting
      // in-progress files that contain those.
      if diagnostic.diagnosticID == StaticTokenError.editorPlaceholder.diagnosticID {
        continue
      }
      parsingDiagnosticHandler(diagnostic, location)

      // Only errors mean that the syntax tree may not represent the source correctly. Warnings
      // (for example, a non-breaking space used instead of a regular space) leave the tree intact,
      // so we can still format the file.
      if diagnostic.diagMessage.severity == .error {
        hasErrors = true
      }
    }
  }

  guard !hasErrors else {
    throw SwiftFormatError.fileContainsInvalidSyntax
  }
  return sourceFile
}
