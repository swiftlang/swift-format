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

import SwiftSyntax

/// Conditions in a Swift Testing `#expect` should not be combined with `&&`.
///
/// When several conditions are combined with `&&` in a single `#expect`, evaluation stops at the
/// first condition that is false, so the failure does not say whether any of the later conditions
/// would have failed as well. Checking each condition with its own `#expect` reports every failing
/// condition independently.
///
/// If a later condition only makes sense when an earlier one holds (for example, checking that a
/// collection is non-empty before reading its first element), use `try #require` for the earlier
/// condition instead.
///
/// Lint: If the condition of an `#expect` is a top-level `&&` conjunction, a lint finding is
///       emitted.
@_spi(Rules)
public final class AvoidConjunctionsInSwiftTestingExpectations: SyntaxLintRule {
  public override class var isOptIn: Bool { return true }

  public override func visit(_ node: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
    diagnoseIfConjunction(node)
    return .visitChildren
  }

  public override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
    diagnoseIfConjunction(node)
    return .visitChildren
  }

  /// Emits a finding if the given expansion is a Swift Testing `#expect` whose condition is a
  /// top-level `&&` conjunction.
  private func diagnoseIfConjunction(_ node: some FreestandingMacroExpansionSyntax) {
    guard node.macroName.text == "expect",
      node.moduleSelector == nil || node.moduleSelector?.moduleName.text == "Testing",
      node.trailingClosure == nil,
      node.additionalTrailingClosures.isEmpty,
      let condition = node.arguments.first,
      condition.label == nil,
      isConjunction(condition.expression)
    else {
      return
    }
    diagnose(.useSeparateExpectations, on: node)
  }

  /// Returns true if the given expression is a `&&` conjunction, looking through parentheses and
  /// any `try` or `await` that covers the whole expression.
  private func isConjunction(_ expression: ExprSyntax) -> Bool {
    if let tupleExpr = expression.as(TupleExprSyntax.self),
      let element = tupleExpr.elements.firstAndOnly,
      element.label == nil
    {
      return isConjunction(element.expression)
    }
    if let tryExpr = expression.as(TryExprSyntax.self), tryExpr.questionOrExclamationMark == nil {
      return isConjunction(tryExpr.expression)
    }
    if let awaitExpr = expression.as(AwaitExprSyntax.self) {
      return isConjunction(awaitExpr.expression)
    }
    guard let infixExpr = expression.as(InfixOperatorExprSyntax.self),
      let binaryOperator = infixExpr.operator.as(BinaryOperatorExprSyntax.self),
      binaryOperator.operator.text == "&&"
    else {
      return false
    }
    // When an expression uses an operator whose precedence is unknown, the operators around it are
    // folded arbitrarily, so we can't tell whether `&&` is really the top-level operator.
    return !containsUnknownOperator(expression)
  }

  /// Returns true if the given expression contains a binary operator that isn't in the operator
  /// table, without looking inside parentheses or other nested expressions.
  private func containsUnknownOperator(_ expression: ExprSyntax) -> Bool {
    if expression.is(SequenceExprSyntax.self) {
      return true
    }
    guard let infixExpr = expression.as(InfixOperatorExprSyntax.self) else {
      return false
    }
    if let binaryOperator = infixExpr.operator.as(BinaryOperatorExprSyntax.self),
      context.operatorTable.infixOperator(named: binaryOperator.operator.text) == nil
    {
      return true
    }
    return containsUnknownOperator(infixExpr.leftOperand) || containsUnknownOperator(infixExpr.rightOperand)
  }
}

extension Finding.Message {
  fileprivate static let useSeparateExpectations: Finding.Message =
    "use a separate '#expect' for each condition instead of combining them with '&&'"
}
