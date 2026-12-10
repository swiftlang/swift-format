//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import SwiftSyntax

/// Overloads with only a closure argument should not be disambiguated by parameter labels.
///
/// Overloads whose closure parameters have different effects (`async`, `throws`, or a typed
/// `throws(E)` versus an untyped `throws`) are not considered ambiguous, because the compiler ranks
/// them by those effects and by what the closure's body uses. For example, a trailing closure that
/// neither `await`s nor `throw`s resolves to the overload whose closure is neither `async` nor
/// throwing, so the other overload is only chosen when the closure's body needs it.
///
/// Lint: If two overloaded functions with one closure parameter appear in the same scope, a lint
///       error is raised.
@_spi(Rules)
public final class AmbiguousTrailingClosureOverload: SyntaxLintRule {

  /// Groups overloads that would be ambiguous with each other when called with a trailing closure.
  private struct OverloadKey: Hashable {
    /// The base name of the function.
    var name: String

    /// Whether the function's closure parameter is `async`.
    var isAsyncClosure: Bool

    /// How the function's closure parameter throws.
    var closureThrows: ThrowsKind
  }

  /// How a closure type throws, for the purposes of overload resolution.
  private enum ThrowsKind: Hashable {
    /// The closure does not throw (or is `throws(Never)`).
    case none

    /// The closure has an untyped `throws` (or is `throws(any Error)`).
    case untyped

    /// The closure throws a specific error type. Closures with different thrown error types are
    /// still ambiguous with each other, so the error type itself is not part of the key.
    case typed

    init(_ throwsClause: ThrowsClauseSyntax?) {
      guard let throwsClause else {
        self = .none
        return
      }
      guard let errorType = throwsClause.type else {
        self = .untyped
        return
      }
      // `any Error` is equivalent to `Error` here.
      var unwrappedErrorType = errorType
      if let someOrAnyType = errorType.as(SomeOrAnyTypeSyntax.self),
        someOrAnyType.someOrAnySpecifier.tokenKind == .keyword(.any)
      {
        unwrappedErrorType = someOrAnyType.constraint
      }
      if Self.isStandardLibraryType(unwrappedErrorType, named: "Never") {
        self = .none
      } else if Self.isStandardLibraryType(unwrappedErrorType, named: "Error") {
        self = .untyped
      } else {
        self = .typed
      }
    }

    /// Returns true if `type` refers to the standard library type with the given name, spelled as
    /// `Name`, `Swift.Name`, or `Swift::Name`.
    private static func isStandardLibraryType(_ type: TypeSyntax, named name: String) -> Bool {
      if let identifierType = type.as(IdentifierTypeSyntax.self) {
        return identifierType.name.text == name
          && identifierType.genericArgumentClause == nil
          && (identifierType.moduleSelector == nil || identifierType.moduleSelector?.moduleName.text == "Swift")
      }
      if let memberType = type.as(MemberTypeSyntax.self),
        let baseType = memberType.baseType.as(IdentifierTypeSyntax.self)
      {
        return memberType.name.text == name
          && memberType.genericArgumentClause == nil
          && memberType.moduleSelector == nil
          && baseType.name.text == "Swift"
          && baseType.genericArgumentClause == nil
          && baseType.moduleSelector == nil
      }
      return false
    }
  }

  private func diagnoseBadOverloads(_ overloads: [OverloadKey: [FunctionDeclSyntax]]) {
    for (_, decls) in overloads where decls.count > 1 {
      let decl = decls[0]
      diagnose(
        .ambiguousTrailingClosureOverload(decl.fullDeclName),
        on: decl.name,
        notes: decls.dropFirst().map { decl in
          Finding.Note(
            message: .otherAmbiguousOverloadHere(decl.fullDeclName),
            location: Finding.Location(
              decl.name.startLocation(converter: self.context.sourceLocationConverter)
            )
          )
        }
      )
    }
  }

  private func discoverAndDiagnoseOverloads(_ functions: [FunctionDeclSyntax]) {
    var overloads = [OverloadKey: [FunctionDeclSyntax]]()
    var staticOverloads = [OverloadKey: [FunctionDeclSyntax]]()
    for fn in functions {
      let params = fn.signature.parameterClause.parameters
      guard let firstParam = params.firstAndOnly else { continue }
      guard let closureType = firstParam.type.as(FunctionTypeSyntax.self) else { continue }
      let key = OverloadKey(
        name: fn.name.text,
        isAsyncClosure: closureType.effectSpecifiers?.asyncSpecifier != nil,
        closureThrows: ThrowsKind(closureType.effectSpecifiers?.throwsClause)
      )
      if fn.modifiers.contains(anyOf: [.class, .static]) {
        staticOverloads[key, default: []].append(fn)
      } else {
        overloads[key, default: []].append(fn)
      }
    }

    diagnoseBadOverloads(overloads)
    diagnoseBadOverloads(staticOverloads)
  }

  public override func visit(_ node: SourceFileSyntax) -> SyntaxVisitorContinueKind {
    let functions = node.statements.compactMap { $0.item.as(FunctionDeclSyntax.self) }
    discoverAndDiagnoseOverloads(functions)
    return .visitChildren
  }

  public override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
    let functions = node.statements.compactMap { $0.item.as(FunctionDeclSyntax.self) }
    discoverAndDiagnoseOverloads(functions)
    return .visitChildren
  }

  public override func visit(_ decls: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    let functions = decls.members.compactMap { $0.decl.as(FunctionDeclSyntax.self) }
    discoverAndDiagnoseOverloads(functions)
    return .visitChildren
  }
}

extension Finding.Message {
  fileprivate static func ambiguousTrailingClosureOverload(_ decl: String) -> Finding.Message {
    "rename '\(decl)' so it is no longer ambiguous when called with a trailing closure"
  }

  fileprivate static func otherAmbiguousOverloadHere(_ decl: String) -> Finding.Message {
    "ambiguous overload '\(decl)' is here"
  }
}
