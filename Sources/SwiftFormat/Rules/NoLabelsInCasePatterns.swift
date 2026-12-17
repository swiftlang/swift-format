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

import Foundation
import SwiftSyntax

/// Redundant labels are forbidden in case patterns.
///
/// In practice, *all* case pattern labels should be redundant.
///
/// Lint: Using a label in a case statement yields a lint error unless the label does not match the
///       binding identifier.
///
/// Format: Redundant labels in case patterns are removed.
@_spi(Rules)
public final class NoLabelsInCasePatterns: SyntaxFormatRule {
  public override func visit(_ node: SwitchCaseLabelSyntax) -> SwitchCaseLabelSyntax {
    var newCaseItems: [SwitchCaseItemSyntax] = []

    for item in node.caseItems {
      // The bindings are either written on each argument (`case .x(label: let label)`) or once for the whole
      // pattern (`case let .x(label: label)`).
      let bindingPattern = item.pattern.as(ValueBindingPatternSyntax.self)
      guard
        var exprPattern = (bindingPattern?.pattern ?? item.pattern).as(ExpressionPatternSyntax.self),
        var funcCall = exprPattern.expression.as(FunctionCallExprSyntax.self)
      else {
        newCaseItems.append(item)
        continue
      }

      // Search function call argument list for violations
      var newArguments = LabeledExprListSyntax()
      for argument in funcCall.arguments {
        guard
          let label = argument.label,
          let name = boundName(of: argument.expression, isInsideBinding: bindingPattern != nil)
        else {
          newArguments.append(argument)
          continue
        }

        // Remove label if it's the same as the value identifier
        guard name == label.text, shouldFormat(label) else {
          newArguments.append(argument)
          continue
        }
        diagnose(.removeRedundantLabel(name: name), on: label)

        var newArgument = argument
        newArgument.label = nil
        newArgument.colon = nil
        newArguments.append(newArgument)
      }

      var newItem = item
      funcCall.arguments = newArguments
      exprPattern.expression = ExprSyntax(funcCall)
      if var bindingPattern {
        bindingPattern.pattern = PatternSyntax(exprPattern)
        newItem.pattern = PatternSyntax(bindingPattern)
      } else {
        newItem.pattern = PatternSyntax(exprPattern)
      }
      newCaseItems.append(newItem)
    }

    var result = node
    result.caseItems = SwitchCaseItemListSyntax(newCaseItems)
    return result
  }

  /// Returns the name that `expression` binds in a case pattern argument, or nil if it doesn't bind a name.
  ///
  /// `isInsideBinding` is true when the whole pattern is preceded by `let` or `var`, in which case a bare identifier
  /// is a new binding rather than a reference to an existing value.
  private func boundName(of expression: ExprSyntax, isInsideBinding: Bool) -> String? {
    if let valueBinding = expression.as(PatternExprSyntax.self)?.pattern.as(ValueBindingPatternSyntax.self) {
      return valueBinding.pattern.trimmedDescription
    }
    guard isInsideBinding else {
      return nil
    }
    if let identifier = expression.as(PatternExprSyntax.self)?.pattern.as(IdentifierPatternSyntax.self) {
      return identifier.identifier.text
    }
    if let reference = expression.as(DeclReferenceExprSyntax.self), reference.argumentNames == nil {
      return reference.baseName.text
    }
    return nil
  }
}

extension Finding.Message {
  fileprivate static func removeRedundantLabel(name: String) -> Finding.Message {
    "remove the label '\(name)' from this 'case' pattern"
  }
}
