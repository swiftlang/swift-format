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
import SwiftOperators
import SwiftSyntax

fileprivate extension AccessorBlockSyntax {
  /// Assuming that the accessor only contains an implicit getter (i.e. no
  /// `get` or `set`), return the code block items in that getter.
  var getterCodeBlockItems: CodeBlockItemListSyntax {
    guard case .getter(let codeBlockItemList) = self.accessors else {
      preconditionFailure("AccessorBlock has an accessor list and not just a getter")
    }
    return codeBlockItemList
  }
}

/// Visits the nodes of a syntax tree and constructs a linear stream of formatting tokens that
/// tell the pretty printer how the source text should be laid out.
private final class TokenStreamCreator: SyntaxVisitor {
  private var tokens = [Token]()
  private var beforeMap = [TokenSyntax: [Token]]()
  private var afterMap = [TokenSyntax: [[Token]]]()
  private let config: Configuration
  private let operatorTable: OperatorTable
  private let maxlinelength: Int
  private let selection: Selection

  /// Indicates whether only whitespace changes should be made (as when linting). In this mode,
  /// whitespace-like unexpected text (such as non-breaking spaces) is kept verbatim because the
  /// `WhitespaceLinter` requires that the non-whitespace text of the output match the input.
  private let whitespaceOnly: Bool

  /// The index of the most recently appended break, or nil when no break has been appended.
  private var lastBreakIndex: Int? = nil

  /// Whether newlines can be merged into the most recent break, based on which tokens have been
  /// appended since that break.
  private var canMergeNewlinesIntoLastBreak = false

  /// Keeps track of the kind of break that should be used inside a multiline string. This differs
  /// depending on surrounding context due to some tricky special cases, so this lets us pass that
  /// information down to the strings that need it.
  private var pendingMultilineStringBreakKinds = [StringLiteralExprSyntax: BreakKind]()

  /// Lists tokens that shouldn't be appended to the token stream as `syntax` tokens. They will be
  /// printed conditionally using a different type of token.
  private var ignoredTokens = Set<TokenSyntax>()

  /// Lists the expressions that have been visited, from the outermost expression, where contextual
  /// breaks and start/end contextual breaking tokens have been inserted.
  private var preVisitedExprs = Set<SyntaxIdentifier>()

  /// Tracks the "root" exprs where previsiting for contextual breaks started so that
  /// `preVisitedExprs` can be emptied after exiting an expr tree.
  private var rootExprs = Set<SyntaxIdentifier>()

  /// Lists the tokens that are the closing or final delimiter of a node that shouldn't be split
  /// from the preceding token. When breaks are inserted around compound expressions, the breaks are
  /// moved past these tokens.
  private var closingDelimiterTokens = Set<TokenSyntax>()

  /// Tracks closures that are never allowed to be laid out entirely on one line (e.g., closures
  /// in a function call containing multiple trailing closures).
  private var forcedBreakingClosures = Set<SyntaxIdentifier>()

  /// Tracks whether we last considered ourselves inside the selection
  private var isInsideSelection = true

  /// Multiline string opening quote tokens after which formatting must be disabled because the
  /// enclosing multiline string literal is not completely inside the selection.
  private var multilineStringOpeningQuotesForcingDisable = Set<TokenSyntax>()

  /// Source ranges of multiline string literal bodies (from the end of the opening quote through
  /// the end of the closing delimiter) that must not enable formatting because the enclosing
  /// multiline string literal is not completely inside the selection.
  private var partiallySelectedMultilineStringBodyRanges = [Range<AbsolutePosition>]()

  init(
    configuration: Configuration,
    selection: Selection,
    operatorTable: OperatorTable,
    whitespaceOnly: Bool
  ) {
    self.config = configuration
    self.selection = selection
    self.operatorTable = operatorTable
    self.whitespaceOnly = whitespaceOnly
    self.maxlinelength = config.lineLength
    super.init(viewMode: .all)
  }

  func makeStream(from node: Syntax) -> [Token] {
    // if we have a selection, then we start outside of it
    if case .ranges = selection {
      appendToken(.disableFormatting(AbsolutePosition(utf8Offset: 0)))
      isInsideSelection = false
    }

    // Because `walk` takes an `inout` argument, and we're a class, we have to do the following
    // dance to pass ourselves in.
    self.walk(node)

    // Make sure we output any trailing text after the last selection range
    if case .ranges = selection {
      appendToken(.enableFormatting(nil))
    }
    defer { tokens = [] }
    return tokens
  }

  var openings = 0

  /// If the syntax token is non-nil, enqueue the given list of formatting tokens before it in the
  /// token stream.
  func before(_ token: TokenSyntax?, tokens: Token...) {
    before(token, tokens: tokens)
  }

  /// If the syntax token is non-nil, enqueue the given list of formatting tokens before it in the
  /// token stream.
  func before(_ token: TokenSyntax?, tokens: [Token]) {
    guard let tok = token else { return }
    beforeMap[tok, default: []] += tokens
  }

  /// If the syntax token is non-nil, enqueue the given list of formatting tokens after it in the
  /// token stream.
  func after(_ token: TokenSyntax?, tokens: Token...) {
    after(token, tokens: tokens)
  }

  /// If the syntax token is non-nil, enqueue the given list of formatting tokens after it in the
  /// token stream.
  func after(_ token: TokenSyntax?, tokens: [Token]) {
    guard let tok = token else { return }
    afterMap[tok, default: []].append(tokens)
  }

  /// Enqueues the given list of formatting tokens between each element of the given syntax
  /// collection (but not before the first one nor after the last one).
  private func insertTokens<Node: SyntaxCollection>(
    _ tokens: Token...,
    betweenElementsOf collectionNode: Node
  ) where Node.Element == Syntax {
    for element in collectionNode.dropLast() {
      after(element.lastToken(viewMode: .sourceAccurate), tokens: tokens)
    }
  }

  /// Enqueues the given list of formatting tokens between each element of the given syntax
  /// collection (but not before the first one nor after the last one).
  private func insertTokens<Node: SyntaxCollection>(
    _ tokens: Token...,
    betweenElementsOf collectionNode: Node
  ) where Node.Element: SyntaxProtocol {
    for element in collectionNode.dropLast() {
      after(element.lastToken(viewMode: .sourceAccurate), tokens: tokens)
    }
  }

  /// Enqueues the given list of formatting tokens between each element of the given syntax
  /// collection (but not before the first one nor after the last one).
  private func insertTokens<Node: SyntaxCollection>(
    _ tokens: Token...,
    betweenElementsOf collectionNode: Node
  ) where Node.Element == DeclSyntax {
    for element in collectionNode.dropLast() {
      after(element.lastToken(viewMode: .sourceAccurate), tokens: tokens)
    }
  }

  private func verbatimToken(_ node: Syntax, indentingBehavior: IndentingBehavior = .allLines) {
    if let firstToken = node.firstToken(viewMode: .sourceAccurate) {
      appendBeforeTokens(firstToken)
    }

    appendToken(.verbatim(Verbatim(text: node.description, indentingBehavior: indentingBehavior)))

    if let lastToken = node.lastToken(viewMode: .sourceAccurate) {
      // Extract any comments that trail the verbatim block since they belong to the next syntax
      // token. Leading comments don't need special handling since they belong to the current node,
      // and will get printed.
      appendAfterTokensAndTrailingComments(lastToken)
    }
  }

  // MARK: - Type declaration nodes

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeTypeDeclBlock(
      Syntax(node),
      attributes: node.attributes,
      modifiers: node.modifiers,
      typeKeyword: node.classKeyword,
      identifier: node.name,
      genericParameterOrPrimaryAssociatedTypeClause: node.genericParameterClause.map(Syntax.init),
      inheritanceClause: node.inheritanceClause,
      genericWhereClause: node.genericWhereClause,
      memberBlock: node.memberBlock
    )
    return .visitChildren
  }

  override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeTypeDeclBlock(
      Syntax(node),
      attributes: node.attributes,
      modifiers: node.modifiers,
      typeKeyword: node.actorKeyword,
      identifier: node.name,
      genericParameterOrPrimaryAssociatedTypeClause: node.genericParameterClause.map(Syntax.init),
      inheritanceClause: node.inheritanceClause,
      genericWhereClause: node.genericWhereClause,
      memberBlock: node.memberBlock
    )
    return .visitChildren
  }

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeTypeDeclBlock(
      Syntax(node),
      attributes: node.attributes,
      modifiers: node.modifiers,
      typeKeyword: node.structKeyword,
      identifier: node.name,
      genericParameterOrPrimaryAssociatedTypeClause: node.genericParameterClause.map(Syntax.init),
      inheritanceClause: node.inheritanceClause,
      genericWhereClause: node.genericWhereClause,
      memberBlock: node.memberBlock
    )
    return .visitChildren
  }

  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeTypeDeclBlock(
      Syntax(node),
      attributes: node.attributes,
      modifiers: node.modifiers,
      typeKeyword: node.enumKeyword,
      identifier: node.name,
      genericParameterOrPrimaryAssociatedTypeClause: node.genericParameterClause.map(Syntax.init),
      inheritanceClause: node.inheritanceClause,
      genericWhereClause: node.genericWhereClause,
      memberBlock: node.memberBlock
    )
    return .visitChildren
  }

  override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeTypeDeclBlock(
      Syntax(node),
      attributes: node.attributes,
      modifiers: node.modifiers,
      typeKeyword: node.protocolKeyword,
      identifier: node.name,
      genericParameterOrPrimaryAssociatedTypeClause:
        node.primaryAssociatedTypeClause.map(Syntax.init),
      inheritanceClause: node.inheritanceClause,
      genericWhereClause: node.genericWhereClause,
      memberBlock: node.memberBlock
    )
    return .visitChildren
  }

  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
    guard let lastTokenOfExtendedType = node.extendedType.lastToken(viewMode: .sourceAccurate) else {
      fatalError("ExtensionDeclSyntax.extendedType must have at least one token")
    }
    arrangeTypeDeclBlock(
      Syntax(node),
      attributes: node.attributes,
      modifiers: node.modifiers,
      typeKeyword: node.extensionKeyword,
      identifier: lastTokenOfExtendedType,
      genericParameterOrPrimaryAssociatedTypeClause: nil,
      inheritanceClause: node.inheritanceClause,
      genericWhereClause: node.genericWhereClause,
      memberBlock: node.memberBlock
    )
    return .visitChildren
  }

  override func visit(_ node: MacroDeclSyntax) -> SyntaxVisitorContinueKind {
    // Macro declarations have a syntax that combines the best parts of types and functions while
    // adding their own unique flavor, so we have to copy and adapt the relevant parts of those
    // `arrange*` functions here.
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)

    arrangeAttributeList(node.attributes, separateByLineBreaks: config.lineBreakBeforeEachArgument)

    let hasArguments = !node.signature.parameterClause.parameters.isEmpty

    // Prioritize keeping ") -> <return_type>" together. We can only do this if the macro has
    // arguments.
    if hasArguments && config.prioritizeKeepingFunctionOutputTogether {
      // Due to visitation order, the matching .open break is added in ParameterClauseSyntax.
      after(node.signature.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }

    let mustBreak = node.signature.returnClause != nil || node.definition != nil
    arrangeParameterClause(node.signature.parameterClause, forcesBreakBeforeRightParen: mustBreak)

    // Prioritize keeping "<modifiers> macro <name>(" together. Also include the ")" if the
    // parameter list is empty.
    let firstTokenAfterAttributes =
      node.modifiers.firstToken(viewMode: .sourceAccurate) ?? node.macroKeyword
    before(firstTokenAfterAttributes, tokens: .open)
    after(node.macroKeyword, tokens: .break)
    if hasArguments || node.genericParameterClause != nil {
      after(node.signature.parameterClause.leftParen, tokens: .close)
    } else {
      after(node.signature.parameterClause.rightParen, tokens: .close)
    }

    if let genericWhereClause = node.genericWhereClause {
      before(genericWhereClause.firstToken(viewMode: .sourceAccurate), tokens: .break(.same), .open)
      after(genericWhereClause.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    if let definition = node.definition {
      // Start the group *after* the `=` so that it all wraps onto its own line if it doesn't fit.
      after(definition.equal, tokens: .open)
      after(definition.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }

    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  /// Applies formatting tokens to the tokens in the given type declaration node (i.e., a class,
  /// struct, enum, protocol, or extension).
  private func arrangeTypeDeclBlock(
    _ node: Syntax,
    attributes: AttributeListSyntax?,
    modifiers: DeclModifierListSyntax?,
    typeKeyword: TokenSyntax,
    identifier: TokenSyntax,
    genericParameterOrPrimaryAssociatedTypeClause: Syntax?,
    inheritanceClause: InheritanceClauseSyntax?,
    genericWhereClause: GenericWhereClauseSyntax?,
    memberBlock: MemberBlockSyntax
  ) {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)

    arrangeAttributeList(attributes, separateByLineBreaks: config.lineBreakBetweenDeclarationAttributes)

    // Prioritize keeping "<modifiers> <keyword> <name>:" together (corresponding group close is
    // below at `lastTokenBeforeBrace`).
    let firstTokenAfterAttributes = modifiers?.firstToken(viewMode: .sourceAccurate) ?? typeKeyword
    before(firstTokenAfterAttributes, tokens: .open)
    after(typeKeyword, tokens: .break)

    arrangeBracesAndContents(of: memberBlock, contentsKeyPath: \.members)

    if let genericWhereClause = genericWhereClause {
      before(genericWhereClause.firstToken(viewMode: .sourceAccurate), tokens: .break(.same), .open)
      after(memberBlock.leftBrace, tokens: .close)
    }

    let lastTokenBeforeBrace =
      inheritanceClause?.colon
      ?? genericParameterOrPrimaryAssociatedTypeClause?.lastToken(viewMode: .sourceAccurate)
      ?? identifier
    after(lastTokenBeforeBrace, tokens: .close)

    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
  }

  // MARK: - Function and function-like declaration nodes (initializers, deinitializers, subscripts)

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    let hasArguments = !node.signature.parameterClause.parameters.isEmpty

    // Prioritize keeping ") throws -> <return_type>" together. We can only do this if the function
    // has arguments.
    if hasArguments && config.prioritizeKeepingFunctionOutputTogether {
      // Due to visitation order, the matching .open break is added in ParameterClauseSyntax.
      after(node.signature.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }

    let mustBreak = node.body != nil || node.signature.returnClause != nil
    arrangeParameterClause(node.signature.parameterClause, forcesBreakBeforeRightParen: mustBreak)

    // Prioritize keeping "<modifiers> func <name>(" together. Also include the ")" if the parameter
    // list is empty.
    let firstTokenAfterAttributes = node.modifiers.firstToken(viewMode: .sourceAccurate) ?? node.funcKeyword
    before(firstTokenAfterAttributes, tokens: .open)
    after(node.funcKeyword, tokens: .break)
    if hasArguments || node.genericParameterClause != nil {
      after(node.signature.parameterClause.leftParen, tokens: .close)
    } else {
      after(node.signature.parameterClause.rightParen, tokens: .close)
    }

    // Add a non-breaking space after the identifier if it's an operator, to separate it visually
    // from the following parenthesis or generic argument list. Note that even if the function is
    // defining a prefix or postfix operator, the token kind always comes through as
    // `binaryOperator`.
    if case .binaryOperator = node.name.tokenKind {
      after(node.name.lastToken(viewMode: .sourceAccurate), tokens: .space)
    }

    arrangeFunctionLikeDecl(
      Syntax(node),
      attributes: node.attributes,
      genericWhereClause: node.genericWhereClause,
      body: node.body,
      bodyContentsKeyPath: \.statements
    )

    return .visitChildren
  }

  override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
    let hasArguments = !node.signature.parameterClause.parameters.isEmpty

    // Prioritize keeping ") throws" together. We can only do this if the function
    // has arguments.
    if hasArguments && config.prioritizeKeepingFunctionOutputTogether {
      // Due to visitation order, the matching .open break is added in ParameterClauseSyntax.
      after(node.signature.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }

    arrangeParameterClause(node.signature.parameterClause, forcesBreakBeforeRightParen: node.body != nil)

    // Prioritize keeping "<modifiers> init<punctuation>" together.
    let firstTokenAfterAttributes = node.modifiers.firstToken(viewMode: .sourceAccurate) ?? node.initKeyword
    before(firstTokenAfterAttributes, tokens: .open)

    if hasArguments || node.genericParameterClause != nil {
      after(node.signature.parameterClause.leftParen, tokens: .close)
    } else {
      after(node.signature.parameterClause.rightParen, tokens: .close)
    }

    arrangeFunctionLikeDecl(
      Syntax(node),
      attributes: node.attributes,
      genericWhereClause: node.genericWhereClause,
      body: node.body,
      bodyContentsKeyPath: \.statements
    )

    return .visitChildren
  }

  override func visit(_ node: DeinitializerDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeFunctionLikeDecl(
      Syntax(node),
      attributes: node.attributes,
      genericWhereClause: nil,
      body: node.body,
      bodyContentsKeyPath: \.statements
    )
    return .visitChildren
  }

  override func visit(_ node: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
    let hasArguments = !node.parameterClause.parameters.isEmpty

    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)

    // Prioritize keeping "<modifiers> subscript" together.
    if let firstModifierToken = node.modifiers.firstToken(viewMode: .sourceAccurate) {
      before(firstModifierToken, tokens: .open)

      if hasArguments || node.genericParameterClause != nil {
        after(node.parameterClause.leftParen, tokens: .close)
      } else {
        after(node.parameterClause.rightParen, tokens: .close)
      }
    }

    // Prioritize keeping ") -> <return_type>" together. We can only do this if the subscript has
    // arguments.
    if hasArguments && config.prioritizeKeepingFunctionOutputTogether {
      // Due to visitation order, the matching .open break is added in ParameterClauseSyntax.
      after(node.returnClause.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }

    arrangeAttributeList(node.attributes, separateByLineBreaks: config.lineBreakBetweenDeclarationAttributes)

    if let genericWhereClause = node.genericWhereClause {
      before(genericWhereClause.firstToken(viewMode: .sourceAccurate), tokens: .break(.same), .open)
      after(genericWhereClause.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }

    before(node.returnClause.firstToken(viewMode: .sourceAccurate), tokens: .break)

    if let accessorBlock = node.accessorBlock {
      switch accessorBlock.accessors {
      case .accessors(let accessors):
        arrangeBracesAndContents(
          leftBrace: accessorBlock.leftBrace,
          accessors: accessors,
          rightBrace: accessorBlock.rightBrace
        )
      case .getter:
        arrangeBracesAndContents(of: accessorBlock, contentsKeyPath: \.getterCodeBlockItems)
      }
    }

    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)

    arrangeParameterClause(node.parameterClause, forcesBreakBeforeRightParen: true)

    return .visitChildren
  }

  override func visit(_ node: AccessorEffectSpecifiersSyntax) -> SyntaxVisitorContinueKind {
    arrangeEffectSpecifiers(node)
    return .visitChildren
  }

  override func visit(_ node: FunctionEffectSpecifiersSyntax) -> SyntaxVisitorContinueKind {
    arrangeEffectSpecifiers(node)
    return .visitChildren
  }

  override func visit(_ node: TypeEffectSpecifiersSyntax) -> SyntaxVisitorContinueKind {
    arrangeEffectSpecifiers(node)
    return .visitChildren
  }

  /// Applies formatting tokens to the tokens in the given function or function-like declaration
  /// node (e.g., initializers, deinitiailizers, and subscripts).
  private func arrangeFunctionLikeDecl<Node: BracedSyntax, BodyContents: SyntaxCollection>(
    _ node: Syntax,
    attributes: AttributeListSyntax?,
    genericWhereClause: GenericWhereClauseSyntax?,
    body: Node?,
    bodyContentsKeyPath: KeyPath<Node, BodyContents>?
  ) where BodyContents.Element: SyntaxProtocol {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)

    arrangeAttributeList(attributes, separateByLineBreaks: config.lineBreakBetweenDeclarationAttributes)
    arrangeBracesAndContents(of: body, contentsKeyPath: bodyContentsKeyPath)

    if let genericWhereClause = genericWhereClause {
      before(genericWhereClause.firstToken(viewMode: .sourceAccurate), tokens: .break(.same), .open)
      after(body?.leftBrace ?? genericWhereClause.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }

    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
  }

  /// Arranges the `async` and `throws` effect specifiers of a function or accessor declaration.
  private func arrangeEffectSpecifiers<Node: EffectSpecifiersSyntax>(_ node: Node) {
    before(node.asyncSpecifier, tokens: .break)
    before(node.throwsClause?.throwsSpecifier, tokens: .break)
    // Keep them together if both `async` and `throws` are present.
    if let asyncSpecifier = node.asyncSpecifier, let throwsSpecifier = node.throwsClause?.throwsSpecifier {
      before(asyncSpecifier, tokens: .open)
      after(throwsSpecifier, tokens: .close)
    }
  }

  // MARK: - Property and subscript accessor block nodes

  override func visit(_ node: AccessorDeclListSyntax) -> SyntaxVisitorContinueKind {
    for child in node.dropLast() {
      // If the child doesn't have a body (it's just the `get`/`set` keyword), then we're in a
      // protocol and we want to let them be placed on the same line if possible. Otherwise, we
      // place a newline between each accessor.
      let newlines: NewlineBehavior = child.body == nil ? .elective : .soft
      after(child.lastToken(viewMode: .sourceAccurate), tokens: .break(.same, size: 1, newlines: newlines))
    }
    return .visitChildren
  }

  override func visit(_ node: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeAttributeList(node.attributes, separateByLineBreaks: config.lineBreakBetweenDeclarationAttributes)
    arrangeBracesAndContents(of: node.body, contentsKeyPath: \.statements)
    return .visitChildren
  }

  override func visit(_ node: AccessorParametersSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  // MARK: - Control flow statement nodes

  override func visit(_ node: LabeledStmtSyntax) -> SyntaxVisitorContinueKind {
    after(node.colon, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: IfExprSyntax) -> SyntaxVisitorContinueKind {
    // There may be a consistent breaking group around this node, see `CodeBlockItemSyntax`. This
    // group is necessary so that breaks around and inside of the conditions aren't forced to break
    // when the if-stmt spans multiple lines.
    before(node.conditions.firstToken(viewMode: .sourceAccurate), tokens: .open)
    after(node.conditions.lastToken(viewMode: .sourceAccurate), tokens: .close)

    after(node.ifKeyword, tokens: .space)

    // Add break groups, using open continuation breaks, around any conditions after the first so
    // that continuations inside of the conditions can stack in addition to continuations between
    // the conditions. There are no breaks around the first condition because if-statements look
    // better without a break between the "if" and the first condition.
    for condition in node.conditions.dropFirst() {
      before(condition.firstToken(viewMode: .sourceAccurate), tokens: .break(.open(kind: .continuation), size: 0))
      after(condition.lastToken(viewMode: .sourceAccurate), tokens: .break(.close(mustBreak: false), size: 0))
    }

    arrangeBracesAndContents(of: node.body, contentsKeyPath: \.statements)

    if let elseKeyword = node.elseKeyword {
      // Add a token before the else keyword. Breaking before `else` is explicitly allowed when
      // there's a comment.
      if config.lineBreakBeforeControlFlowKeywords {
        before(elseKeyword, tokens: .break(.same, newlines: .soft))
      } else if elseKeyword.hasPrecedingLineComment {
        before(elseKeyword, tokens: .break(.same, size: 1))
      } else {
        before(elseKeyword, tokens: .space)
      }

      // Breaks are only allowed after `else` when there's a comment; otherwise there shouldn't be
      // any newlines between `else` and the open brace or a following `if`.
      if let tokenAfterElse = elseKeyword.nextToken(viewMode: .all),
        tokenAfterElse.hasPrecedingLineComment
      {
        after(node.elseKeyword, tokens: .break(.same, size: 1))
      } else if let elseBody = node.elseBody, elseBody.is(IfExprSyntax.self) {
        after(node.elseKeyword, tokens: .space)
      }
    }

    arrangeBracesAndContents(of: node.elseBody?.as(CodeBlockSyntax.self), contentsKeyPath: \.statements)

    return .visitChildren
  }

  override func visit(_ node: GuardStmtSyntax) -> SyntaxVisitorContinueKind {
    after(node.guardKeyword, tokens: .space)

    // Add break groups, using open continuation breaks, around all conditions so that continuations
    // inside of the conditions can stack in addition to continuations between the conditions.
    for condition in node.conditions {
      before(condition.firstToken(viewMode: .sourceAccurate), tokens: .break(.open(kind: .continuation), size: 0))
      after(condition.lastToken(viewMode: .sourceAccurate), tokens: .break(.close(mustBreak: false), size: 0))
    }

    before(node.elseKeyword, tokens: .break(.reset), .open)
    after(node.elseKeyword, tokens: .space)
    before(node.body.leftBrace, tokens: .close)

    arrangeBracesAndContents(
      of: node.body,
      contentsKeyPath: \.statements,
      shouldResetBeforeLeftBrace: false
    )

    return .visitChildren
  }

  override func visit(_ node: ForStmtSyntax) -> SyntaxVisitorContinueKind {
    // If we have a `(try) await` or `unsafe` clause, allow breaking after the `for` so that the
    // modifiers can fall onto the next line if needed, and if multiple modifiers are present, keep
    // them together. Otherwise, keep `for` glued to the token after it so that we break somewhere
    // later on the line.
    let modifiers = [node.tryKeyword, node.awaitKeyword, node.unsafeKeyword].compactMap { $0 }
    if let first = modifiers.first, let last = modifiers.last {
      after(node.forKeyword, tokens: .break)
      if modifiers.count == 1 {
        after(first, tokens: .break)
      } else {
        before(first, tokens: .open)
        for modifier in modifiers.dropLast() {
          after(modifier, tokens: .break)
        }
        after(last, tokens: .close, .break)
      }
    } else {
      after(node.forKeyword, tokens: .space)
    }

    after(node.caseKeyword, tokens: .space)
    before(node.inKeyword, tokens: .break)
    after(node.inKeyword, tokens: .space)

    if let typeAnnotation = node.typeAnnotation {
      after(
        typeAnnotation.colon,
        tokens: .break(.open(kind: .continuation), newlines: .elective(ignoresDiscretionary: true))
      )
      after(typeAnnotation.lastToken(viewMode: .sourceAccurate), tokens: .break(.close(mustBreak: false), size: 0))
    }

    arrangeBracesAndContents(of: node.body, contentsKeyPath: \.statements)

    return .visitChildren
  }

  override func visit(_ node: WhileStmtSyntax) -> SyntaxVisitorContinueKind {
    after(node.whileKeyword, tokens: .space)

    // Add break groups, using open continuation breaks, around any conditions after the first so
    // that continuations inside of the conditions can stack in addition to continuations between
    // the conditions. There are no breaks around the first condition because there was historically
    // not break after the while token and adding such a break would cause excessive changes to
    // previously formatted code.
    // This has the side effect that the label + `while` + tokens up to the first break in the first
    // condition could be longer than the column limit since there are no breaks between the label
    // or while token.
    for condition in node.conditions.dropFirst() {
      before(condition.firstToken(viewMode: .sourceAccurate), tokens: .break(.open(kind: .continuation), size: 0))
      after(condition.lastToken(viewMode: .sourceAccurate), tokens: .break(.close(mustBreak: false), size: 0))
    }

    arrangeBracesAndContents(of: node.body, contentsKeyPath: \.statements)

    return .visitChildren
  }

  override func visit(_ node: RepeatStmtSyntax) -> SyntaxVisitorContinueKind {
    arrangeBracesAndContents(of: node.body, contentsKeyPath: \.statements)

    if config.lineBreakBeforeControlFlowKeywords {
      before(node.whileKeyword, tokens: .break(.same), .open)
      after(node.condition.lastToken(viewMode: .sourceAccurate), tokens: .close)
    } else {
      // The length of the condition needs to force the breaks around the braces of the repeat
      // stmt's body, so that there's always a break before the right brace when the while &
      // condition is too long to be on one line.
      before(node.whileKeyword, tokens: .space)
      // The `open` token occurs after the ending tokens for the braced `body` node.
      before(node.body.rightBrace, tokens: .open)
      after(node.condition.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    after(node.whileKeyword, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: DoStmtSyntax) -> SyntaxVisitorContinueKind {
    if node.throwsClause != nil {
      after(node.doKeyword, tokens: .break(.same, size: 1))
    }
    arrangeBracesAndContents(of: node.body, contentsKeyPath: \.statements)
    return .visitChildren
  }

  override func visit(_ node: CatchClauseSyntax) -> SyntaxVisitorContinueKind {
    let catchPrecedingBreak =
      config.lineBreakBeforeControlFlowKeywords
      ? Token.break(.same, newlines: .soft) : Token.space
    before(node.catchKeyword, tokens: catchPrecedingBreak)

    // If there are multiple items in the `catch` clause, wrap each in open/close breaks so that
    // their internal breaks stack correctly. Otherwise, if there is only a single clause, use the
    // old (pre-SE-0276) behavior (a fixed space after the `catch` keyword).
    if node.catchItems.count > 1 {
      for catchItem in node.catchItems {
        // If the item has no pattern (it consists solely of a `where` clause),
        // skip emitting a break before it. `WhereClauseSyntax` will emit its
        // own break before the `where` keyword, and emitting one here too
        // would produce duplicate whitespace.
        if catchItem.pattern != nil {
          before(catchItem.firstToken(viewMode: .sourceAccurate), tokens: .break(.open(kind: .continuation)))
        }
        after(catchItem.lastToken(viewMode: .sourceAccurate), tokens: .break(.close(mustBreak: false), size: 0))
      }
    } else if let onlyItem = node.catchItems.first, onlyItem.pattern != nil {
      // Same rationale as above: When the single catch item has no pattern,
      // the `where` clause's own preceding break already separates it from
      // `catch`. Emitting a space here would produce duplicate whitespace.
      before(node.catchItems.firstToken(viewMode: .sourceAccurate), tokens: .space)
    }

    arrangeBracesAndContents(of: node.body, contentsKeyPath: \.statements)

    return .visitChildren
  }

  override func visit(_ node: DeferStmtSyntax) -> SyntaxVisitorContinueKind {
    arrangeBracesAndContents(of: node.body, contentsKeyPath: \.statements)
    return .visitChildren
  }

  override func visit(_ node: BreakStmtSyntax) -> SyntaxVisitorContinueKind {
    before(node.label, tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: ReturnStmtSyntax) -> SyntaxVisitorContinueKind {
    if let expression = node.expression {
      if leftmostMultilineStringLiteral(of: expression) != nil {
        before(expression.firstToken(viewMode: .sourceAccurate), tokens: .break(.open))
        after(expression.lastToken(viewMode: .sourceAccurate), tokens: .break(.close(mustBreak: false)))
      } else {
        before(expression.firstToken(viewMode: .sourceAccurate), tokens: .break)
      }
    }
    return .visitChildren
  }

  override func visit(_ node: ThrowStmtSyntax) -> SyntaxVisitorContinueKind {
    before(node.expression.firstToken(viewMode: .sourceAccurate), tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: ContinueStmtSyntax) -> SyntaxVisitorContinueKind {
    before(node.label, tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: SwitchExprSyntax) -> SyntaxVisitorContinueKind {
    before(node.switchKeyword, tokens: .open)
    after(node.switchKeyword, tokens: .space)
    before(node.leftBrace, tokens: .break(.reset))
    after(node.leftBrace, tokens: .close)

    // An if-configuration clause around a switch-case encloses the case's node, so an
    // if-configuration clause requires a break here in order to be allowed on a new line.
    for ifConfigDecl in node.cases where ifConfigDecl.is(IfConfigDeclSyntax.self) {
      if config.indentSwitchCaseLabels {
        before(ifConfigDecl.firstToken(viewMode: .sourceAccurate), tokens: .break(.open))
        after(ifConfigDecl.lastToken(viewMode: .sourceAccurate), tokens: .break(.close, size: 0))
      } else {
        before(ifConfigDecl.firstToken(viewMode: .sourceAccurate), tokens: .break(.same))
      }
    }

    let newlines: NewlineBehavior =
      areBracesCompletelyEmpty(node, contentsKeyPath: \.cases) ? .elective : .soft
    before(node.rightBrace, tokens: .break(.same, size: 0, newlines: newlines))

    return .visitChildren
  }

  override func visit(_ node: SwitchCaseSyntax) -> SyntaxVisitorContinueKind {
    // If switch/case labels were configured to be indented, use an `open` break; otherwise, use
    // the default `same` break.
    let openBreak: Token
    if config.indentSwitchCaseLabels {
      openBreak = .break(.open, newlines: .elective)
    } else {
      openBreak = .break(.same, newlines: .soft)
    }
    before(node.firstToken(viewMode: .sourceAccurate), tokens: openBreak)

    after(node.attribute?.lastToken(viewMode: .sourceAccurate), tokens: .space)
    after(node.label.lastToken(viewMode: .sourceAccurate), tokens: .break(.reset, size: 0), .break(.open), .open)

    // If switch/case labels were configured to be indented, insert an extra `close` break after
    // the case body to match the `open` break above
    var afterLastTokenTokens: [Token] = [.break(.close, size: 0), .close]
    if config.indentSwitchCaseLabels {
      afterLastTokenTokens.append(.break(.close, size: 0))
    }

    // If the case contains statements, add the closing tokens after the last token of the case.
    // Otherwise, add the closing tokens before the next case (or the end of the switch) to have the
    // same effect. If instead the opening and closing tokens were omitted completely in the absence
    // of statements, comments within the empty case would be incorrectly indented to the same level
    // as the case label.
    if node.label.lastToken(viewMode: .sourceAccurate) != node.lastToken(viewMode: .sourceAccurate) {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: afterLastTokenTokens)
    } else {
      before(node.nextToken(viewMode: .sourceAccurate), tokens: afterLastTokenTokens)
    }

    return .visitChildren
  }

  override func visit(_ node: SwitchCaseLabelSyntax) -> SyntaxVisitorContinueKind {
    before(node.caseKeyword, tokens: .open)
    after(node.caseKeyword, tokens: .space)

    // If an item with a `where` clause follows an item without a `where` clause, the compiler emits
    // a warning telling the user that they should insert a newline between them to disambiguate
    // their appearance. We enforce that "requirement" here to avoid spurious warnings, especially
    // following a `NoCasesWithOnlyFallthrough` transformation that might merge cases.
    let caseItems = Array(node.caseItems)
    for (index, item) in caseItems.enumerated() {
      before(item.firstToken(viewMode: .sourceAccurate), tokens: .open)
      if let trailingComma = item.trailingComma {
        // Insert a newline before the next item if it has a where clause and this item doesn't.
        let nextItemHasWhereClause =
          index + 1 < caseItems.endIndex && caseItems[index + 1].whereClause != nil
        let requiresNewline = item.whereClause == nil && nextItemHasWhereClause
        let newlines: NewlineBehavior = requiresNewline ? .soft : .elective
        after(trailingComma, tokens: .close, .break(.continue, size: 1, newlines: newlines))
      } else {
        after(item.lastToken(viewMode: .sourceAccurate), tokens: .close)
      }
    }

    after(node.colon, tokens: .close)
    closingDelimiterTokens.insert(node.colon)
    return .visitChildren
  }

  override func visit(_ node: YieldStmtSyntax) -> SyntaxVisitorContinueKind {
    // As of https://github.com/swiftlang/swift-syntax/pull/895, the token following a `yield` keyword
    // *must* be on the same line, so we cannot break here.
    after(node.yieldKeyword, tokens: .space)
    return .visitChildren
  }

  // TODO: - Other nodes (yet to be organized)

  override func visit(_ node: DeclNameArgumentsSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftParen, tokens: .break(.open, size: 0), .open(argumentListConsistency()))
    before(node.rightParen, tokens: .break(.close(mustBreak: false), size: 0), .close)
    insertTokens(.break(.same, size: 0), betweenElementsOf: node.arguments)
    return .visitChildren
  }

  override func visit(_ node: TupleExprSyntax) -> SyntaxVisitorContinueKind {
    // We'll do nothing if it's a zero-element tuple, because we just want to keep the empty `()`
    // together.
    let elementCount = node.elements.count

    if elementCount == 1 {
      // A tuple with one element is a parenthesized expression; add a group around it to keep it
      // together when possible, but breaks are handled elsewhere (see calls to
      // `stackedIndentationBehavior`).
      after(node.leftParen, tokens: .open)
      before(node.rightParen, tokens: .close)
      closingDelimiterTokens.insert(node.rightParen)

      // When there's a comment inside of a parenthesized expression, we want to allow the comment
      // to exist at the EOL with the left paren or on its own line. The contents are always
      // indented on the following lines, since parens always create a scope. An open/close break
      // pair isn't used here to avoid forcing the closing paren down onto a new line.
      if node.leftParen.nextToken(viewMode: .all)?.hasPrecedingLineComment ?? false {
        after(node.leftParen, tokens: .break(.continue, size: 0))
      }
    } else if elementCount > 1 {
      // Tuples with more than one element are "true" tuples, and should indent as block structures.
      after(node.leftParen, tokens: .break(.open, size: 0), .open)
      before(node.rightParen, tokens: .break(.close, size: 0), .close)

      insertTokens(.break(.same), betweenElementsOf: node.elements)

      for element in node.elements {
        arrangeAsTupleExprElement(element)
      }
    }

    return .visitChildren
  }

  override func visit(_ node: LabeledExprListSyntax) -> SyntaxVisitorContinueKind {
    if node.parent?.is(AttributeSyntax.self) == true && node.last?.trailingComma == nil {
      return .visitChildren
    }
    markCommaDelimitedRegion(node, isCollectionLiteral: false)
    return .visitChildren
  }

  override func visit(_ node: LabeledExprSyntax) -> SyntaxVisitorContinueKind {
    // Intentionally do nothing here. Since `TupleExprElement`s are used both in tuple expressions
    // and function argument lists, which need to be formatted, differently, those nodes manually
    // loop over the nodes and arrange them in those contexts.
    return .visitChildren
  }

  /// Arranges the given tuple expression element as a tuple element (rather than a function call
  /// argument).
  ///
  /// - Parameter node: The tuple expression element to be arranged.
  private func arrangeAsTupleExprElement(_ node: LabeledExprSyntax) {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    after(node.colon, tokens: .break)
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    if let trailingComma = node.trailingComma {
      closingDelimiterTokens.insert(trailingComma)
    }
  }

  override func visit(_ node: ArrayExprSyntax) -> SyntaxVisitorContinueKind {
    if !node.elements.isEmpty || node.rightSquare.hasAnyPrecedingComment {
      after(node.leftSquare, tokens: .break(.open, size: 0), .open)
      before(node.rightSquare, tokens: .break(.close, size: 0), .close)
    }
    return .visitChildren
  }

  override func visit(_ node: ArrayElementListSyntax) -> SyntaxVisitorContinueKind {
    insertTokens(.break(.same), betweenElementsOf: node)

    for element in node {
      before(element.firstToken(viewMode: .sourceAccurate), tokens: .open)
      after(element.lastToken(viewMode: .sourceAccurate), tokens: .close)
      if let trailingComma = element.trailingComma {
        closingDelimiterTokens.insert(trailingComma)
      }
    }

    markCommaDelimitedRegion(node, isCollectionLiteral: true)
    return .visitChildren
  }

  override func visit(_ node: ArrayElementSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: DictionaryExprSyntax) -> SyntaxVisitorContinueKind {
    // The node's content is either a `DictionaryElementListSyntax` or a `TokenSyntax` for a colon
    // token (for an empty dictionary).
    if !(node.content.as(DictionaryElementListSyntax.self)?.isEmpty ?? true)
      || node.content.hasAnyPrecedingComment
      || node.rightSquare.hasAnyPrecedingComment
    {
      after(node.leftSquare, tokens: .break(.open, size: 0), .open)
      before(node.rightSquare, tokens: .break(.close, size: 0), .close)
    }
    return .visitChildren
  }

  override func visit(_ node: DictionaryElementListSyntax) -> SyntaxVisitorContinueKind {
    insertTokens(.break(.same), betweenElementsOf: node)

    for element in node {
      before(element.firstToken(viewMode: .sourceAccurate), tokens: .open)
      after(element.colon, tokens: .break)
      after(element.lastToken(viewMode: .sourceAccurate), tokens: .close)
      if let trailingComma = element.trailingComma {
        closingDelimiterTokens.insert(trailingComma)
      }
    }

    markCommaDelimitedRegion(node, isCollectionLiteral: true)
    return .visitChildren
  }

  override func visit(_ node: DictionaryTypeSyntax) -> SyntaxVisitorContinueKind {
    after(node.colon, tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: DictionaryElementSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
    preVisitInsertingContextualBreaks(node)
    return .visitChildren
  }

  override func visitPost(_ node: MemberAccessExprSyntax) {
    clearContextualBreakState(node)
  }

  override func visit(_ node: PostfixIfConfigExprSyntax) -> SyntaxVisitorContinueKind {
    preVisitInsertingContextualBreaks(node)
    return .visitChildren
  }

  override func visitPost(_ node: PostfixIfConfigExprSyntax) {
    clearContextualBreakState(node)
  }

  override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    preVisitInsertingContextualBreaks(node)

    // If there are multiple trailing closures, force all the closures in the call to break.
    if !node.additionalTrailingClosures.isEmpty {
      if let closure = node.trailingClosure {
        forcedBreakingClosures.insert(closure.id)
      }
      for additionalTrailingClosure in node.additionalTrailingClosures {
        forcedBreakingClosures.insert(additionalTrailingClosure.closure.id)
      }
    }

    if let calledMemberAccessExpr = node.calledExpression.as(MemberAccessExprSyntax.self) {
      if let base = calledMemberAccessExpr.base, base.is(DeclReferenceExprSyntax.self) {
        // When this function call is wrapped by a keyword-modified expression, the group applied
        // when visiting that wrapping expression is sufficient. Adding another group here in that
        // case can result in unnecessarily breaking after the modifier keyword.
        if !(base.firstToken(viewMode: .sourceAccurate)?.previousToken(viewMode: .all)?.parent?.isProtocol(
          KeywordModifiedExprSyntaxProtocol.self
        ) ?? false) {
          before(base.firstToken(viewMode: .sourceAccurate), tokens: .open)
          after(calledMemberAccessExpr.declName.baseName.lastToken(viewMode: .sourceAccurate), tokens: .close)
        }
      }
    }

    let arguments = node.arguments

    // If there is a trailing closure, force the right parenthesis down to the next line so it
    // stays with the open curly brace.
    let breakBeforeRightParen =
      (node.trailingClosure != nil && !isCompactSingleFunctionCallArgument(arguments))
      || mustBreakBeforeClosingDelimiter(of: node, argumentListPath: \.arguments)

    before(
      node.trailingClosure?.leftBrace,
      tokens: .break(.same, newlines: .elective(ignoresDiscretionary: true))
    )

    arrangeFunctionCallArgumentList(
      arguments,
      leftDelimiter: node.leftParen,
      rightDelimiter: node.rightParen,
      forcesBreakBeforeRightDelimiter: breakBeforeRightParen
    )

    return .visitChildren
  }

  override func visitPost(_ node: FunctionCallExprSyntax) {
    clearContextualBreakState(node)
  }

  override func visit(
    _ node: MultipleTrailingClosureElementSyntax
  ) -> SyntaxVisitorContinueKind {
    before(node.label, tokens: .space)
    after(node.colon, tokens: .space)
    return .visitChildren
  }

  /// Arrange the given argument list (or equivalently, tuple expression list) as a list of function
  /// arguments.
  ///
  /// - Parameters:
  ///   - arguments: The argument list/tuple expression list to arrange.
  ///   - leftDelimiter: The left parenthesis or bracket surrounding the arguments, if any.
  ///   - rightDelimiter: The right parenthesis or bracket surrounding the arguments, if any.
  ///   - forcesBreakBeforeRightDelimiter: True if a line break should be forced before the right
  ///     right delimiter if a line break occurred after the left delimiter, or false if the right
  ///     delimiter is allowed to hang on the same line as the final argument. # ignore-unacceptable-language
  private func arrangeFunctionCallArgumentList(
    _ arguments: LabeledExprListSyntax,
    leftDelimiter: TokenSyntax?,
    rightDelimiter: TokenSyntax?,
    forcesBreakBeforeRightDelimiter: Bool
  ) {
    if !arguments.isEmpty {
      var afterLeftDelimiter: [Token] = [.break(.open, size: 0)]
      var beforeRightDelimiter: [Token] = [
        .break(.close(mustBreak: forcesBreakBeforeRightDelimiter), size: 0)
      ]

      if shouldGroupAroundArgumentList(arguments) {
        afterLeftDelimiter.append(.open(argumentListConsistency()))
        beforeRightDelimiter.append(.close)
      }

      after(leftDelimiter, tokens: afterLeftDelimiter)
      before(rightDelimiter, tokens: beforeRightDelimiter)
    }

    let shouldGroupAroundArgument = !isCompactSingleFunctionCallArgument(arguments)
    for argument in arguments {
      if let trailingComma = argument.trailingComma {
        closingDelimiterTokens.insert(trailingComma)
      }
      arrangeAsFunctionCallArgument(argument, shouldGroup: shouldGroupAroundArgument)
    }
  }

  /// Arranges the given tuple expression element as a function call argument.
  ///
  /// - Parameters:
  ///   - node: The tuple expression element.
  ///   - shouldGroup: If true, group around the argument to prefer keeping it together if possible.
  private func arrangeAsFunctionCallArgument(
    _ node: LabeledExprSyntax,
    shouldGroup: Bool
  ) {
    if shouldGroup {
      before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    }

    var additionalEndTokens = [Token]()
    if let colon = node.colon {
      // If we have an open delimiter following the colon, use a space instead of a continuation
      // break so that we don't awkwardly shift the delimiter down and indent it further if it
      // wraps.
      var tokensAfterColon: [Token] = [
        startsWithOpenDelimiter(Syntax(node.expression)) ? .space : .break
      ]

      if leftmostMultilineStringLiteral(of: node.expression) != nil {
        tokensAfterColon.append(.break(.open(kind: .block), size: 0))
        additionalEndTokens = [.break(.close(mustBreak: false), size: 0)]
      }

      after(colon, tokens: tokensAfterColon)
    }

    if let trailingComma = node.trailingComma {
      before(trailingComma, tokens: additionalEndTokens)
      var afterTrailingComma: [Token] = [.break(.same)]
      if shouldGroup {
        afterTrailingComma.insert(.close, at: 0)
      }
      after(trailingComma, tokens: afterTrailingComma)
    } else if shouldGroup {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: additionalEndTokens + [.close])
    }
  }

  override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
    let newlineBehavior: NewlineBehavior
    if forcedBreakingClosures.remove(node.id) != nil || node.statements.count > 1 {
      newlineBehavior = .soft
    } else {
      newlineBehavior = .elective
    }

    if let signature = node.signature {
      after(node.leftBrace, tokens: .break(.open))
      if node.statements.count > 0 {
        after(signature.inKeyword, tokens: .break(.same, newlines: newlineBehavior))
      } else {
        after(signature.inKeyword, tokens: .break(.same, size: 0, newlines: newlineBehavior))
      }
      before(node.rightBrace, tokens: .break(.close))
    } else {
      // Closures without signatures can have their contents laid out identically to any other
      // braced structure. The leading reset is skipped because the layout depends on whether it is
      // a trailing closure of a function call (in which case that function call supplies the reset)
      // or part of some other expression (where we want that expression's same/continue behavior to
      // apply).
      arrangeBracesAndContents(
        of: node,
        contentsKeyPath: \.statements,
        shouldResetBeforeLeftBrace: false,
        openBraceNewlineBehavior: newlineBehavior
      )
    }
    return .visitChildren
  }

  override func visit(_ node: ClosureShorthandParameterSyntax) -> SyntaxVisitorContinueKind {
    after(node.trailingComma, tokens: .break(.same))
    return .visitChildren
  }

  override func visit(_ node: ClosureSignatureSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)

    arrangeAttributeList(
      node.attributes,
      suppressFinalBreak: node.parameterClause == nil && node.capture == nil
    )

    if let parameterClause = node.parameterClause {
      // We unconditionally put a break before the `in` keyword below, so we should only put a break
      // after the capture list's right bracket if there are arguments following it or we'll end up
      // with an extra space if the line doesn't wrap.
      after(node.capture?.rightSquare, tokens: .break(.same))

      // When it's parenthesized, the parameterClause is a `ParameterClauseSyntax`. Otherwise, it's a
      // `ClosureParamListSyntax`. The parenthesized version is wrapped in open/close breaks so that
      // the parens create an extra level of indentation.
      if let closureParameterClause = parameterClause.as(ClosureParameterClauseSyntax.self) {
        // Whether we should prioritize keeping ") throws -> <return_type>" together. We can only do
        // this if the closure has arguments.
        let keepOutputTogether =
          !closureParameterClause.parameters.isEmpty && config.prioritizeKeepingFunctionOutputTogether

        // Keep the output together by grouping from the right paren to the end of the output.
        if keepOutputTogether {
          // Due to visitation order, the matching .open break is added in ParameterClauseSyntax.
          // Since the output clause is optional but the in-token is required, placing the .close
          // before `inTok` ensures the close gets into the token stream.
          before(node.inKeyword, tokens: .close)
        } else {
          // Group outside of the parens, so that the argument list together, preferring to break
          // between the argument list and the output.
          before(parameterClause.firstToken(viewMode: .sourceAccurate), tokens: .open)
          after(parameterClause.lastToken(viewMode: .sourceAccurate), tokens: .close)
        }

        arrangeClosureParameterClause(closureParameterClause, forcesBreakBeforeRightParen: true)
      } else {
        // Group around the arguments, but don't use open/close breaks because there are no parens
        // to create a new scope.
        before(parameterClause.firstToken(viewMode: .sourceAccurate), tokens: .open(argumentListConsistency()))
        after(parameterClause.lastToken(viewMode: .sourceAccurate), tokens: .close)
      }
    }

    before(node.returnClause?.arrow, tokens: .break)
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    before(node.inKeyword, tokens: .break(.same))
    return .visitChildren
  }

  override func visit(_ node: ClosureCaptureClauseSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftSquare, tokens: .break(.open, size: 0), .open)
    before(node.rightSquare, tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: ClosureCaptureListSyntax) -> SyntaxVisitorContinueKind {
    markCommaDelimitedRegion(node, isCollectionLiteral: false)
    return .visitChildren
  }

  override func visit(_ node: ClosureCaptureSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    after(node.specifier?.lastToken(viewMode: .sourceAccurate), tokens: .break)
    if let trailingComma = node.trailingComma {
      before(trailingComma, tokens: .close)
      after(trailingComma, tokens: .break(.same))
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind {
    preVisitInsertingContextualBreaks(node)

    if let calledMemberAccessExpr = node.calledExpression.as(MemberAccessExprSyntax.self) {
      if let base = calledMemberAccessExpr.base, base.is(DeclReferenceExprSyntax.self) {
        before(base.firstToken(viewMode: .sourceAccurate), tokens: .open)
        after(calledMemberAccessExpr.declName.baseName.lastToken(viewMode: .sourceAccurate), tokens: .close)
      }
    }

    let arguments = node.arguments

    // If there is a trailing closure, force the right bracket down to the next line so it stays
    // with the open curly brace.
    let breakBeforeRightBracket =
      node.trailingClosure != nil
      || mustBreakBeforeClosingDelimiter(of: node, argumentListPath: \.arguments)

    before(
      node.trailingClosure?.leftBrace,
      tokens: .break(.same, newlines: .elective(ignoresDiscretionary: true))
    )

    arrangeFunctionCallArgumentList(
      arguments,
      leftDelimiter: node.leftSquare,
      rightDelimiter: node.rightSquare,
      forcesBreakBeforeRightDelimiter: breakBeforeRightBracket
    )

    return .visitChildren
  }

  override func visitPost(_ node: SubscriptCallExprSyntax) {
    clearContextualBreakState(node)
  }

  override func visit(_ node: ExpressionSegmentSyntax) -> SyntaxVisitorContinueKind {
    // TODO: For now, just use the raw text of the node and don't try to format it deeper. In the
    // future, we should find a way to format the expression but without wrapping so that at least
    // internal whitespace is fixed.
    appendToken(.syntax(node.description))
    // Visiting children is not needed here.
    return .skipChildren
  }

  override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeAttributeList(node.attributes, separateByLineBreaks: config.lineBreakBetweenDeclarationAttributes)

    before(
      node.trailingClosure?.leftBrace,
      tokens: .break(.same, newlines: .elective(ignoresDiscretionary: true))
    )

    arrangeFunctionCallArgumentList(
      node.arguments,
      leftDelimiter: node.leftParen,
      rightDelimiter: node.rightParen,
      forcesBreakBeforeRightDelimiter: false
    )
    return .visitChildren
  }

  override func visit(_ node: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
    let arguments = node.arguments

    // If there is a trailing closure, force the right parenthesis down to the next line so it
    // stays with the open curly brace.
    let breakBeforeRightParen =
      (node.trailingClosure != nil && !isCompactSingleFunctionCallArgument(arguments))
      || mustBreakBeforeClosingDelimiter(of: node, argumentListPath: \.arguments)

    before(
      node.trailingClosure?.leftBrace,
      tokens: .break(.same, newlines: .elective(ignoresDiscretionary: true))
    )

    arrangeFunctionCallArgumentList(
      arguments,
      leftDelimiter: node.leftParen,
      rightDelimiter: node.rightParen,
      forcesBreakBeforeRightDelimiter: breakBeforeRightParen
    )
    return .visitChildren
  }

  override func visit(_ node: ClosureParameterClauseSyntax) -> SyntaxVisitorContinueKind {
    // Prioritize keeping ") throws -> <return_type>" together. We can only do this if the function
    // has arguments.
    if !node.parameters.isEmpty && config.prioritizeKeepingFunctionOutputTogether {
      // Due to visitation order, this .open corresponds to a .close added in FunctionDeclSyntax
      // or SubscriptDeclSyntax.
      before(node.rightParen, tokens: .open)
    }

    return .visitChildren
  }

  override func visit(_ node: EnumCaseParameterClauseSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: EnumCaseParameterListSyntax) -> SyntaxVisitorContinueKind {
    markCommaDelimitedRegion(node, isCollectionLiteral: false)
    return .visitChildren
  }

  override func visit(_ node: FunctionParameterClauseSyntax) -> SyntaxVisitorContinueKind {
    // Prioritize keeping ") throws -> <return_type>" together. We can only do this if the function
    // has arguments.
    if !node.parameters.isEmpty && config.prioritizeKeepingFunctionOutputTogether {
      // Due to visitation order, this .open corresponds to a .close added in FunctionDeclSyntax
      // or SubscriptDeclSyntax.
      before(node.rightParen, tokens: .open)
    }

    return .visitChildren
  }

  override func visit(_ node: FunctionParameterListSyntax) -> SyntaxVisitorContinueKind {
    markCommaDelimitedRegion(node, isCollectionLiteral: false)
    return .visitChildren
  }

  override func visit(_ node: ClosureParameterSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    arrangeAttributeList(node.attributes)
    before(
      node.secondName,
      tokens: .break(.continue, newlines: .elective(ignoresDiscretionary: true))
    )
    after(node.colon, tokens: .break)

    if let trailingComma = node.trailingComma {
      after(trailingComma, tokens: .close, .break(.same))
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: EnumCaseParameterSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    before(
      node.secondName,
      tokens: .break(.continue, newlines: .elective(ignoresDiscretionary: true))
    )
    after(node.colon, tokens: .break)

    if let trailingComma = node.trailingComma {
      after(trailingComma, tokens: .close, .break(.same))
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: FunctionParameterSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    arrangeAttributeList(node.attributes)
    before(
      node.secondName,
      tokens: .break(.continue, newlines: .elective(ignoresDiscretionary: true))
    )
    after(node.colon, tokens: .break)

    if let trailingComma = node.trailingComma {
      after(trailingComma, tokens: .close, .break(.same))
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: ReturnClauseSyntax) -> SyntaxVisitorContinueKind {
    if node.parent?.is(FunctionTypeSyntax.self) ?? false {
      // `FunctionTypeSyntax` used to not use `ReturnClauseSyntax` and had
      // slightly different formatting behavior than the normal
      // `ReturnClauseSyntax`. To maintain the previous formatting behavior,
      // add a special case.
      before(node.arrow, tokens: .break)
      before(node.type.firstToken(viewMode: .sourceAccurate), tokens: .break)
    } else {
      after(node.arrow, tokens: .space)
    }

    // Member type identifier is used when the return type is a member of another type. Add a group
    // here so that the base, dot, and member type are kept together when they fit.
    if node.type.is(MemberTypeSyntax.self) {
      before(node.type.firstToken(viewMode: .sourceAccurate), tokens: .open)
      after(node.type.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: IfConfigDeclSyntax) -> SyntaxVisitorContinueKind {
    // there has to be a break after an #endif
    let newlines: NewlineBehavior
    if node.parent?.is(AttributeListSyntax.self) == true {
      newlines = .elective
    } else if isNestedInPostfixIfConfig(node: Syntax(node)) {
      newlines = config.respectsExistingLineBreaks ? .elective : .soft
    } else {
      newlines = .soft
    }
    after(node.poundEndif, tokens: .break(.same, size: 0, newlines: newlines))
    return .visitChildren
  }

  override func visit(_ node: IfConfigClauseSyntax) -> SyntaxVisitorContinueKind {
    switch node.poundKeyword.tokenKind {
    case .poundIf, .poundElseif:
      after(node.poundKeyword, tokens: .space)
    case .poundElse:
      break
    default:
      preconditionFailure()
    }

    let breakKindOpen: BreakKind
    let breakKindClose: BreakKind
    if config.indentConditionalCompilationBlocks {
      breakKindOpen = .open
      breakKindClose = .close
    } else {
      breakKindOpen = .same
      breakKindClose = .same
    }

    let tokenToOpenWith = node.condition?.lastToken(viewMode: .sourceAccurate) ?? node.poundKeyword
    after(tokenToOpenWith, tokens: .break(breakKindOpen), .open)

    // Unlike other code blocks, where we may want a single statement to be laid out on the same
    // line as a parent construct, the content of an `#if` block must always be on its own line;
    // the newline token inserted at the end enforces this.
    //
    // The closing tokens are normally attached after the last token of the body. If that last token
    // belongs to a formatter-ignored item, however, it is never visited (its node is emitted as a
    // single verbatim token), so an `after` group on it would be dropped and the `.open` above would
    // be left unclosed. In that case, attach the closing tokens before the following token (the next
    // `#elseif`/`#else`/`#endif`) instead, which is always visited.
    if let lastElemTok = node.elements?.lastToken(viewMode: .sourceAccurate),
      !isFormatterIgnored(lastElemTok)
    {
      after(lastElemTok, tokens: .break(breakKindClose, newlines: .soft), .close)
    } else {
      let tokenAfterBody =
        node.elements?.lastToken(viewMode: .sourceAccurate)?.nextToken(viewMode: .all)
        ?? tokenToOpenWith.nextToken(viewMode: .all)
      before(tokenAfterBody, tokens: .break(breakKindClose, newlines: .soft), .close)
    }

    if !isNestedInPostfixIfConfig(node: Syntax(node)), let condition = node.condition {
      before(
        condition.firstToken(viewMode: .sourceAccurate),
        tokens: .printerControl(kind: .disableBreaking(allowDiscretionary: true))
      )
      after(
        condition.lastToken(viewMode: .sourceAccurate),
        tokens: .printerControl(kind: .enableBreaking),
        .break(.reset, size: 0)
      )
    }

    return .visitChildren
  }

  override func visit(_ node: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: MemberBlockItemListSyntax) -> SyntaxVisitorContinueKind {
    // Skip ignored items, because the tokens after `item.lastToken` would be ignored and leave
    // unclosed open tokens.
    for item in node where !shouldFormatterIgnore(node: Syntax(item)) {
      before(item.firstToken(viewMode: .sourceAccurate), tokens: .open)
      let newlines: NewlineBehavior =
        item != node.last && shouldInsertNewline(basedOn: item.semicolon) ? .soft : .elective
      let resetSize = item.semicolon != nil ? 1 : 0
      after(
        item.lastToken(viewMode: .sourceAccurate),
        tokens: .close,
        .break(.reset, size: resetSize, newlines: newlines)
      )
    }
    return .visitChildren
  }

  override func visit(_ node: MemberBlockItemSyntax) -> SyntaxVisitorContinueKind {
    if shouldFormatterIgnore(node: Syntax(node)) {
      appendFormatterIgnored(node: Syntax(node))
      return .skipChildren
    }
    return .visitChildren
  }

  override func visit(_ node: SourceFileSyntax) -> SyntaxVisitorContinueKind {
    if shouldFormatterIgnore(file: node) {
      appendToken(.verbatim(Verbatim(text: "\(node)", indentingBehavior: .none)))
      return .skipChildren
    }
    after(node.shebang, tokens: .break(.same, newlines: .soft))
    after(node.endOfFileToken, tokens: .break(.same, newlines: .soft))
    return .visitChildren
  }

  override func visit(_ node: EnumCaseDeclSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)

    arrangeAttributeList(node.attributes, separateByLineBreaks: config.lineBreakBetweenDeclarationAttributes)

    after(node.caseKeyword, tokens: .break)
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: OperatorDeclSyntax) -> SyntaxVisitorContinueKind {
    after(node.fixitySpecifier, tokens: .break)
    after(node.operatorKeyword, tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: OperatorPrecedenceAndTypesSyntax) -> SyntaxVisitorContinueKind {
    before(node.colon, tokens: .space)
    after(node.colon, tokens: .break(.open), .open)
    after(
      node.designatedTypes.lastToken(viewMode: .sourceAccurate) ?? node.lastToken(viewMode: .sourceAccurate),
      tokens: .break(.close, size: 0),
      .close
    )
    return .visitChildren
  }

  override func visit(_ node: DesignatedTypeSyntax) -> SyntaxVisitorContinueKind {
    after(node.leadingComma, tokens: .break(.same))
    return .visitChildren
  }

  override func visit(_ node: EnumCaseElementSyntax) -> SyntaxVisitorContinueKind {
    after(node.trailingComma, tokens: .break)

    if let associatedValue = node.parameterClause {
      arrangeEnumCaseParameterClause(associatedValue, forcesBreakBeforeRightParen: false)
    }

    if let initializer = node.rawValue {
      if let (unindentingNode, _, breakKind, shouldGroup) =
        stackedIndentationBehavior(rhs: initializer.value)
      {
        var openTokens: [Token] = [.break(.open(kind: breakKind))]
        if shouldGroup {
          openTokens.append(.open)
        }
        after(initializer.equal, tokens: openTokens)

        var closeTokens: [Token] = [.break(.close(mustBreak: false), size: 0)]
        if shouldGroup {
          closeTokens.append(.close)
        }
        after(unindentingNode.lastToken(viewMode: .sourceAccurate), tokens: closeTokens)
      } else {
        after(initializer.equal, tokens: .break(.continue))
      }
    }

    return .visitChildren
  }

  override func visit(_ node: ObjCSelectorPieceListSyntax) -> SyntaxVisitorContinueKind {
    insertTokens(.break(.same, size: 0), betweenElementsOf: node)
    return .visitChildren
  }

  override func visit(_ node: PrecedenceGroupDeclSyntax) -> SyntaxVisitorContinueKind {
    after(node.precedencegroupKeyword, tokens: .break)
    after(node.name, tokens: .break(.reset))
    after(node.leftBrace, tokens: .break(.open, newlines: .soft))
    before(node.rightBrace, tokens: .break(.close))
    return .visitChildren
  }

  override func visit(_ node: PrecedenceGroupRelationSyntax) -> SyntaxVisitorContinueKind {
    after(node.colon, tokens: .break(.open))
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .break(.close, newlines: .soft))
    return .visitChildren
  }

  override func visit(_ node: PrecedenceGroupAssignmentSyntax) -> SyntaxVisitorContinueKind {
    after(node.colon, tokens: .break(.open))
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .break(.close, newlines: .soft))
    return .visitChildren
  }

  override func visit(_ node: PrecedenceGroupNameSyntax) -> SyntaxVisitorContinueKind {
    after(node.trailingComma, tokens: .break(.same))
    return .visitChildren
  }

  override func visit(_ node: PrecedenceGroupAssociativitySyntax) -> SyntaxVisitorContinueKind {
    after(node.colon, tokens: .break(.open))
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .break(.close, newlines: .soft))
    return .visitChildren
  }

  override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: CodeBlockItemListSyntax) -> SyntaxVisitorContinueKind {
    // Skip ignored items, because the tokens after `item.lastToken` would be ignored and leave
    // unclosed open tokens.
    for item in node where !shouldFormatterIgnore(node: Syntax(item)) {
      before(item.firstToken(viewMode: .sourceAccurate), tokens: .open)
      let newlines: NewlineBehavior =
        item != node.last && shouldInsertNewline(basedOn: item.semicolon) ? .soft : .elective
      let resetSize = item.semicolon != nil ? 1 : 0
      after(
        item.lastToken(viewMode: .sourceAccurate),
        tokens: .close,
        .break(.reset, size: resetSize, newlines: newlines)
      )
    }
    return .visitChildren
  }

  override func visit(_ node: CodeBlockItemSyntax) -> SyntaxVisitorContinueKind {
    if shouldFormatterIgnore(node: Syntax(node)) {
      appendFormatterIgnored(node: Syntax(node))
      return .skipChildren
    }

    // This group applies to a top-level if-stmt so that all of the bodies will have the same
    // breaking behavior.
    if let exprStmt = node.item.as(ExpressionStmtSyntax.self),
      let ifStmt = exprStmt.expression.as(IfExprSyntax.self)
    {
      before(ifStmt.conditions.firstToken(viewMode: .sourceAccurate), tokens: .open(.consistent))
      after(ifStmt.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: GenericParameterClauseSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftAngle, tokens: .break(.open, size: 0), .open(argumentListConsistency()))
    before(node.rightAngle, tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: GenericParameterListSyntax) -> SyntaxVisitorContinueKind {
    markCommaDelimitedRegion(node, isCollectionLiteral: false)
    return .visitChildren
  }

  override func visit(_ node: PrimaryAssociatedTypeClauseSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftAngle, tokens: .break(.open, size: 0), .open(argumentListConsistency()))
    before(node.rightAngle, tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: ArrayTypeSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: InlineArrayTypeSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftSquare, tokens: .break(.open, size: 0), .open)
    before(node.separator, tokens: .space)
    after(node.separator, tokens: .break)
    before(node.rightSquare, tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: TupleTypeSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftParen, tokens: .break(.open, size: 0), .open)
    before(node.rightParen, tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: TupleTypeElementSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    before(
      node.secondName,
      tokens: .break(.continue, newlines: .elective(ignoresDiscretionary: true))
    )
    after(node.colon, tokens: .break)

    if let trailingComma = node.trailingComma {
      after(trailingComma, tokens: .close, .break(.same))
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: FunctionTypeSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftParen, tokens: .break(.open, size: 0), .open)
    before(node.rightParen, tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: GenericArgumentClauseSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftAngle, tokens: .break(.open, size: 0), .open)
    before(node.rightAngle, tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: TuplePatternSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftParen, tokens: .break(.open, size: 0), .open)
    before(node.rightParen, tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: TuplePatternElementListSyntax) -> SyntaxVisitorContinueKind {
    markCommaDelimitedRegion(node, isCollectionLiteral: false)
    return .visitChildren
  }

  override func visit(_ node: TryExprSyntax) -> SyntaxVisitorContinueKind {
    before(
      node.expression.firstToken(viewMode: .sourceAccurate),
      tokens: .break(.continue, newlines: .elective(ignoresDiscretionary: true))
    )

    // Check for an anchor token inside of the expression to end a group starting with the `try`
    // keyword.
    if !(node.parent?.isProtocol(KeywordModifiedExprSyntaxProtocol.self) ?? false),
      let anchorToken = connectingTokenForKeywordModifiedExpr(inSubExpr: node.expression)
    {
      before(node.tryKeyword, tokens: .open)
      after(anchorToken, tokens: .close)
    }

    return .visitChildren
  }

  override func visit(_ node: AwaitExprSyntax) -> SyntaxVisitorContinueKind {
    before(
      node.expression.firstToken(viewMode: .sourceAccurate),
      tokens: .break(.continue, newlines: .elective(ignoresDiscretionary: true))
    )

    // Check for an anchor token inside of the expression to end a group starting with the `await`
    // keyword.
    if !(node.parent?.isProtocol(KeywordModifiedExprSyntaxProtocol.self) ?? false),
      let anchorToken = connectingTokenForKeywordModifiedExpr(inSubExpr: node.expression)
    {
      before(node.awaitKeyword, tokens: .open)
      after(anchorToken, tokens: .close)
    }

    return .visitChildren
  }

  override func visit(_ node: UnsafeExprSyntax) -> SyntaxVisitorContinueKind {
    // Unlike `try` and `await`, `unsafe` is a contextual keyword that may not be separated from
    // the following token by a line break. Keep them glued together with `.space`.
    before(node.expression.firstToken(viewMode: .sourceAccurate), tokens: .space)

    // Check for an anchor token inside of the expression to end a group starting with the `unsafe`
    // keyword.
    if !(node.parent?.isProtocol(KeywordModifiedExprSyntaxProtocol.self) ?? false),
      let anchorToken = connectingTokenForKeywordModifiedExpr(inSubExpr: node.expression)
    {
      before(node.unsafeKeyword, tokens: .open)
      after(anchorToken, tokens: .close)
    }

    return .visitChildren
  }

  /// Searches within a subexpression of a keyword-modified expression to find the last token in a
  /// range that should be grouped with the leading keyword modifier.
  ///
  /// - Parameter expr: An expression that is wrapped by a keyword-modified expression.
  /// - Returns: The token that should end the group that is started by the modifier keyword, or
  ///   nil if there should be no group.
  func connectingTokenForKeywordModifiedExpr(inSubExpr expr: ExprSyntax) -> TokenSyntax? {
    if let modifiedExpr = expr.asProtocol(KeywordModifiedExprSyntaxProtocol.self) {
      // If we were called from a keyword-modified expression like `try`, `await`, or `unsafe`,
      // recursively drill into the child expression.
      return connectingTokenForKeywordModifiedExpr(inSubExpr: modifiedExpr.expression)
    }
    if let callingExpr = expr.asProtocol(CallingExprSyntaxProtocol.self) {
      return connectingTokenForKeywordModifiedExpr(inSubExpr: callingExpr.calledExpression)
    }
    if let memberAccessExpr = expr.as(MemberAccessExprSyntax.self), let base = memberAccessExpr.base {
      // When there's a simple base (i.e. identifier), group the entire `try/await <base>.<name>`
      // sequence. This check has to happen here so that the `MemberAccessExprSyntax.name` is
      // available.
      if base.is(DeclReferenceExprSyntax.self) {
        return memberAccessExpr.declName.baseName.lastToken(viewMode: .sourceAccurate)
      }
      return connectingTokenForKeywordModifiedExpr(inSubExpr: base)
    }
    if expr.is(DeclReferenceExprSyntax.self) {
      return expr.lastToken(viewMode: .sourceAccurate)
    }
    return nil
  }

  override func visit(_ node: TypeExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: AttributeSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    switch node.arguments {
    case .argumentList(let argumentList)?:
      if let leftParen = node.leftParen, let rightParen = node.rightParen {
        arrangeFunctionCallArgumentList(
          argumentList,
          leftDelimiter: leftParen,
          rightDelimiter: rightParen,
          forcesBreakBeforeRightDelimiter: false
        )
      }
    case .some:
      // Wrap the attribute's arguments in their own group, so arguments stay together with a higher
      // affinity than the overall attribute (e.g. allows a break after the opening "(" and then
      // having the entire argument list on 1 line). Necessary spaces and breaks are added inside of
      // the argument, using type specific visitor methods.
      after(node.leftParen, tokens: .break(.open, size: 0), .open(argumentListConsistency()))
      before(node.rightParen, tokens: .break(.close, size: 0), .close)
    case nil:
      break
    }
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: AvailabilityArgumentListSyntax) -> SyntaxVisitorContinueKind {
    insertTokens(.break(.same, size: 1), betweenElementsOf: node)
    return .visitChildren
  }

  override func visit(_ node: OriginallyDefinedInAttributeArgumentsSyntax) -> SyntaxVisitorContinueKind {
    after(node.colon.lastToken(viewMode: .sourceAccurate), tokens: .break(.same, size: 1))
    after(node.comma.lastToken(viewMode: .sourceAccurate), tokens: .break(.same, size: 1))
    return .visitChildren
  }

  override func visit(_ node: DocumentationAttributeArgumentSyntax) -> SyntaxVisitorContinueKind {
    after(node.colon, tokens: .break(.same, size: 1))
    return .visitChildren
  }

  override func visit(_ node: AvailabilityLabeledArgumentSyntax) -> SyntaxVisitorContinueKind {
    before(node.label, tokens: .open)

    let tokensAfterColon: [Token]
    let endTokens: [Token]

    if case .string(let string) = node.value,
      string.openingQuote.tokenKind == .multilineStringQuote
    {
      tokensAfterColon =
        [.break(.open(kind: .block), newlines: .elective(ignoresDiscretionary: true))]
      endTokens = [.break(.close(mustBreak: false), size: 0), .close]
    } else {
      tokensAfterColon = [.break(.continue, newlines: .elective(ignoresDiscretionary: true))]
      endTokens = [.close]
    }

    after(node.colon, tokens: tokensAfterColon)
    after(node.value.lastToken(viewMode: .sourceAccurate), tokens: endTokens)
    return .visitChildren
  }

  override func visit(
    _ node: PlatformVersionItemListSyntax
  ) -> SyntaxVisitorContinueKind {
    insertTokens(.break(.same, size: 1), betweenElementsOf: node)
    return .visitChildren
  }

  override func visit(_ node: PlatformVersionSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    after(node.platform, tokens: .break(.continue, size: 1))
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: BackDeployedAttributeArgumentsSyntax) -> SyntaxVisitorContinueKind {
    before(
      node.platforms.firstToken(viewMode: .sourceAccurate),
      tokens: .break(.open, size: 1),
      .open(argumentListConsistency())
    )
    after(
      node.platforms.lastToken(viewMode: .sourceAccurate),
      tokens: .break(.close, size: 0),
      .close
    )
    return .visitChildren
  }

  override func visit(_ node: ConditionElementSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    if let comma = node.trailingComma {
      after(comma, tokens: .close, .break(.same))
      closingDelimiterTokens.insert(comma)
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: InOutExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
    // Import declarations should never be wrapped.
    before(
      node.firstToken(viewMode: .sourceAccurate),
      tokens: .printerControl(kind: .disableBreaking(allowDiscretionary: false))
    )

    arrangeAttributeList(node.attributes)
    after(node.importKeyword, tokens: .space)
    after(node.importKindSpecifier, tokens: .space)

    after(node.lastToken(viewMode: .sourceAccurate), tokens: .printerControl(kind: .enableBreaking))
    return .visitChildren
  }

  override func visit(_ node: KeyPathExprSyntax) -> SyntaxVisitorContinueKind {
    before(node.backslash, tokens: .open)
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: KeyPathComponentSyntax) -> SyntaxVisitorContinueKind {
    // If this is the first component (immediately after the backslash), allow a break after the
    // slash only if a typename follows it. Do not break in the middle of `\.`.
    var breakBeforePeriod = true
    if let keyPathComponents = node.parent?.as(KeyPathComponentListSyntax.self),
      let keyPathExpr = keyPathComponents.parent?.as(KeyPathExprSyntax.self),
      node == keyPathExpr.components.first, keyPathExpr.root == nil
    {
      breakBeforePeriod = false
    }
    if breakBeforePeriod {
      before(node.period, tokens: .break(.continue, size: 0))
    }
    return .visitChildren
  }

  override func visit(_ node: KeyPathSubscriptComponentSyntax) -> SyntaxVisitorContinueKind {
    var breakBeforeRightParen = !isCompactSingleFunctionCallArgument(node.arguments)
    if let component = node.parent?.as(KeyPathComponentSyntax.self) {
      breakBeforeRightParen = !isLastKeyPathComponent(component)
    }

    arrangeFunctionCallArgumentList(
      node.arguments,
      leftDelimiter: node.leftSquare,
      rightDelimiter: node.rightSquare,
      forcesBreakBeforeRightDelimiter: breakBeforeRightParen
    )
    return .visitChildren
  }

  /// Returns a value indicating whether the given key path component was the last component in the
  /// list containing it.
  private func isLastKeyPathComponent(_ component: KeyPathComponentSyntax) -> Bool {
    guard
      let componentList = component.parent?.as(KeyPathComponentListSyntax.self),
      let lastComponent = componentList.last
    else {
      return false
    }
    return component == lastComponent
  }

  override func visit(_ node: TernaryExprSyntax) -> SyntaxVisitorContinueKind {
    // The order of the .open/.close tokens here is intentional. They are normally paired with the
    // corresponding breaks, but in this case, we want to prioritize keeping the entire `? a : b`
    // part together if some part of the ternary wraps, instead of keeping `c ? a` together and
    // wrapping after that.
    before(node.questionMark, tokens: .break(.open(kind: .continuation)), .open)
    after(node.questionMark, tokens: .space)
    before(
      node.colon,
      tokens: .break(.close(mustBreak: false), size: 0),
      .break(.open(kind: .continuation)),
      .open
    )
    after(node.colon, tokens: .space)

    // When the ternary is wrapped in parens, absorb the closing paren into the ternary's group so
    // that it is glued to the last token of the ternary.
    let closeScopeToken: TokenSyntax?
    if let parenExpr = outermostEnclosingNode(from: Syntax(node.elseExpression)) {
      closeScopeToken = parenExpr.lastToken(viewMode: .sourceAccurate)
    } else {
      closeScopeToken = node.elseExpression.lastToken(viewMode: .sourceAccurate)
    }
    after(closeScopeToken, tokens: .break(.close(mustBreak: false), size: 0), .close, .close)
    return .visitChildren
  }

  override func visit(_ node: WhereClauseSyntax) -> SyntaxVisitorContinueKind {
    // We need to special case `where`-clauses associated with `catch` blocks when
    // `lineBreakBeforeControlFlowKeywords == false`, because that's the one situation where we
    // want the `where` keyword to be treated as a continuation; that way, we get this:
    //
    //     } catch LongExceptionName
    //       where longCondition
    //     {
    //       ...
    //     }
    //
    // instead of this:
    //
    //     } catch LongExceptionName
    //     where longCondition {
    //       ...
    //     }
    //
    let wherePrecedingBreak: Token
    if !config.lineBreakBeforeControlFlowKeywords,
      let parent = node.parent, parent.is(CatchItemSyntax.self)
    {
      wherePrecedingBreak = .break(.continue)
    } else {
      wherePrecedingBreak = .break(.same)
    }
    before(node.whereKeyword, tokens: wherePrecedingBreak, .open)
    after(node.whereKeyword, tokens: .break)
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: DeclModifierSyntax) -> SyntaxVisitorContinueKind {
    // Due to the way we currently use spaces after let/var keywords in variable bindings, we need
    // this special exception for `async let` statements to avoid breaking prematurely between the
    // `async` and `let` keywords.
    let breakOrSpace: Token
    if node.name.tokenKind == .keyword(.async) {
      breakOrSpace = .space
    } else {
      breakOrSpace = .break
    }
    after(node.lastToken(viewMode: .sourceAccurate), tokens: breakOrSpace)
    return .visitChildren
  }

  override func visit(_ node: FunctionSignatureSyntax) -> SyntaxVisitorContinueKind {
    before(node.returnClause?.firstToken(viewMode: .sourceAccurate), tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: MetatypeTypeSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: OptionalTypeSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: InfixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
    let binOp = node.operator
    if binOp.is(ArrowExprSyntax.self) {
      // `ArrowExprSyntax` nodes occur when a function type is written in an expression context;
      // for example, `let x = [(Int) throws -> Void]()`. We want to treat those consistently like
      // we do other function return clauses and not treat them as regular binary operators, so
      // handle that behavior there instead.
      return .visitChildren
    }

    let rhs = node.rightOperand
    maybeGroupAroundSubexpression(rhs, combiningOperator: binOp)

    let wrapsBeforeOperator = !isAssigningOperator(binOp)

    if shouldRequireWhitespace(around: binOp) {
      if isAssigningOperator(binOp) {
        var beforeTokens: [Token]

        // If the rhs starts with a parenthesized expression, stack indentation around it.
        // Otherwise, use regular continuation breaks.
        if let (unindentingNode, _, breakKind, shouldGroup) =
          stackedIndentationBehavior(after: binOp, rhs: rhs)
        {
          beforeTokens = [.break(.open(kind: breakKind))]
          var afterTokens: [Token] = [.break(.close(mustBreak: false), size: 0)]
          if shouldGroup {
            beforeTokens.append(.open)
            afterTokens.append(.close)
          }
          after(
            unindentingNode.lastToken(viewMode: .sourceAccurate),
            tokens: afterTokens
          )
        } else {
          beforeTokens = [.break(.continue)]
        }

        // When the RHS is a simple expression, even if is requires multiple lines, we don't add a
        // group so that as much of the expression as possible can stay on the same line as the
        // operator token.
        if isCompoundExpression(rhs) && leftmostMultilineStringLiteral(of: rhs) == nil {
          beforeTokens.append(.open)
          after(rhs.lastToken(viewMode: .sourceAccurate), tokens: .close)
        }

        after(binOp.lastToken(viewMode: .sourceAccurate), tokens: beforeTokens)
      } else if let (unindentingNode, shouldReset, breakKind, shouldGroup) =
        stackedIndentationBehavior(after: binOp, rhs: rhs)
      {
        // For parenthesized expressions and for unparenthesized usages of `&&` and `||`, we don't
        // want to treat all continue breaks the same. If we did, then all operators would line up
        // at the same alignment regardless of whether they were, for example, `&&` or something
        // between a pair of `&&`. To make long expressions/conditionals format more cleanly, we
        // use open-continuation/close pairs around such operators and their right-hand sides so
        // that the continuation breaks inside those scopes "stack", instead of receiving the
        // usual single-level "continuation line or not" behavior.
        var openBreakTokens: [Token] = [.break(.open(kind: breakKind))]
        if shouldGroup {
          openBreakTokens.append(.open)
        }
        if wrapsBeforeOperator {
          before(binOp.firstToken(viewMode: .sourceAccurate), tokens: openBreakTokens)
        } else {
          after(binOp.lastToken(viewMode: .sourceAccurate), tokens: openBreakTokens)
        }

        var closeBreakTokens: [Token] =
          (shouldReset ? [.break(.reset, size: 0)] : [])
          + [.break(.close(mustBreak: false), size: 0)]
        if shouldGroup {
          closeBreakTokens.append(.close)
        }
        after(unindentingNode.lastToken(viewMode: .sourceAccurate), tokens: closeBreakTokens)
      } else {
        if wrapsBeforeOperator {
          before(binOp.firstToken(viewMode: .sourceAccurate), tokens: .break(.continue))
        } else {
          after(binOp.lastToken(viewMode: .sourceAccurate), tokens: .break(.continue))
        }
      }

      if wrapsBeforeOperator {
        after(binOp.lastToken(viewMode: .sourceAccurate), tokens: .space)
      } else {
        before(binOp.firstToken(viewMode: .sourceAccurate), tokens: .space)
      }
    }

    return .visitChildren
  }

  override func visit(_ node: PrefixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: PostfixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: AsExprSyntax) -> SyntaxVisitorContinueKind {
    before(node.asKeyword, tokens: .break(.continue), .open)
    before(node.type.firstToken(viewMode: .sourceAccurate), tokens: .space)
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: IsExprSyntax) -> SyntaxVisitorContinueKind {
    before(node.isKeyword, tokens: .break(.continue), .open)
    before(node.type.firstToken(viewMode: .sourceAccurate), tokens: .space)
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
    preconditionFailure(
      """
      SequenceExpr should have already been folded; found at byte offsets \
      \(node.position.utf8Offset)..<\(node.endPosition.utf8Offset)
      """
    )
  }

  override func visit(_ node: AssignmentExprSyntax) -> SyntaxVisitorContinueKind {
    // Breaks and spaces are inserted at the `InfixOperatorExpr` level.
    return .visitChildren
  }

  override func visit(_ node: BinaryOperatorExprSyntax) -> SyntaxVisitorContinueKind {
    // Breaks and spaces are inserted at the `InfixOperatorExpr` level.
    return .visitChildren
  }

  override func visit(_ node: ArrowExprSyntax) -> SyntaxVisitorContinueKind {
    before(node.arrow, tokens: .break)
    after(node.arrow, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: SuperExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeAttributeList(node.attributes, separateByLineBreaks: config.lineBreakBetweenDeclarationAttributes)

    if node.bindings.count == 1 {
      // If there is only a single binding, don't allow a break between the `let/var` keyword and
      // the identifier; there are better places to break later on.
      after(node.bindingSpecifier, tokens: .space)
    } else {
      // If there is more than one binding, we permit an open-break after `let/var` so that each of
      // the comma-delimited items will potentially receive indentation. We also add a group around
      // the individual bindings to bind them together better. (This is done here, not in
      // `visit(_: PatternBindingSyntax)`, because we only want that behavior when there are
      // multiple bindings.)
      after(node.bindingSpecifier, tokens: .break(.open))

      for binding in node.bindings {
        before(binding.firstToken(viewMode: .sourceAccurate), tokens: .open)
        after(binding.trailingComma, tokens: .break(.same))
        after(binding.lastToken(viewMode: .sourceAccurate), tokens: .close)
      }

      after(node.lastToken(viewMode: .sourceAccurate), tokens: .break(.close, size: 0))
    }

    return .visitChildren
  }

  override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
    // If the type annotation and/or the initializer clause need to wrap, we want those
    // continuations to stack to improve readability. So, we need to keep track of how many open
    // breaks we create (so we can close them at the end of the binding) and also keep track of the
    // right-most token that will anchor the close breaks.
    var closesNeeded: Int = 0
    var closeAfterToken: TokenSyntax? = nil

    if let typeAnnotation = node.typeAnnotation, !typeAnnotation.type.is(MissingTypeSyntax.self) {
      after(
        typeAnnotation.colon,
        tokens: .break(.open(kind: .continuation), newlines: .elective(ignoresDiscretionary: true))
      )
      closesNeeded += 1
      closeAfterToken = typeAnnotation.lastToken(viewMode: .sourceAccurate)
    }
    if let initializer = node.initializer {
      let expr = initializer.value

      if let (unindentingNode, _, breakKind, shouldGroup) = stackedIndentationBehavior(rhs: expr) {
        var openTokens: [Token] = [.break(.open(kind: breakKind))]
        if shouldGroup {
          openTokens.append(.open)
        }
        after(initializer.equal, tokens: openTokens)
        var closeTokens: [Token] = [.break(.close(mustBreak: false), size: 0)]
        if shouldGroup {
          closeTokens.append(.close)
        }
        after(unindentingNode.lastToken(viewMode: .sourceAccurate), tokens: closeTokens)
      } else {
        after(initializer.equal, tokens: .break(.continue))
      }
      closeAfterToken = initializer.lastToken(viewMode: .sourceAccurate)

      // When the RHS is a simple expression, even if is requires multiple lines, we don't add a
      // group so that as much of the expression as possible can stay on the same line as the
      // operator token.
      if isCompoundExpression(expr) && leftmostMultilineStringLiteral(of: expr) == nil {
        before(expr.firstToken(viewMode: .sourceAccurate), tokens: .open)
        after(expr.lastToken(viewMode: .sourceAccurate), tokens: .close)
      }
    }

    if let accessorBlock = node.accessorBlock {
      switch accessorBlock.accessors {
      case .accessors(let accessors):
        arrangeBracesAndContents(
          leftBrace: accessorBlock.leftBrace,
          accessors: accessors,
          rightBrace: accessorBlock.rightBrace
        )
      case .getter:
        arrangeBracesAndContents(of: accessorBlock, contentsKeyPath: \.getterCodeBlockItems)
      }
    } else if let trailingComma = node.trailingComma {
      // If this is one of multiple comma-delimited bindings, move any pending close breaks to
      // follow the comma so that it doesn't get separated from the tokens before it.
      closeAfterToken = trailingComma
      closingDelimiterTokens.insert(trailingComma)
    }

    if closeAfterToken != nil && closesNeeded > 0 {
      let closeTokens = [Token](repeatElement(.break(.close, size: 0), count: closesNeeded))
      after(closeAfterToken, tokens: closeTokens)
    }

    return .visitChildren
  }

  override func visit(_ node: InheritedTypeSyntax) -> SyntaxVisitorContinueKind {
    after(node.trailingComma, tokens: .break(.same))
    return .visitChildren
  }

  override func visit(_ node: IsTypePatternSyntax) -> SyntaxVisitorContinueKind {
    after(node.isKeyword, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeAttributeList(node.attributes, separateByLineBreaks: config.lineBreakBetweenDeclarationAttributes)

    after(node.typealiasKeyword, tokens: .break)

    if let genericWhereClause = node.genericWhereClause {
      before(genericWhereClause.firstToken(viewMode: .sourceAccurate), tokens: .break(.same), .open)
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: TypeInitializerClauseSyntax) -> SyntaxVisitorContinueKind {
    before(node.equal, tokens: .space)
    after(node.equal, tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: AttributedTypeSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)

    let breakToken: Token = .break(.continue, newlines: .elective(ignoresDiscretionary: true))
    for specifier in node.specifiers {
      after(
        specifier.lastToken(viewMode: .sourceAccurate),
        tokens: breakToken
      )
    }
    arrangeAttributeList(node.attributes, suppressFinalBreak: false, lineBreak: breakToken, shouldGroup: false)
    for specifier in node.lateSpecifiers {
      after(
        specifier.lastToken(viewMode: .sourceAccurate),
        tokens: breakToken
      )
    }

    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: NilLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: GenericSpecializationExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: TypeAnnotationSyntax) -> SyntaxVisitorContinueKind {
    before(node.type.firstToken(viewMode: .sourceAccurate), tokens: .open)
    after(node.type.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: SomeOrAnyTypeSyntax) -> SyntaxVisitorContinueKind {
    after(node.someOrAnySpecifier, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: CompositionTypeSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: FallThroughStmtSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: ForceUnwrapExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: GenericArgumentSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    if let trailingComma = node.trailingComma {
      after(trailingComma, tokens: .close, .break(.same))
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: WildcardPatternSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: DeclNameArgumentSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: FloatLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: GenericParameterSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    after(node.specifier, tokens: .break)
    after(node.colon, tokens: .break)
    if let trailingComma = node.trailingComma {
      after(trailingComma, tokens: .close, .break(.same))
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: PrimaryAssociatedTypeSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    if let trailingComma = node.trailingComma {
      after(trailingComma, tokens: .close, .break(.same))
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: PackElementExprSyntax) -> SyntaxVisitorContinueKind {
    // `each` cannot be separated from the following token, or it is parsed as an identifier itself.
    after(node.eachKeyword, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: PackElementTypeSyntax) -> SyntaxVisitorContinueKind {
    // `each` cannot be separated from the following token, or it is parsed as an identifier itself.
    after(node.eachKeyword, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: PackExpansionExprSyntax) -> SyntaxVisitorContinueKind {
    after(node.repeatKeyword, tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: PackExpansionTypeSyntax) -> SyntaxVisitorContinueKind {
    after(node.repeatKeyword, tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: ExpressionPatternSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: ValueBindingPatternSyntax) -> SyntaxVisitorContinueKind {
    after(node.bindingSpecifier, tokens: .break)
    return .visitChildren
  }

  override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: InitializerClauseSyntax) -> SyntaxVisitorContinueKind {
    before(node.equal, tokens: .space)

    // InitializerClauses that are children of a PatternBindingSyntax, EnumCaseElementSyntax, or
    // OptionalBindingConditionSyntax are already handled in the latter node, to ensure that
    // continuations stack appropriately.
    if let parent = node.parent,
      !parent.is(PatternBindingSyntax.self)
        && !parent.is(OptionalBindingConditionSyntax.self)
        && !parent.is(EnumCaseElementSyntax.self)
    {
      after(node.equal, tokens: .break)
    }
    return .visitChildren
  }

  override func visit(_ node: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    if node.openingQuote.tokenKind == .multilineStringQuote {
      // Looks up the correct break kind based on prior context.
      let breakKind = pendingMultilineStringBreakKinds[node, default: .same]
      after(node.openingQuote, tokens: .break(breakKind, size: 0, newlines: .hard(count: 1)))
      if !node.segments.isEmpty {
        before(node.closingQuote, tokens: .break(breakKind, newlines: .hard(count: 1)))
      }
      if shouldFormatterIgnore(node: Syntax(node)) {
        appendFormatterIgnored(node: Syntax(node))
        // Mirror the tokens we'd normally append on '"""'
        appendTrailingTrivia(node.closingQuote)
        appendAfterTokensAndTrailingComments(node.closingQuote)
        return .skipChildren
      }
      excludeMultilineStringBodyFromPartialSelection(Syntax(node), openingQuote: node.openingQuote)
    }
    return .visitChildren
  }

  override func visit(_ node: SimpleStringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    if node.openingQuote.tokenKind == .multilineStringQuote {
      after(node.openingQuote, tokens: .break(.same, size: 0, newlines: .hard(count: 1)))
      if !node.segments.isEmpty {
        before(node.closingQuote, tokens: .break(.same, newlines: .hard(count: 1)))
      }
      excludeMultilineStringBodyFromPartialSelection(Syntax(node), openingQuote: node.openingQuote)
    }
    return .visitChildren
  }

  /// Excludes the body and closing delimiter of a multiline string literal from selection
  /// formatting when the literal as a whole is not completely inside the selection.
  ///
  /// Because Swift strips prefix indentation from every content line based on the indentation of
  /// the closing `"""` and `swift-format` computes the indentation of the content lines and closing
  /// `"""` from the opening `"""`, re-indenting or reflowing only part of a multiline string
  /// literal can silently alter its runtime `String` value or produce invalid indentation.
  private func excludeMultilineStringBodyFromPartialSelection(
    _ node: Syntax,
    openingQuote: TokenSyntax
  ) {
    if case .infinite = selection { return }
    guard !node.isInsideSelection(selection) else { return }
    multilineStringOpeningQuotesForcingDisable.insert(openingQuote)
    let bodyStart = openingQuote.endPositionBeforeTrailingTrivia
    let bodyEnd = node.endPositionBeforeTrailingTrivia
    if bodyStart < bodyEnd {
      partiallySelectedMultilineStringBodyRanges.append(bodyStart..<bodyEnd)
    }
  }

  // Insert an `.escaped` break token after each series of whitespace in a substring
  private func emitMultilineSegmentTextTokens(breakKind: BreakKind, segment: Substring) {
    var currentWord = [Unicode.Scalar]()
    var currentBreak = [Unicode.Scalar]()

    func emitWord() {
      if !currentWord.isEmpty {
        var str = ""
        str.unicodeScalars.append(contentsOf: currentWord)
        appendToken(.syntax(str))
        currentWord = []
      }
    }
    func emitBreak() {
      if !currentBreak.isEmpty {
        // We append this as a syntax, instead of a `.space`, so that it is always included in the output.
        var str = ""
        str.unicodeScalars.append(contentsOf: currentBreak)
        appendToken(.syntax(str))
        appendToken(.break(breakKind, size: 0, newlines: .escaped))
        currentBreak = []
      }
    }

    for scalar in segment.unicodeScalars {
      // We don't have to worry about newlines occurring in segments.
      // Either a segment will end in a newline character or the newline will be in trivia.
      if scalar.properties.isWhitespace {
        emitWord()
        currentBreak.append(scalar)
      } else {
        emitBreak()
        currentWord.append(scalar)
      }
    }

    // Only one of these will actually do anything based on whether our last char was whitespace or not.
    emitWord()
    emitBreak()
  }

  override func visit(_ node: StringSegmentSyntax) -> SyntaxVisitorContinueKind {
    // Looks up the correct break kind based on prior context.
    let stringLiteralParent =
      node.parent?
      .as(StringLiteralSegmentListSyntax.self)?
      .parent?
      .as(StringLiteralExprSyntax.self)
    let breakKind =
      stringLiteralParent.map {
        pendingMultilineStringBreakKinds[$0, default: .same]
      } ?? .same

    let isMultiLineString =
      stringLiteralParent?.openingQuote.tokenKind == .multilineStringQuote
      // We don't reflow raw strings, so treat them as if they weren't multiline
      && stringLiteralParent?.openingPounds == nil

    let emitSegmentTextTokens =
      // If our configure reflow behavior is never, always use the single line emit segment text tokens.
      isMultiLineString && !config.reflowMultilineStringLiterals.isNever
      ? { (segment) in self.emitMultilineSegmentTextTokens(breakKind: breakKind, segment: segment) }
      // For single line strings we don't allow line breaks, so emit the string as a single `.syntax` token
      : { (segment) in self.appendToken(.syntax(String(segment))) }

    let segmentText = node.content.text
    if segmentText.utf8.last == UInt8(ascii: "\n") {
      // If this is a multiline string segment, it will end in a newline. Remove the newline and
      // append the rest of the string, followed by a break if it's not the last line before the
      // closing quotes. (The `StringLiteralExpr` above does the closing break.)
      let remainder = node.content.text.dropLast()

      if !remainder.isEmpty {
        // Replace each space in the segment text by an elective break of size 1
        emitSegmentTextTokens(remainder)
      }
      appendToken(.break(breakKind, newlines: .hard(count: 1)))
    } else {
      emitSegmentTextTokens(segmentText[...])
    }

    if !config.reflowMultilineStringLiterals.isAlways,
      let continuation = node.trailingTrivia.multilineStringContinuation
    {
      // Segments with trailing backslashes won't end with a literal newline; the backslash and any
      // `#` delimiters for raw strings are considered trivia. To preserve the original text and
      // wrapping, we need to manually render them break into the token stream.
      appendToken(.syntax(continuation))
      appendToken(.break(breakKind, newlines: .hard(count: 1)))
    }
    return .skipChildren
  }

  override func visit(_ node: AssociatedTypeDeclSyntax) -> SyntaxVisitorContinueKind {
    arrangeAttributeList(node.attributes, separateByLineBreaks: config.lineBreakBetweenDeclarationAttributes)

    after(node.associatedtypeKeyword, tokens: .break)

    if let genericWhereClause = node.genericWhereClause {
      before(genericWhereClause.firstToken(viewMode: .sourceAccurate), tokens: .break(.same), .open)
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: BooleanLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: GenericWhereClauseSyntax) -> SyntaxVisitorContinueKind {
    guard node.whereKeyword != node.lastToken(viewMode: .sourceAccurate) else {
      verbatimToken(Syntax(node))
      return .skipChildren
    }

    after(node.whereKeyword, tokens: .break(.open))
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .break(.close, size: 0))

    before(node.requirements.firstToken(viewMode: .sourceAccurate), tokens: .open(genericRequirementListConsistency()))
    after(node.requirements.lastToken(viewMode: .sourceAccurate), tokens: .close)

    return .visitChildren
  }

  override func visit(_ node: IntegerLiteralExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: ImportPathComponentSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: GenericRequirementSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    if let trailingComma = node.trailingComma {
      after(trailingComma, tokens: .close, .break(.same))
    } else {
      after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: SameTypeRequirementSyntax) -> SyntaxVisitorContinueKind {
    before(node.equal, tokens: .break)
    after(node.equal, tokens: .space)

    return .visitChildren
  }

  override func visit(_ node: ConformanceRequirementSyntax) -> SyntaxVisitorContinueKind {
    after(node.colon, tokens: .break)

    return .visitChildren
  }

  override func visit(_ node: TuplePatternElementSyntax) -> SyntaxVisitorContinueKind {
    after(node.trailingComma, tokens: .break(.same))
    return .visitChildren
  }

  override func visit(_ node: MemberTypeSyntax) -> SyntaxVisitorContinueKind {
    before(node.period, tokens: .break(.continue, size: 0))
    return .visitChildren
  }

  override func visit(_ node: OptionalChainingExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: AvailabilityConditionSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: DiscardAssignmentExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: EditorPlaceholderExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: BorrowExprSyntax) -> SyntaxVisitorContinueKind {
    // The `borrow` keyword cannot be separated from the following token or it will be parsed as
    // an identifier.
    after(node.borrowKeyword, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: ConsumeExprSyntax) -> SyntaxVisitorContinueKind {
    // The `consume` keyword cannot be separated from the following token or it will be parsed as
    // an identifier.
    after(node.consumeKeyword, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: CopyExprSyntax) -> SyntaxVisitorContinueKind {
    // The `copy` keyword cannot be separated from the following token or it will be parsed as an
    // identifier.
    after(node.copyKeyword, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: DiscardStmtSyntax) -> SyntaxVisitorContinueKind {
    // The `discard` keyword cannot be separated from the following token or it will be parsed as
    // an identifier.
    after(node.discardKeyword, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: InheritanceClauseSyntax) -> SyntaxVisitorContinueKind {
    // Normally, the open-break is placed before the open token. In this case, it's intentionally
    // ordered differently so that the inheritance list can start on the current line and only
    // breaks if the first item in the list would overflow the column limit.
    before(node.inheritedTypes.firstToken(viewMode: .sourceAccurate), tokens: .open, .break(.open, size: 1))
    after(node.inheritedTypes.lastToken(viewMode: .sourceAccurate), tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: PatternExprSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: CompositionTypeElementSyntax) -> SyntaxVisitorContinueKind {
    before(node.ampersand, tokens: .break)
    after(node.ampersand, tokens: .space)
    return .visitChildren
  }

  override func visit(_ node: MatchingPatternConditionSyntax) -> SyntaxVisitorContinueKind {
    before(node.firstToken(viewMode: .sourceAccurate), tokens: .open)
    after(node.caseKeyword, tokens: .break)
    after(node.lastToken(viewMode: .sourceAccurate), tokens: .close)
    return .visitChildren
  }

  override func visit(_ node: OptionalBindingConditionSyntax) -> SyntaxVisitorContinueKind {
    after(node.bindingSpecifier, tokens: .break)

    if let typeAnnotation = node.typeAnnotation {
      after(
        typeAnnotation.colon,
        tokens: .break(.open(kind: .continuation), newlines: .elective(ignoresDiscretionary: true))
      )
      after(typeAnnotation.lastToken(viewMode: .sourceAccurate), tokens: .break(.close(mustBreak: false), size: 0))
    }

    if let initializer = node.initializer {
      if let (unindentingNode, _, breakKind, shouldGroup) =
        stackedIndentationBehavior(rhs: initializer.value)
      {
        var openTokens: [Token] = [.break(.open(kind: breakKind))]
        if shouldGroup {
          openTokens.append(.open)
        }
        after(initializer.equal, tokens: openTokens)

        var closeTokens: [Token] = [.break(.close(mustBreak: false), size: 0)]
        if shouldGroup {
          closeTokens.append(.close)
        }
        after(unindentingNode.lastToken(viewMode: .sourceAccurate), tokens: closeTokens)
      } else {
        after(initializer.equal, tokens: .break(.continue))
      }
    }

    return .visitChildren
  }

  override func visit(_ node: ImplicitlyUnwrappedOptionalTypeSyntax) -> SyntaxVisitorContinueKind {
    return .visitChildren
  }

  override func visit(_ node: DifferentiableAttributeArgumentsSyntax) -> SyntaxVisitorContinueKind {
    // This node encapsulates the entire list of arguments in a `@differentiable(...)` attribute.
    var needsBreakBeforeWhereClause = false

    if let diffParamsComma = node.argumentsComma {
      after(diffParamsComma, tokens: .break(.same))
    } else if node.arguments != nil {
      // If there were diff params but no comma following them, then we have "wrt: foo where ..."
      // and we need a break before the where clause.
      needsBreakBeforeWhereClause = true
    }

    if let whereClause = node.genericWhereClause {
      if needsBreakBeforeWhereClause {
        before(whereClause.firstToken(viewMode: .sourceAccurate), tokens: .break(.same))
      }
      before(whereClause.firstToken(viewMode: .sourceAccurate), tokens: .open)
      after(whereClause.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
    return .visitChildren
  }

  override func visit(_ node: DifferentiabilityArgumentsSyntax) -> SyntaxVisitorContinueKind {
    after(node.leftParen, tokens: .break(.open, size: 0), .open)
    before(node.rightParen, tokens: .break(.close, size: 0), .close)
    return .visitChildren
  }

  override func visit(_ node: DifferentiabilityArgumentSyntax) -> SyntaxVisitorContinueKind {
    after(node.trailingComma, tokens: .break(.same))
    return .visitChildren
  }

  override func visit(
    _ node: DerivativeAttributeArgumentsSyntax
  ) -> SyntaxVisitorContinueKind {
    // This node encapsulates the entire list of arguments in a `@derivative(...)` or
    // `@transpose(...)` attribute.
    before(node.ofLabel, tokens: .open)
    after(node.colon, tokens: .break(.continue, newlines: .elective(ignoresDiscretionary: true)))
    // The comma after originalDeclName is optional and is only present if there are diffParams.
    after(node.comma ?? node.originalDeclName.lastToken(viewMode: .sourceAccurate), tokens: .close)

    if let diffParams = node.arguments {
      before(diffParams.firstToken(viewMode: .sourceAccurate), tokens: .break(.same), .open)
      after(diffParams.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }

    return .visitChildren
  }

  override func visit(_ node: DifferentiabilityWithRespectToArgumentSyntax) -> SyntaxVisitorContinueKind {
    // This node encapsulates the `wrt:` label and value/variable in a `@differentiable`,
    // `@derivative`, or `@transpose` attribute.
    after(node.colon, tokens: .break(.continue, newlines: .elective(ignoresDiscretionary: true)))
    return .visitChildren
  }

  // MARK: - Nodes representing unexpected or malformed syntax

  override func visit(_ node: UnexpectedNodesSyntax) -> SyntaxVisitorContinueKind {
    verbatimToken(Syntax(node))
    return .skipChildren
  }

  // MARK: - Token handling

  override func visit(_ token: TokenSyntax) -> SyntaxVisitorContinueKind {
    // Arrange the tokens and trivia such that before tokens that start a new "scope" (which may
    // increase indentation) are inserted in the stream *before* the leading trivia, but tokens
    // that end an existing "scope" (which may reduce indentation) are inserted *after* the leading
    // trivia. In general, comments before a token should included in the same scope as the token.
    let (openScopeTokens, closeScopeTokens) = splitScopingBeforeTokens(of: token)
    openScopeTokens.forEach(appendToken)
    extractLeadingTrivia(token)
    closeScopeTokens.forEach(appendToken)

    if token.tokenKind != .endOfFile {
      generateEnableFormattingIfNecessary(
        token.positionAfterSkippingLeadingTrivia..<token.endPositionBeforeTrailingTrivia
      )
    }

    if !ignoredTokens.contains(token) {
      // Otherwise, it's just a regular token, so add the text as-is.
      appendToken(.syntax(token.presence == .present ? token.text : ""))
    }

    if multilineStringOpeningQuotesForcingDisable.contains(token) {
      if isInsideSelection {
        appendToken(.disableFormatting(token.endPositionBeforeTrailingTrivia))
        isInsideSelection = false
      }
    }

    let shouldDeferDisableAfterMissingTrailingComma =
      hasCommaDelimitedRegionEndWithoutTrailingComma(for: token)
    if !shouldDeferDisableAfterMissingTrailingComma && token.tokenKind != .endOfFile {
      generateDisableFormattingIfNecessary(token.endPositionBeforeTrailingTrivia)
    }

    appendTrailingTrivia(token)
    appendAfterTokensAndTrailingComments(
      token,
      disableFormattingAfterMissingTrailingComma: shouldDeferDisableAfterMissingTrailingComma
    )

    // It doesn't matter what we return here, tokens do not have children.
    return .skipChildren
  }

  private func generateEnableFormattingIfNecessary(_ range: Range<AbsolutePosition>) {
    if case .infinite = selection { return }
    if partiallySelectedMultilineStringBodyRanges.contains(where: { $0.overlaps(range) }) {
      return
    }
    if !isInsideSelection && selection.overlapsOrTouches(range) {
      appendToken(.enableFormatting(range.lowerBound))
      isInsideSelection = true
    }
  }

  private func enableFormattingForBlankLines(_ range: Range<AbsolutePosition>) {
    if case .infinite = selection { return }
    if partiallySelectedMultilineStringBodyRanges.contains(where: { $0.overlaps(range) }) {
      return
    }
    guard !isInsideSelection && selection.overlapsOrTouches(range) else { return }
    if canMergeNewlinesIntoLastBreak,
      let breakIndex = lastBreakIndex,
      !tokens[breakIndex...].contains(where: {
        if case .disableFormatting = $0 { return true } else { return false }
      })
    {
      tokens.insert(.enableFormatting(range.lowerBound), at: breakIndex)
      lastBreakIndex = breakIndex + 1
    } else {
      appendToken(.enableFormatting(range.lowerBound))
    }
    isInsideSelection = true
  }

  private func generateDisableFormattingIfNecessary(_ position: AbsolutePosition) {
    if case .infinite = selection { return }
    if isInsideSelection && !selection.contains(position) {
      appendToken(.disableFormatting(position))
      isInsideSelection = false
    }
  }

  /// Appends the before-tokens of the given syntax token to the token stream.
  private func appendBeforeTokens(_ token: TokenSyntax) {
    if let before = beforeMap.removeValue(forKey: token) {
      before.forEach(appendToken)
    }
  }

  /// Handle trailing trivia that might contain garbage text that we don't want to indiscriminantly
  /// discard.
  ///
  /// In syntactically valid code, trailing trivia will only contain spaces or tabs, so we can
  /// usually ignore it entirely. If there is garbage text after a token, however, then we preserve
  /// it (and any whitespace immediately before it) and "glue" it to the end of the preceding token
  /// using a `verbatim` formatting token. Any whitespace following the last garbage text in the
  /// trailing trivia will be discarded, with the assumption that the formatter will have inserted
  /// some kind of break there that would be more appropriate (and we want to avoid inserting
  /// trailing whitespace on a line). Unexpected text that only contains whitespace (such as
  /// non-breaking spaces) is treated like any other whitespace.
  ///
  /// The choices above are admittedly somewhat arbitrary, but given that garbage text in trailing
  /// trivia represents a malformed input (as opposed to garbage text in leading trivia, which has
  /// some legitimate uses), this is a reasonable compromise to keep the garbage text roughly in the
  /// same place but still let surrounding formatting occur somewhat as expected.
  private func appendTrailingTrivia(_ token: TokenSyntax, forced: Bool = false) {
    let trailingTrivia = Array(partitionTrailingTrivia(token.trailingTrivia).0)
    let lastIndex: Array<Trivia>.Index
    if forced {
      lastIndex = trailingTrivia.index(before: trailingTrivia.endIndex)
    } else {
      guard
        let lastUnexpectedIndex = trailingTrivia.lastIndex(where: {
          $0.isUnexpectedText && !isNormalizableWhitespace($0)
        })
      else {
        return
      }
      lastIndex = lastUnexpectedIndex
    }

    var verbatimText = ""
    for piece in trailingTrivia[...lastIndex] {
      switch piece {
      case .unexpectedText, .spaces, .tabs, .formfeeds, .verticalTabs:
        piece.write(to: &verbatimText)
      default:
        // The implementation of the lexer today ensures that newlines, carriage returns, and
        // comments will not be present in trailing trivia. Ignore them for now (rather than assert,
        // in case that changes in a future version).
        break
      }
    }

    appendToken(.verbatim(Verbatim(text: verbatimText, indentingBehavior: .none)))
  }

  /// Appends the after-tokens and trailing comments (if present) of the given syntax token
  /// to the token stream.
  ///
  /// After-tokens require special care because the location of trailing comments (being in the
  /// trivia of the *next* token) sometimes can interfere with the ordering of formatting tokens
  /// being enqueued during visitation. Specifically:
  ///
  /// * If the trailing comment is a block comment, we append it first to the stream before any
  ///   other formatting tokens. This keeps the comment closely bound to the syntax token
  ///   preceding it; for example, if the comment occurs after the last token in a group, it
  ///   will stay inside the group.
  ///
  /// * If the trailing comment is a line comment, we first append any enqueued after-tokens
  ///   that are *not*  related to breaks or newlines (e.g. includes print control tokens), then
  ///   we append the comment, and then the remaining after-tokens. Due to visitation ordering,
  ///   this ensures that a trailing line comment is not incorrectly inserted into the token stream
  ///   *after* a break or newline.
  private func appendAfterTokensAndTrailingComments(
    _ token: TokenSyntax,
    disableFormattingAfterMissingTrailingComma: Bool = false
  ) {
    let (wasLineComment, trailingCommentTokens, commentRange) = afterTokensForTrailingComment(token)
    let afterGroups = afterMap.removeValue(forKey: token) ?? []
    var hasAppendedTrailingComment = false

    func appendTrailingComment() {
      guard let commentRange else { return }
      generateEnableFormattingIfNecessary(commentRange)
      for commentToken in trailingCommentTokens {
        appendToken(commentToken)
        if case .comment = commentToken {
          generateDisableFormattingIfNecessary(commentRange.upperBound)
        }
      }
    }

    if !wasLineComment {
      appendTrailingComment()
    }

    for after in afterGroups.reversed() {
      for afterToken in after {
        var shouldExtractTrailingComment = false
        if wasLineComment && !hasAppendedTrailingComment {
          switch afterToken {
          case let .break(kind, _, _):
            if case let .close(mustBreak) = kind {
              shouldExtractTrailingComment = mustBreak
            } else {
              shouldExtractTrailingComment = true
            }
          case .printerControl:
            shouldExtractTrailingComment = true
          default:
            break
          }
        }
        if shouldExtractTrailingComment {
          appendTrailingComment()
          hasAppendedTrailingComment = true
        }
        appendToken(afterToken)
        if disableFormattingAfterMissingTrailingComma,
          case .commaDelimitedRegionEnd(_, hasTrailingComma: false, _, _) = afterToken
        {
          generateDisableFormattingIfNecessary(token.endPositionBeforeTrailingTrivia)
        }
      }
    }

    if wasLineComment && !hasAppendedTrailingComment {
      appendTrailingComment()
    }
  }

  /// Returns `true` if `afterMap[token]` contains a `.commaDelimitedRegionEnd` token with
  /// `hasTrailingComma == false` and the token has no unexpected trailing trivia or trailing
  /// comments.
  ///
  /// When a comma-delimited region lacks a trailing comma and the selection ends at the end of its
  /// last element, deferring `.disableFormatting` until immediately after `.commaDelimitedRegionEnd`
  /// allows the pretty printer and linter to insert or diagnose the missing trailing comma before
  /// formatting is disabled at `token.endPositionBeforeTrailingTrivia`.
  private func hasCommaDelimitedRegionEndWithoutTrailingComma(for token: TokenSyntax) -> Bool {
    guard
      let afterGroups = afterMap[token],
      !token.trailingTrivia.contains(where: \.isUnexpectedText),
      afterTokensForTrailingComment(token).tokens.isEmpty
    else {
      return false
    }
    return afterGroups.contains { group in
      group.contains { afterToken in
        if case .commaDelimitedRegionEnd(_, hasTrailingComma: false, _, _) = afterToken {
          return true
        }
        return false
      }
    }
  }

  // MARK: - Various other helper methods

  /// Applies formatting tokens around and between the attributes in an attribute list.
  private func arrangeAttributeList(
    _ attributes: AttributeListSyntax?,
    suppressFinalBreak: Bool = false,
    separateByLineBreaks: Bool = false,
    shouldGroup: Bool = true
  ) {
    let behavior: NewlineBehavior = separateByLineBreaks ? .hard : .elective
    arrangeAttributeList(
      attributes,
      suppressFinalBreak: suppressFinalBreak,
      lineBreak: .break(.same, newlines: behavior),
      shouldGroup: shouldGroup
    )
  }

  /// Applies formatting tokens around and between the attributes in an attribute list.
  private func arrangeAttributeList(
    _ attributes: AttributeListSyntax?,
    suppressFinalBreak: Bool,
    lineBreak: Token,
    shouldGroup: Bool
  ) {
    guard let attributes, !attributes.isEmpty else {
      return
    }

    if shouldGroup {
      before(attributes.firstToken(viewMode: .sourceAccurate), tokens: .open)
    }

    if attributes.dropLast().isEmpty,
      let ifConfig = attributes.first?.as(IfConfigDeclSyntax.self)
    {
      for clause in ifConfig.clauses {
        if let nestedAttributes = AttributeListSyntax(clause.elements) {
          arrangeAttributeList(
            nestedAttributes,
            suppressFinalBreak: true,
            lineBreak: lineBreak,
            shouldGroup: shouldGroup
          )
        }
      }
    } else {
      for element in attributes.dropLast() {
        if let ifConfig = element.as(IfConfigDeclSyntax.self) {
          for clause in ifConfig.clauses {
            if let nestedAttributes = AttributeListSyntax(clause.elements) {
              arrangeAttributeList(
                nestedAttributes,
                suppressFinalBreak: true,
                lineBreak: lineBreak,
                shouldGroup: shouldGroup
              )
            }
          }
          after(element.lastToken(viewMode: .sourceAccurate), tokens: .break(.same, newlines: .hard))
        } else {
          after(element.lastToken(viewMode: .sourceAccurate), tokens: lineBreak)
        }
      }
    }

    var afterAttributeTokens = [Token]()
    if shouldGroup {
      afterAttributeTokens.append(.close)
    }
    if !suppressFinalBreak {
      let endsWithIfConfig = attributes.last?.is(IfConfigDeclSyntax.self) ?? false
      afterAttributeTokens.append(endsWithIfConfig ? .break(.same, newlines: .hard) : lineBreak)
    }
    if !afterAttributeTokens.isEmpty {
      after(attributes.lastToken(viewMode: .sourceAccurate), tokens: afterAttributeTokens)
    }
  }

  /// Returns a value indicating whether or not the given braced syntax node is completely empty;
  /// that is, it contains neither child syntax nodes (aside from the braces) *nor* any comments.
  ///
  /// Checking for comments separately is vitally important, because a code block that appears to be
  /// "empty" because it doesn't contain any statements might still contain comments, and if those
  /// are line comments, we need to make sure to insert the same breaks that we would if there were
  /// other statements there to get the same layout.
  ///
  /// Note the slightly different generic constraints on this and the other overloads. All are
  /// required because protocols in Swift do not conform to themselves, so if the element type of
  /// the collection is *precisely* `Syntax`, the constraint `BodyContents.Element: Syntax` is not
  /// satisfied and we must constrain it by `BodyContents.Element == Syntax` instead.
  ///
  /// - Parameters:
  ///   - node: A node that conforms to `BracedSyntax`.
  ///   - contentsKeyPath: A keypath describing how to get from `node` to the contents of the node
  ///     (a `Collection` whose elements are of a type that conforms to `Syntax`).
  /// - Returns: True if the collection at the node's keypath is empty and there are no comments.
  private func areBracesCompletelyEmpty<Node: BracedSyntax, BodyContents: SyntaxCollection>(
    _ node: Node,
    contentsKeyPath: KeyPath<Node, BodyContents>
  ) -> Bool where BodyContents.Element: SyntaxProtocol {
    // If the collection is empty, then any comments that might be present in the block must be
    // leading trivia of the right brace.
    let commentPrecedesRightBrace = node.rightBrace.hasAnyPrecedingComment
    // We can't use `count` here because it also includes missing children. Instead, we get an
    // iterator and check if it returns `nil` immediately.
    var contentsIterator = node[keyPath: contentsKeyPath].makeIterator()
    return contentsIterator.next() == nil && !commentPrecedesRightBrace
  }

  /// Returns a value indicating whether or not the given braced syntax node is completely empty;
  /// that is, it contains neither child syntax nodes (aside from the braces) *nor* any comments.
  ///
  /// - Parameters:
  ///   - node: A node that conforms to `BracedSyntax`.
  ///   - contentsKeyPath: A keypath describing how to get from `node` to the contents of the node
  ///     (a `Collection` whose elements are of type `Syntax`).
  /// - Returns: True if the collection at the node's keypath is empty and there are no comments.
  private func areBracesCompletelyEmpty<Node: BracedSyntax, BodyContents: SyntaxCollection>(
    _ node: Node,
    contentsKeyPath: KeyPath<Node, BodyContents>
  ) -> Bool where BodyContents.Element == Syntax {
    // If the collection is empty, then any comments that might be present in the block must be
    // leading trivia of the right brace.
    let commentPrecedesRightBrace = node.rightBrace.hasAnyPrecedingComment
    // We can't use `count` here because it also includes missing children. Instead, we get an
    // iterator and check if it returns `nil` immediately.
    var contentsIterator = node[keyPath: contentsKeyPath].makeIterator()
    return contentsIterator.next() == nil && !commentPrecedesRightBrace
  }

  /// Returns a value indicating whether or not the given braced syntax node is completely empty;
  /// that is, it contains neither child syntax nodes (aside from the braces) *nor* any comments.
  ///
  /// - Parameters:
  ///   - node: A node that conforms to `BracedSyntax`.
  ///   - contentsKeyPath: A keypath describing how to get from `node` to the contents of the node
  ///     (a `Collection` whose elements are of type `DeclSyntax`).
  /// - Returns: True if the collection at the node's keypath is empty and there are no comments.
  private func areBracesCompletelyEmpty<Node: BracedSyntax, BodyContents: SyntaxCollection>(
    _ node: Node,
    contentsKeyPath: KeyPath<Node, BodyContents>
  ) -> Bool where BodyContents.Element == DeclSyntax {
    // If the collection is empty, then any comments that might be present in the block must be
    // leading trivia of the right brace.
    let commentPrecedesRightBrace = node.rightBrace.hasAnyPrecedingComment
    // We can't use `count` here because it also includes missing children. Instead, we get an
    // iterator and check if it returns `nil` immediately.
    var contentsIterator = node[keyPath: contentsKeyPath].makeIterator()
    return contentsIterator.next() == nil && !commentPrecedesRightBrace
  }

  /// Applies formatting to a collection of parameters for a decl.
  ///
  /// - Parameters:
  ///    - parameters: A node that contains the parameters that can be passed to a decl when its
  ///      called.
  ///    - forcesBreakBeforeRightParen: Whether a break should be required before the right paren
  ///      when the right paren is on a different line than the corresponding left paren.
  private func arrangeClosureParameterClause(
    _ parameters: ClosureParameterClauseSyntax,
    forcesBreakBeforeRightParen: Bool
  ) {
    guard !parameters.parameters.isEmpty else { return }

    after(parameters.leftParen, tokens: .break(.open, size: 0), .open(argumentListConsistency()))
    before(
      parameters.rightParen,
      tokens: .break(.close(mustBreak: forcesBreakBeforeRightParen), size: 0),
      .close
    )
  }

  /// Applies formatting to a collection of enum case parameters for a decl.
  ///
  /// - Parameters:
  ///    - parameters: A node that contains the parameters that can be passed to a decl when its
  ///      called.
  ///    - forcesBreakBeforeRightParen: Whether a break should be required before the right paren
  ///      when the right paren is on a different line than the corresponding left paren.
  private func arrangeEnumCaseParameterClause(
    _ parameters: EnumCaseParameterClauseSyntax,
    forcesBreakBeforeRightParen: Bool
  ) {
    guard !parameters.parameters.isEmpty else { return }

    after(parameters.leftParen, tokens: .break(.open, size: 0), .open(argumentListConsistency()))
    before(
      parameters.rightParen,
      tokens: .break(.close(mustBreak: forcesBreakBeforeRightParen), size: 0),
      .close
    )
  }

  /// Applies formatting to a collection of parameters for a decl.
  ///
  /// - Parameters:
  ///    - parameters: A node that contains the parameters that can be passed to a decl when its
  ///      called.
  ///    - forcesBreakBeforeRightParen: Whether a break should be required before the right paren
  ///      when the right paren is on a different line than the corresponding left paren.
  private func arrangeParameterClause(
    _ parameters: FunctionParameterClauseSyntax,
    forcesBreakBeforeRightParen: Bool
  ) {
    guard !parameters.parameters.isEmpty else { return }

    after(parameters.leftParen, tokens: .break(.open, size: 0), .open(argumentListConsistency()))
    before(
      parameters.rightParen,
      tokens: .break(.close(mustBreak: forcesBreakBeforeRightParen), size: 0),
      .close
    )
  }

  /// Applies consistent formatting to the braces and contents of the given node.
  ///
  /// - Parameters:
  ///   - node: A node that conforms to `BracedSyntax`.
  ///   - contentsKeyPath: A keypath describing how to get from `node` to the contents of the node
  ///     (a `Collection` whose elements are of a type that conforms to `Syntax`).
  ///   - shouldResetBeforeLeftBrace: If true, a `reset` break will be inserted before the node's
  ///     left brace (the default behavior). Passing false will suppress this break, which is useful
  ///     if you have already placed a `reset` elsewhere (for example, in a `guard` statement, the
  ///     `reset` is inserted before the `else` keyword to force both it and the brace down to the
  ///     next line).
  ///   - openBraceNewlineBehavior: The newline behavior to apply to the break following the open
  ///     brace; defaults to `.elective`.
  private func arrangeBracesAndContents<Node: BracedSyntax, BodyContents: SyntaxCollection>(
    of node: Node?,
    contentsKeyPath: KeyPath<Node, BodyContents>?,
    shouldResetBeforeLeftBrace: Bool = true,
    openBraceNewlineBehavior: NewlineBehavior = .elective
  ) where BodyContents.Element: SyntaxProtocol {
    guard let node = node, let contentsKeyPath = contentsKeyPath else { return }

    if shouldResetBeforeLeftBrace {
      before(
        node.leftBrace,
        tokens: .break(.reset, size: 1, newlines: .elective(ignoresDiscretionary: true))
      )
    }
    if !areBracesCompletelyEmpty(node, contentsKeyPath: contentsKeyPath) {
      after(
        node.leftBrace,
        tokens: .break(.open, size: 1, newlines: openBraceNewlineBehavior),
        .open
      )
      before(node.rightBrace, tokens: .break(.close, size: 1), .close)
    } else {
      after(node.leftBrace, tokens: .break(.open, size: 0, newlines: openBraceNewlineBehavior))
      before(node.rightBrace, tokens: .break(.close, size: 0))
    }
  }

  /// Applies consistent formatting to the braces and contents of the given node.
  ///
  /// - Parameters:
  ///   - node: A node that conforms to `BracedSyntax`.
  ///   - contentsKeyPath: A keypath describing how to get from `node` to the contents of the node
  ///     (a `Collection` whose elements are of type `Syntax`).
  ///   - shouldResetBeforeLeftBrace: If true, a `reset` break will be inserted before the node's
  ///     left brace (the default behavior). Passing false will suppress this break, which is useful
  ///     if you have already placed a `reset` elsewhere (for example, in a `guard` statement, the
  ///     `reset` is inserted before the `else` keyword to force both it and the brace down to the
  ///     next line).
  private func arrangeBracesAndContents<Node: BracedSyntax, BodyContents: SyntaxCollection>(
    of node: Node?,
    contentsKeyPath: KeyPath<Node, BodyContents>?,
    shouldResetBeforeLeftBrace: Bool = true
  ) where BodyContents.Element == Syntax {
    guard let node = node, let contentsKeyPath = contentsKeyPath else { return }

    if shouldResetBeforeLeftBrace {
      before(node.leftBrace, tokens: .break(.reset, size: 1))
    }
    if !areBracesCompletelyEmpty(node, contentsKeyPath: contentsKeyPath) {
      after(node.leftBrace, tokens: .break(.open, size: 1), .open)
      before(node.rightBrace, tokens: .break(.close, size: 1), .close)
    } else {
      after(node.leftBrace, tokens: .break(.open, size: 0))
      before(node.rightBrace, tokens: .break(.close, size: 0))
    }
  }

  /// Applies consistent formatting to the braces and contents of the given node.
  ///
  /// - Parameters:
  ///   - node: A node that conforms to `BracedSyntax`.
  ///   - contentsKeyPath: A keypath describing how to get from `node` to the contents of the node
  ///     (a `Collection` whose elements are of type `DeclSyntax`).
  ///   - shouldResetBeforeLeftBrace: If true, a `reset` break will be inserted before the node's
  ///     left brace (the default behavior). Passing false will suppress this break, which is useful
  ///     if you have already placed a `reset` elsewhere (for example, in a `guard` statement, the
  ///     `reset` is inserted before the `else` keyword to force both it and the brace down to the
  ///     next line).
  private func arrangeBracesAndContents<Node: BracedSyntax, BodyContents: SyntaxCollection>(
    of node: Node?,
    contentsKeyPath: KeyPath<Node, BodyContents>?,
    shouldResetBeforeLeftBrace: Bool = true
  ) where BodyContents.Element == DeclSyntax {
    guard let node = node, let contentsKeyPath = contentsKeyPath else { return }

    if shouldResetBeforeLeftBrace {
      before(node.leftBrace, tokens: .break(.reset, size: 1))
    }
    if !areBracesCompletelyEmpty(node, contentsKeyPath: contentsKeyPath) {
      after(node.leftBrace, tokens: .break(.open, size: 1), .open)
      before(node.rightBrace, tokens: .break(.close, size: 1), .close)
    } else {
      after(node.leftBrace, tokens: .break(.open, size: 0))
      before(node.rightBrace, tokens: .break(.close, size: 0))
    }
  }

  /// Applies consistent formatting to the braces and contents of the given node.
  ///
  /// - Parameter node: An `AccessorBlockSyntax` node.
  private func arrangeBracesAndContents(
    leftBrace: TokenSyntax,
    accessors: AccessorDeclListSyntax,
    rightBrace: TokenSyntax
  ) {
    // If the collection is empty, then any comments that might be present in the block must be
    // leading trivia of the right brace.
    let commentPrecedesRightBrace = rightBrace.hasAnyPrecedingComment
    // We can't use `count` here because it also includes missing children. Instead, we get an
    // iterator and check if it returns `nil` immediately.
    var accessorsIterator = accessors.makeIterator()
    let areAccessorsEmpty = accessorsIterator.next() == nil
    let bracesAreCompletelyEmpty = areAccessorsEmpty && !commentPrecedesRightBrace

    before(leftBrace, tokens: .break(.reset, size: 1))

    if !bracesAreCompletelyEmpty {
      after(leftBrace, tokens: .break(.open, size: 1), .open)
      before(rightBrace, tokens: .break(.close, size: 1), .close)
    } else {
      after(leftBrace, tokens: .break(.open, size: 0))
      before(rightBrace, tokens: .break(.close, size: 0))
    }
  }

  /// Returns the group consistency that should be used for argument lists based on the user's
  /// current configuration.
  private func argumentListConsistency() -> GroupBreakStyle {
    return config.lineBreakBeforeEachArgument ? .consistent : .inconsistent
  }

  /// Returns the group consistency that should be used for generic requirement lists based on
  /// the user's current configuration.
  private func genericRequirementListConsistency() -> GroupBreakStyle {
    return config.lineBreakBeforeEachGenericRequirement ? .consistent : .inconsistent
  }

  private func afterTokensForTrailingComment(
    _ token: TokenSyntax
  ) -> (isLineComment: Bool, tokens: [Token], commentRange: Range<AbsolutePosition>?) {
    let (_, trailingComments) = partitionTrailingTrivia(token.trailingTrivia)
    let prevTrivia = Trivia(pieces: trailingComments)
    let trivia =
      prevTrivia
      + (token.nextToken(viewMode: .sourceAccurate)?.leadingTrivia ?? [])

    guard let firstPiece = trivia.first else {
      return (false, [], nil)
    }
    let startPosition = token.endPosition - prevTrivia.sourceLength
    let commentRange = startPosition..<(startPosition + firstPiece.sourceLength)

    func lineCommentTokens(kind: Comment.Kind, text: String) -> [Token] {
      return [
        .space(size: config.spacesBeforeEndOfLineComments, flexible: true),
        .comment(
          Comment(kind: kind, leadingIndent: nil, text: text),
          wasEndOfLine: true,
          position: startPosition
        ),
        // There must be a break with a soft newline after the comment, but it's impossible to
        // know which kind of break must be used. Adding this newline is deferred until the
        // comment is added to the token stream.
      ]
    }

    func blockCommentTokens(kind: Comment.Kind, text: String) -> [Token] {
      return [
        .space(size: 1, flexible: true),
        .comment(
          Comment(kind: kind, leadingIndent: nil, text: text),
          wasEndOfLine: false,
          position: startPosition
        ),
        // We place a size-0 break after the comment to allow a discretionary newline after
        // the comment if the user places one here but the comment is otherwise adjacent to a
        // text token.
        .break(.same, size: 0),
      ]
    }

    // A documentation comment that the compiler attaches to the next declaration is moved above that
    // declaration by `extractLeadingTrivia` instead.
    if isDocComment(firstPiece),
      let nextToken = token.nextToken(viewMode: .sourceAccurate),
      shouldRelocateTrailingDocComment(before: nextToken, at: startPosition)
    {
      return (false, [], nil)
    }

    // Other documentation comments that trail a token on the same line aren't attached to any
    // declaration, so they're treated the same way as their regular counterparts and stay on that
    // line.
    switch firstPiece {
    case .lineComment(let text):
      return (true, lineCommentTokens(kind: .line, text: text), commentRange)

    case .docLineComment(let text):
      return (true, lineCommentTokens(kind: .docLine, text: text), commentRange)

    case .blockComment(let text):
      return (false, blockCommentTokens(kind: .block, text: text), commentRange)

    case .docBlockComment(let text):
      return (false, blockCommentTokens(kind: .docBlock, text: text), commentRange)

    default:
      return (false, [], nil)
    }
  }

  /// Returns true if the given trivia piece is a documentation comment.
  private func isDocComment(_ piece: TriviaPiece) -> Bool {
    switch piece {
    case .docLineComment, .docBlockComment: return true
    default: return false
    }
  }

  /// Returns true if a documentation comment at `commentPosition` that trails the token before
  /// `token` on the same line should be moved onto its own line above the declaration that starts
  /// with `token`.
  ///
  /// The compiler attaches all of the comments between two tokens, including a comment on the same
  /// line as the first token, to the declaration that starts with the second token. Moving the
  /// comment above that declaration shows which declaration it documents without changing the
  /// documentation that the compiler sees.
  private func shouldRelocateTrailingDocComment(
    before token: TokenSyntax,
    at commentPosition: AbsolutePosition
  ) -> Bool {
    guard
      let previousToken = token.previousToken(viewMode: .sourceAccurate),
      !isFormatterIgnored(previousToken),
      startsDocumentableDeclaration(token)
    else {
      return false
    }
    if case .infinite = selection { return true }
    return selection.contains(commentPosition)
      && selection.contains(token.positionAfterSkippingLeadingTrivia)
  }

  /// Splits the before tokens for the given token into an opening-scope collection and a
  /// closing-scope collection. The opening-scope collection contains `.open` and `.break` tokens
  /// that start a "scope" before the token. The closing-scope collection contains `.close` and
  /// `.break` tokens that end a "scope" after the token.
  private func splitScopingBeforeTokens(
    of token: TokenSyntax
  ) -> (openingScope: [Token], closingScope: [Token]) {
    guard let beforeTokens = beforeMap[token] else {
      return ([], [])
    }

    // Find the first index of a non-opening-scope token, and split into the two sections.
    for (index, beforeToken) in beforeTokens.enumerated() {
      switch beforeToken {
      case .break(.open, _, _), .break(.continue, _, _), .break(.same, _, _),
        .break(.contextual, _, _), .open:
        break
      default:
        if index > 0 {
          return (Array(beforeTokens[0...(index - 1)]), Array(beforeTokens[index...]))
        } else {
          return ([], beforeTokens)
        }
      }
    }
    // Never found a closing-scope token, so assume they're all opening-scope.
    return (beforeTokens, [])
  }

  /// Returns true if the given trivia piece is unexpected text containing only horizontal
  /// whitespace (such as non-breaking spaces) that should be replaced with regular whitespace.
  private func isNormalizableWhitespace(_ piece: TriviaPiece) -> Bool {
    guard !whitespaceOnly, case .unexpectedText(let text) = piece else { return false }
    return !text.isEmpty && text.allSatisfy { $0.isWhitespace && !$0.isNewline }
  }

  /// Partitions the given trailing trivia into two contiguous slices: the first containing only
  /// whitespace and unexpected text, and the second containing everything else from the first
  /// non-whitespace/non-unexpected-text.
  ///
  /// It is possible that one or both of the slices will be empty.
  private func partitionTrailingTrivia(_ trailingTrivia: Trivia) -> (Slice<Trivia>, Slice<Trivia>) {
    let pivot =
      trailingTrivia.firstIndex { !$0.isSpaceOrTab && !$0.isUnexpectedText }
      ?? trailingTrivia.endIndex
    return (trailingTrivia[..<pivot], trailingTrivia[pivot...])
  }

  private func extractLeadingTrivia(_ token: TokenSyntax) {
    var isStartOfFile: Bool
    let trivia: Trivia
    var position = token.position
    if let previousToken = token.previousToken(viewMode: .sourceAccurate) {
      isStartOfFile = false
      // Find the first non-whitespace in the previous token's trailing and peel those off.
      let (_, prevTrailingComments) = partitionTrailingTrivia(previousToken.trailingTrivia)
      let prevTrivia = Trivia(pieces: prevTrailingComments)
      trivia = prevTrivia + token.leadingTrivia
      position -= prevTrivia.sourceLength
    } else {
      isStartOfFile = true
      trivia = token.leadingTrivia
    }

    // If we're at the end of the file, determine at which index to stop checking trivia pieces to
    // prevent trailing newlines.
    var cutoffIndex: Int? = nil
    if token.tokenKind == TokenKind.endOfFile {
      cutoffIndex = 0
      for (index, piece) in trivia.enumerated() {
        switch piece {
        case .newlines(_), .carriageReturns(_), .carriageReturnLineFeeds(_):
          continue
        default:
          cutoffIndex = index + 1
        }
      }
    }

    // A documentation comment that trails the previous token on the same line but is attached to the
    // declaration that starts with this token is moved onto its own line. If other comments follow
    // it, it stays in front of them, separated by the same newlines, so that the compiler groups it
    // with them the same way. Otherwise, it's placed directly above the declaration, after any
    // blank lines.
    let relocatedDocCommentPosition = position
    var hasPendingRelocatedDocComment =
      !isStartOfFile
      && trivia.first.map(isDocComment) == true
      && shouldRelocateTrailingDocComment(before: token, at: relocatedDocCommentPosition)
    let relocatedDocCommentPrecedesOtherTrivia =
      hasPendingRelocatedDocComment
      && trivia.dropFirst().contains { !$0.isSpaceOrTab && !$0.isNewline }

    // Updated throughout the loop to indicate whether the next newline *must* be honored (for
    // example, even if discretionary newlines are discarded). This is the case when the preceding
    // trivia was a line comment or garbage text.
    var requiresNextNewline = false

    func appendRelocatedDocComment() {
      guard hasPendingRelocatedDocComment, let piece = trivia.first else { return }
      hasPendingRelocatedDocComment = false
      let kind: Comment.Kind
      let text: String
      switch piece {
      case .docLineComment(let commentText):
        kind = .docLine
        text = commentText
      case .docBlockComment(let commentText):
        kind = .docBlock
        text = commentText
      default:
        return
      }
      let commentRange =
        relocatedDocCommentPosition..<(relocatedDocCommentPosition + piece.sourceLength)
      appendNewlines(.soft)
      generateEnableFormattingIfNecessary(commentRange)
      appendToken(
        .comment(
          Comment(kind: kind, leadingIndent: nil, text: text),
          wasEndOfLine: false,
          position: commentRange.lowerBound
        )
      )
      generateDisableFormattingIfNecessary(commentRange.upperBound)
      appendNewlines(.soft)
    }
    // Tracking whether or not the last piece was leading indentation. A newline is considered
    // a 0-space indentation; used for nesting/un-nesting block comments during formatting.
    var leadingIndent: Indent? = isStartOfFile ? .spaces(0) : nil
    // Tracks the end trivia index and source position of the current contiguous run of mergeable
    // line or doc line comments so that selection formatting enables/disables formatting around
    // the entire merged comment rather than splitting it at selection boundaries.
    var activeCommentRun: (endIndex: Int, endPosition: AbsolutePosition)? = nil
    // Tracks the end trivia index and source positions of the current contiguous run of newlines
    // and blank lines so that selection formatting enables/disables formatting across blank lines.
    var activeNewlineRun:
      (
        endIndex: Int,
        endPosition: AbsolutePosition,
        blankLinesRange: Range<AbsolutePosition>?
      )? = nil

    func newlineRun(
      from startIndex: Int,
      startPosition: AbsolutePosition,
      isStartOfFile: Bool
    ) -> (
      endIndex: Int,
      endPosition: AbsolutePosition,
      blankLinesRange: Range<AbsolutePosition>?
    ) {
      let limit = cutoffIndex ?? trivia.endIndex
      var endIndex = startIndex
      var endPosition = startPosition
      var cursor = startIndex
      var cursorPosition = startPosition
      var totalNewlines = 0
      var firstNewlineBytes = 0
      var lastNewlineBytes = 0

      while cursor < limit {
        switch trivia[cursor] {
        case .newlines(let count), .carriageReturns(let count):
          if totalNewlines == 0 {
            firstNewlineBytes = 1
          }
          totalNewlines += count
          endIndex = cursor
          cursorPosition += trivia[cursor].sourceLength
          endPosition = cursorPosition
          lastNewlineBytes = 1
          cursor += 1
        case .carriageReturnLineFeeds(let count):
          if totalNewlines == 0 {
            firstNewlineBytes = 2
          }
          totalNewlines += count
          endIndex = cursor
          cursorPosition += trivia[cursor].sourceLength
          endPosition = cursorPosition
          lastNewlineBytes = 2
          cursor += 1
        case .spaces, .tabs:
          cursorPosition += trivia[cursor].sourceLength
          cursor += 1
        case .unexpectedText where isNormalizableWhitespace(trivia[cursor]):
          cursorPosition += trivia[cursor].sourceLength
          cursor += 1
        default:
          cursor = limit
        }
      }

      let blankLinesRange: Range<AbsolutePosition>?
      if isStartOfFile && totalNewlines >= 1 {
        let lastBlankLineEnd = endPosition - SourceLength(utf8Length: lastNewlineBytes)
        blankLinesRange = startPosition..<lastBlankLineEnd
      } else if !isStartOfFile && totalNewlines >= 2 {
        let firstBlankLineStart = startPosition + SourceLength(utf8Length: firstNewlineBytes)
        let lastBlankLineEnd = endPosition - SourceLength(utf8Length: lastNewlineBytes)
        blankLinesRange = firstBlankLineStart..<lastBlankLineEnd
      } else {
        blankLinesRange = nil
      }
      return (endIndex, endPosition, blankLinesRange)
    }

    func mergeableCommentRunEnd(
      from startIndex: Int,
      startPosition: AbsolutePosition,
      isDocComment: Bool
    ) -> (endIndex: Int, endPosition: AbsolutePosition) {
      let limit = cutoffIndex ?? trivia.endIndex
      var endIndex = startIndex
      var endPosition = startPosition + trivia[startIndex].sourceLength
      var cursor = startIndex + 1
      var cursorPosition = endPosition

      while cursor < limit {
        // A mergeable continuation comment must be preceded by a single newline.
        switch trivia[cursor] {
        case .newlines(1), .carriageReturns(1), .carriageReturnLineFeeds(1):
          cursorPosition += trivia[cursor].sourceLength
          cursor += 1
        default:
          return (endIndex, endPosition)
        }

        // Skip any horizontal indentation on the next line before the comment.
        while cursor < limit, trivia[cursor].isSpaceOrTab {
          cursorPosition += trivia[cursor].sourceLength
          cursor += 1
        }

        guard cursor < limit else { break }

        // Check whether the next trivia piece is a line comment of the same kind.
        switch (trivia[cursor], isDocComment) {
        case (.lineComment, false), (.docLineComment, true):
          endIndex = cursor
          cursorPosition += trivia[cursor].sourceLength
          endPosition = cursorPosition
          cursor += 1
        default:
          return (endIndex, endPosition)
        }
      }
      return (endIndex, endPosition)
    }

    for (index, piece) in trivia.enumerated() {
      if let cutoff = cutoffIndex, index == cutoff { break }

      func appendLineComment(
        kind: Comment.Kind,
        text: String,
        shouldMergeAcrossSelection: Bool
      ) {
        if shouldMergeAcrossSelection && leadingIndent != nil {
          if activeCommentRun == nil {
            let run = mergeableCommentRunEnd(
              from: index,
              startPosition: position,
              isDocComment: kind == .docLine
            )
            activeCommentRun = run
            generateEnableFormattingIfNecessary(position..<run.endPosition)
          }
        } else {
          generateEnableFormattingIfNecessary(position..<position + piece.sourceLength)
        }
        appendToken(
          .comment(
            Comment(kind: kind, leadingIndent: leadingIndent, text: text),
            wasEndOfLine: false,
            position: position
          )
        )
        if let run = activeCommentRun {
          if index == run.endIndex {
            generateDisableFormattingIfNecessary(run.endPosition)
            activeCommentRun = nil
          }
        } else {
          generateDisableFormattingIfNecessary(position + piece.sourceLength)
        }
        appendNewlines(.soft)
        isStartOfFile = false
      }

      switch piece {
      case .lineComment(let text):
        if index > 0 || isStartOfFile {
          appendLineComment(
            kind: .line,
            text: text,
            shouldMergeAcrossSelection: !config.reflowComments.regularComments.isNever
          )
        }
        requiresNextNewline = true
        leadingIndent = nil

      case .blockComment(let text):
        if index > 0 || isStartOfFile {
          let isStandaloneLeadingComment = leadingIndent != nil || isStartOfFile
          generateEnableFormattingIfNecessary(position..<position + piece.sourceLength)
          appendToken(
            .comment(
              Comment(kind: .block, leadingIndent: leadingIndent, text: text),
              wasEndOfLine: false,
              position: position
            )
          )
          generateDisableFormattingIfNecessary(position + piece.sourceLength)
          // There is always a break after the comment to allow a discretionary newline after it.
          var breakSize = 0
          if index + 1 < trivia.endIndex {
            let nextPiece = trivia[index + 1]
            // The original number of spaces is intentionally discarded, but 1 space is allowed in
            // case the comment is followed by another token instead of a newline.
            if case .spaces = nextPiece { breakSize = 1 }
          }
          appendToken(.break(.same, size: breakSize))
          isStartOfFile = false
          requiresNextNewline = isStandaloneLeadingComment
        } else {
          requiresNextNewline = false
        }
        leadingIndent = nil

      case .docLineComment(let text):
        // A documentation comment at index 0 that isn't at the start of the file trails the
        // previous token on the same line. It's either moved above the declaration or was already
        // emitted by `afterTokensForTrailingComment`.
        if index == 0 && hasPendingRelocatedDocComment {
          if relocatedDocCommentPrecedesOtherTrivia {
            appendRelocatedDocComment()
          }
        } else if index > 0 || isStartOfFile {
          appendLineComment(
            kind: .docLine,
            text: text,
            shouldMergeAcrossSelection: !config.reflowComments.docComments.isNever
          )
        }
        requiresNextNewline = true
        leadingIndent = nil

      case .docBlockComment(let text):
        if index == 0 && hasPendingRelocatedDocComment {
          if relocatedDocCommentPrecedesOtherTrivia {
            appendRelocatedDocComment()
          }
          requiresNextNewline = true
          leadingIndent = nil
          break
        }
        if index > 0 || isStartOfFile {
          generateEnableFormattingIfNecessary(position..<position + piece.sourceLength)
          appendToken(
            .comment(
              Comment(kind: .docBlock, leadingIndent: leadingIndent, text: text),
              wasEndOfLine: false,
              position: position
            )
          )
          generateDisableFormattingIfNecessary(position + piece.sourceLength)
          appendNewlines(.soft)
          isStartOfFile = false
        }
        requiresNextNewline = false
        leadingIndent = nil

      case .newlines(let count), .carriageReturns(let count), .carriageReturnLineFeeds(let count):
        if activeCommentRun == nil && activeNewlineRun == nil {
          let run = newlineRun(from: index, startPosition: position, isStartOfFile: isStartOfFile)
          activeNewlineRun = run
          if let blankLinesRange = run.blankLinesRange {
            enableFormattingForBlankLines(blankLinesRange)
          }
        }

        if config.indentBlankLines,
          let leadingIndent, leadingIndent.count > 0
        {
          requiresNextNewline = true
        }

        leadingIndent = .spaces(0)
        if !isStartOfFile {
          if requiresNextNewline
            || (config.respectsExistingLineBreaks && isDiscretionaryNewlineAllowed(before: token))
          {
            appendNewlines(.soft(count: count, discretionary: true))
          } else {
            // Even if discretionary line breaks are not being respected, we still respect multiple
            // line breaks in order to keep blank separator lines that the user might want.
            // TODO: It would be nice to restrict this to only allow multiple lines between statements
            // and declarations; as currently implemented, multiple newlines will locally ignore the
            // configuration setting.
            if count > 1 {
              appendNewlines(.soft(count: count, discretionary: true))
            }
          }
        }

        if let run = activeNewlineRun, index == run.endIndex {
          generateDisableFormattingIfNecessary(run.endPosition)
          activeNewlineRun = nil
        }

      case .unexpectedText(let text) where isNormalizableWhitespace(piece):
        // Whitespace characters that Swift doesn't treat as whitespace, like non-breaking spaces,
        // are lexed as unexpected text. Treat them like spaces so that the pretty printer replaces
        // them with the correct indentation and spacing.
        guard leadingIndent == .spaces(0) else { break }
        leadingIndent = .spaces(text.count)

      case .unexpectedText(let text):
        // Garbage text in leading trivia might be something meaningful that would be disruptive to
        // throw away when formatting the file, like a hashbang line or Unicode byte-order marker at
        // the beginning of a file, or source control conflict markers. Keep it as verbatim text so
        // that it is printed exactly as we got it.
        appendToken(.verbatim(Verbatim(text: text, indentingBehavior: .none)))

        // Unicode byte-order markers shouldn't allow leading newlines to otherwise appear in the
        // file, nor should they modify our detection of the beginning of the file.
        let isBOM = text == "\u{feff}"
        requiresNextNewline = !isBOM
        isStartOfFile = isStartOfFile && isBOM
        leadingIndent = isStartOfFile ? .spaces(0) : nil

      case .backslashes, .formfeeds, .pounds, .verticalTabs:
        leadingIndent = nil

      case .spaces(let n):
        guard leadingIndent == .spaces(0) else { break }
        leadingIndent = .spaces(n)

      case .tabs(let n):
        guard leadingIndent == .spaces(0) else { break }
        leadingIndent = .tabs(n)
      }
      position += piece.sourceLength
    }

    // If only whitespace followed a relocated documentation comment, it goes directly above the
    // declaration.
    appendRelocatedDocComment()

    if token.tokenKind == .endOfFile,
      let cutoff = cutoffIndex,
      cutoff < trivia.endIndex
    {
      var totalNewlines = 0
      var firstNewlineBytes = 0
      var lastNewlineBytes = 0
      var endPosition = position
      for piece in trivia[cutoff...] {
        switch piece {
        case .newlines(let count), .carriageReturns(let count):
          if totalNewlines == 0 {
            firstNewlineBytes = 1
          }
          totalNewlines += count
          endPosition += piece.sourceLength
          lastNewlineBytes = 1
        case .carriageReturnLineFeeds(let count):
          if totalNewlines == 0 {
            firstNewlineBytes = 2
          }
          totalNewlines += count
          endPosition += piece.sourceLength
          lastNewlineBytes = 2
        default:
          endPosition += piece.sourceLength
        }
      }
      if totalNewlines >= 2 {
        let firstBlankLineStart = position + SourceLength(utf8Length: firstNewlineBytes)
        let lastBlankLineEnd = endPosition - SourceLength(utf8Length: lastNewlineBytes)
        enableFormattingForBlankLines(firstBlankLineStart..<lastBlankLineEnd)
      }
    }
  }

  /// Returns a value indicating whether or not discretionary newlines are permitted before the
  /// given syntax token.
  ///
  /// Discretionary newlines are allowed before any token (ignoring open/close group tokens, which
  /// do not contribute to this) that is preceded by an existing newline or that is preceded by a
  /// break whose `ignoresDiscretionary` property is false. In other words, this means that users
  /// may insert their own breaks in places where the pretty printer allows them, even if those
  /// breaks wouldn't cause wrapping based on the column limit, but they may not place them in
  /// places where the pretty printer would not break (for example, at a space token that is
  /// intended to keep two tokens glued together).
  ///
  /// Furthermore, breaks with `ignoresDiscretionary` equal to `true` are in effect "last resort"
  /// breaks; a user's newline will be discarded unless the algorithm *must* break there. For
  /// example, an open curly brace on a non-continuation line should always be kept on the same line
  /// as the tokens before it unless the tokens before it are exactly the length of the line and a
  /// break must be inserted there to prevent the brace from going over the limit.
  private func isDiscretionaryNewlineAllowed(before token: TokenSyntax) -> Bool {
    func isBreakMoreRecentThanNonbreakingContent(_ tokens: [Token]) -> Bool? {
      for token in tokens.reversed() as ReversedCollection {
        switch token {
        case .break(_, _, .elective(ignoresDiscretionary: true)): return false
        case .break: return true
        case .comment, .space, .syntax, .verbatim: return false
        default: break
        }
      }
      return nil
    }

    // First, check the pretty printer tokens that will be added before the text token. If we find
    // a break or newline before we find some other text, we allow a discretionary newline. If we
    // find some other content, we don't allow it.
    //
    // If there were no before tokens, then we do the same check the token stream created thus far,
    // returning true if there were no tokens at all in the stream (which would mean there was a
    // discretionary newline at the beginning of the file).
    if let beforeTokens = beforeMap[token],
      let foundBreakFirst = isBreakMoreRecentThanNonbreakingContent(beforeTokens)
    {
      return foundBreakFirst
    }
    return isBreakMoreRecentThanNonbreakingContent(tokens) ?? true
  }

  /// Appends the newlines to the token stream.
  ///
  /// The newlines will be inserted using one of the following approaches:
  /// - As a new break, whose kind is compatible with the most recent break.
  /// - Overwriting the newlines of the most recent break.
  /// - Appending to the newlines of the most recent break.
  private func appendNewlines(_ newlines: NewlineBehavior) {
    guard let lastBreakIndex = lastBreakIndex else {
      // When there haven't been any breaks yet, there can't be any indentation to maintain so a
      // same break is safe here.
      appendToken(.break(.same, size: 0, newlines: newlines))
      return
    }

    let lastBreak = tokens[lastBreakIndex]
    guard case .break(let kind, let size, let existingNewlines) = lastBreak else {
      fatalError("Found non-break token at lastBreakIndex. TokenStreamCreator is invalid.")
    }

    guard !canMergeNewlinesIntoLastBreak else {
      tokens[lastBreakIndex] = .break(kind, size: size, newlines: existingNewlines + newlines)
      return
    }

    // Otherwise, create and insert a new break whose `kind` is compatible with last break.
    let compatibleKind: BreakKind
    switch kind {
    case .open, .close, .reset, .same:
      compatibleKind = .same
    case .continue, .contextual:
      compatibleKind = kind
    }
    appendToken(.break(compatibleKind, size: 0, newlines: newlines))
  }

  /// Appends a formatting token to the token stream.
  ///
  /// This function also handles collapsing neighboring tokens in situations where that is
  /// desired, like merging adjacent comments and newlines.
  private func appendToken(_ token: Token) {
    func breakAllowsCommentMerge(_ breakKind: BreakKind) -> Bool {
      return breakKind == .same || breakKind == .continue || breakKind == .contextual
    }

    if let last = tokens.last {
      switch (last, token) {
      case (.break(_, _, .escaped), _), (_, .break(_, _, .escaped)):
        lastBreakIndex = tokens.endIndex
        // Don't allow merging for .escaped breaks
        canMergeNewlinesIntoLastBreak = false
        tokens.append(token)
        return
      case (.break(let breakKind, _, .soft(1, _)), .comment(let c2, _, _))
      where breakAllowsCommentMerge(breakKind) && (c2.kind == .docLine || c2.kind == .line):
        // we are search for the pattern of [line comment] - [soft break 1] - [line comment]
        // where the comment type is the same; these can be merged into a single comment
        if let nextToLast = tokens.dropLast().last,
          case let .comment(c1, false, position) = nextToLast,
          c1.kind == c2.kind,
          c1.leadingIndent != nil,
          c2.leadingIndent != nil
        {
          var mergedComment = c1
          mergedComment.addText(c2.text)
          tokens.removeLast()  // remove the soft break
          // replace the original comment with the merged one
          tokens[tokens.count - 1] = .comment(
            mergedComment,
            wasEndOfLine: false,
            position: position
          )

          // need to fix lastBreakIndex because we just removed the last break
          lastBreakIndex = tokens.lastIndex(where: {
            switch $0 {
            case .break: return true
            default: return false
            }
          })
          canMergeNewlinesIntoLastBreak = false

          return
        }

      // If we see a pair of spaces where one or both are flexible, combine them into a new token
      // with the maximum of their counts.
      case (.space(let first, let firstFlexible), .space(let second, let secondFlexible))
      where firstFlexible || secondFlexible:
        tokens[tokens.count - 1] = .space(size: max(first, second), flexible: true)
        return

      default:
        break
      }
    }

    switch token {
    case .break:
      lastBreakIndex = tokens.endIndex
      canMergeNewlinesIntoLastBreak = true
    case .open, .printerControl, .contextualBreakingStart, .enableFormatting, .disableFormatting:
      break
    default:
      canMergeNewlinesIntoLastBreak = false
    }
    tokens.append(token)
  }

  /// Returns true if the first token of the given node is an open delimiter that may desire
  /// special breaking behavior in some cases.
  private func startsWithOpenDelimiter(_ node: Syntax) -> Bool {
    guard let token = node.firstToken(viewMode: .sourceAccurate) else { return false }
    switch token.tokenKind {
    case .leftBrace, .leftParen, .leftSquare: return true
    default: return false
    }
  }

  /// Returns true if open/close breaks should be inserted around the entire function call argument
  /// list.
  private func shouldGroupAroundArgumentList(_ arguments: LabeledExprListSyntax) -> Bool {
    let argumentCount = arguments.count

    // If there are no arguments, there's no reason to break.
    if argumentCount == 0 { return false }

    // If there is more than one argument, we must open/close break around the whole list.
    if argumentCount > 1 { return true }

    return !isCompactSingleFunctionCallArgument(arguments)
  }

  /// Returns whether the `reset` break before an expression's closing delimiter must break when
  /// it's on a different line than the opening delimiter.
  /// - Parameters:
  ///   - expr: An expression that includes opening and closing delimiters and arguments.
  ///   - argumentListPath: A key path for accessing the expression's function call argument list.
  private func mustBreakBeforeClosingDelimiter<T: ExprSyntaxProtocol>(
    of expr: T,
    argumentListPath: KeyPath<T, LabeledExprListSyntax>
  ) -> Bool {
    guard
      let parent = expr.parent,
      parent.is(MemberAccessExprSyntax.self) || parent.is(PostfixIfConfigExprSyntax.self)
    else { return false }

    let argumentList = expr[keyPath: argumentListPath]

    // When there's a single compact argument, there is no extra indentation for the argument and
    // the argument's own internal reset break will reset indentation.
    return !isCompactSingleFunctionCallArgument(argumentList)
  }

  /// Returns true if the argument list can be compacted, even if it spans multiple lines (where
  /// compact means that it can start immediately after the open parenthesis).
  ///
  /// This is true for any argument list that contains a single argument (labeled or unlabeled) that
  /// is an array, dictionary, or closure literal.
  func isCompactSingleFunctionCallArgument(_ argumentList: LabeledExprListSyntax) -> Bool {
    guard argumentList.count == 1 else { return false }

    let expression = argumentList.first!.expression
    return expression.is(ArrayExprSyntax.self) || expression.is(DictionaryExprSyntax.self)
      || expression.is(ClosureExprSyntax.self)
  }

  /// Returns a value indicating whether a statement or member declaration should have a newline
  /// inserted after it, based on the presence of a semicolon and whether or not the formatter is
  /// respecting existing newlines.
  private func shouldInsertNewline(basedOn semicolon: TokenSyntax?) -> Bool {
    if config.respectsExistingLineBreaks {
      // If we are respecting existing newlines, then we only want to force a newline at the end of
      // statements and declarations that don't have a semicolon (i.e., where they are required).
      return semicolon == nil
    } else {
      // If we are not respecting existing newlines, then we always force a newline (this forces
      // even semicolon-delimited statements onto separate lines).
      return true
    }
  }

  /// Adds a grouping around certain subexpressions during `InfixOperatorExpr` visitation.
  ///
  /// Adding groups around these expressions allows them to prefer breaking onto a newline before
  /// the expression, keeping the entire expression together when possible, before breaking inside
  /// the expression. This is a hand-crafted list of expressions that generally look better when the
  /// break(s) before the expression fire before breaks inside of the expression.
  private func maybeGroupAroundSubexpression(
    _ expr: ExprSyntax,
    combiningOperator operatorExpr: ExprSyntax? = nil
  ) {
    switch Syntax(expr).kind {
    case .memberAccessExpr, .subscriptCallExpr:
      before(expr.firstToken(viewMode: .sourceAccurate), tokens: .open)
      after(expr.lastToken(viewMode: .sourceAccurate), tokens: .close)
    default:
      break
    }

    // When a function call expression is assigned to an lvalue, we omit the group around the
    // function call so that the callee and open parenthesis can remain on the same line, if they
    // fit. This is a frequent enough case that the outcome looks better with the exception in
    // place.
    if expr.is(FunctionCallExprSyntax.self),
      let operatorExpr = operatorExpr, !isAssigningOperator(operatorExpr)
    {
      before(expr.firstToken(viewMode: .sourceAccurate), tokens: .open)
      after(expr.lastToken(viewMode: .sourceAccurate), tokens: .close)
    }
  }

  /// Returns whether the given expression consists of multiple subexpressions. Certain expressions
  /// that are known to wrap an expression, e.g. try expressions, are handled by checking the
  /// expression that they contain.
  private func isCompoundExpression(_ expr: ExprSyntax) -> Bool {
    if let modifiedExpr = expr.asProtocol(KeywordModifiedExprSyntaxProtocol.self) {
      return isCompoundExpression(modifiedExpr.expression)
    }
    switch Syntax(expr).as(SyntaxEnum.self) {
    case .infixOperatorExpr, .ternaryExpr, .isExpr, .asExpr:
      return true
    case .tupleExpr(let tupleExpr) where tupleExpr.elements.count == 1:
      return isCompoundExpression(tupleExpr.elements.first!.expression)
    default:
      return false
    }
  }

  /// Returns whether the given operator behaves as an assignment, to assign a right-hand-side to a
  /// left-hand-side in a `InfixOperatorExpr`.
  ///
  /// Assignment is defined as either being an assignment operator (i.e. `=`) or any operator that
  /// uses "assignment" precedence.
  private func isAssigningOperator(_ operatorExpr: ExprSyntax) -> Bool {
    if operatorExpr.is(AssignmentExprSyntax.self) {
      return true
    }
    if let binOpExpr = operatorExpr.as(BinaryOperatorExprSyntax.self) {
      if let binOp = operatorTable.infixOperator(named: binOpExpr.operator.text),
        let precedenceGroup = binOp.precedenceGroup, precedenceGroup == "AssignmentPrecedence"
      {
        return true
      }
    }
    return false
  }

  /// Walks the expression and returns the leftmost subexpression if it is parenthesized (which
  /// might be the expression itself).
  ///
  /// - Parameter expr: The expression whose parenthesized leftmost subexpression should be
  ///   returned.
  /// - Returns: The parenthesized leftmost subexpression, or nil if the leftmost subexpression was
  ///   not parenthesized.
  private func parenthesizedLeftmostExpr(of expr: ExprSyntax) -> TupleExprSyntax? {
    switch Syntax(expr).as(SyntaxEnum.self) {
    case .tupleExpr(let tupleExpr) where tupleExpr.elements.count == 1:
      return tupleExpr
    case .infixOperatorExpr(let infixOperatorExpr):
      return parenthesizedLeftmostExpr(of: infixOperatorExpr.leftOperand)
    case .ternaryExpr(let ternaryExpr):
      return parenthesizedLeftmostExpr(of: ternaryExpr.condition)
    default:
      return nil
    }
  }

  /// Walks the expression and returns the leftmost subexpression (which might be the expression
  /// itself) if the leftmost child is a node of the given type or if it is a unary operation
  /// applied to a node of the given type.
  ///
  /// - Parameter expr: The expression whose leftmost matching subexpression should be returned.
  /// - Returns: The leftmost subexpression, or nil if the leftmost subexpression was not the
  ///   desired type.
  private func leftmostExpr(
    of expr: ExprSyntax,
    ifMatching predicate: (ExprSyntax) -> Bool
  ) -> ExprSyntax? {
    if predicate(expr) {
      return expr
    }
    switch Syntax(expr).as(SyntaxEnum.self) {
    case .infixOperatorExpr(let infixOperatorExpr):
      return leftmostExpr(of: infixOperatorExpr.leftOperand, ifMatching: predicate)
    case .asExpr(let asExpr):
      return leftmostExpr(of: asExpr.expression, ifMatching: predicate)
    case .isExpr(let isExpr):
      return leftmostExpr(of: isExpr.expression, ifMatching: predicate)
    case .forceUnwrapExpr(let forcedValueExpr):
      return leftmostExpr(of: forcedValueExpr.expression, ifMatching: predicate)
    case .optionalChainingExpr(let optionalChainingExpr):
      return leftmostExpr(of: optionalChainingExpr.expression, ifMatching: predicate)
    case .postfixOperatorExpr(let postfixUnaryExpr):
      return leftmostExpr(of: postfixUnaryExpr.expression, ifMatching: predicate)
    case .prefixOperatorExpr(let prefixOperatorExpr):
      return leftmostExpr(of: prefixOperatorExpr.expression, ifMatching: predicate)
    case .ternaryExpr(let ternaryExpr):
      return leftmostExpr(of: ternaryExpr.condition, ifMatching: predicate)
    case .functionCallExpr(let functionCallExpr):
      return leftmostExpr(of: functionCallExpr.calledExpression, ifMatching: predicate)
    case .subscriptCallExpr(let subscriptExpr):
      return leftmostExpr(of: subscriptExpr.calledExpression, ifMatching: predicate)
    case .memberAccessExpr(let memberAccessExpr):
      return memberAccessExpr.base.flatMap { leftmostExpr(of: $0, ifMatching: predicate) }
    case .postfixIfConfigExpr(let postfixIfConfigExpr):
      return postfixIfConfigExpr.base.flatMap { leftmostExpr(of: $0, ifMatching: predicate) }
    default:
      return nil
    }
  }

  /// Walks the expression and returns the leftmost multiline string literal (which might be the
  /// expression itself) if the leftmost child is a multiline string literal or if it is a unary
  /// operation applied to a multiline string literal.
  ///
  /// - Parameter expr: The expression whose leftmost multiline string literal should be returned.
  /// - Returns: The leftmost multiline string literal, or nil if the leftmost subexpression was
  ///   not a multiline string literal.
  private func leftmostMultilineStringLiteral(of expr: ExprSyntax) -> StringLiteralExprSyntax? {
    return leftmostExpr(of: expr) {
      $0.as(StringLiteralExprSyntax.self)?.openingQuote.tokenKind == .multilineStringQuote
    }?.as(StringLiteralExprSyntax.self)
  }

  /// Returns the outermost node enclosing the given node whose closing delimiter(s) must be kept
  /// alongside the last token of the given node. Any tokens between `node.lastToken` and the
  /// returned node's `lastToken` are delimiter tokens that shouldn't be preceded by a break.
  private func outermostEnclosingNode(from node: Syntax) -> Syntax? {
    guard let afterToken = node.lastToken(viewMode: .sourceAccurate)?.nextToken(viewMode: .all),
      closingDelimiterTokens.contains(afterToken)
    else {
      return nil
    }
    var parenthesizedExpr = afterToken.parent
    while let nextToken = parenthesizedExpr?.lastToken(viewMode: .sourceAccurate)?.nextToken(viewMode: .all),
      closingDelimiterTokens.contains(nextToken),
      let nextExpr = nextToken.parent
    {
      parenthesizedExpr = nextExpr
    }
    while let parent = parenthesizedExpr?.parent,
      parent.is(OptionalChainingExprSyntax.self) || parent.is(ForceUnwrapExprSyntax.self),
      parent.firstToken(viewMode: .sourceAccurate) == parenthesizedExpr?.firstToken(viewMode: .sourceAccurate)
    {
      parenthesizedExpr = parent
    }
    return parenthesizedExpr
  }

  /// Determines if indentation should be stacked around a subexpression to the right of the given
  /// operator, and, if so, returns the node after which indentation stacking should be closed,
  /// whether or not the continuation state should be reset as well, and whether or not a group
  /// should be placed around the operator and the expression.
  ///
  /// Stacking is applied around parenthesized expressions, but also for low-precedence operators
  /// that frequently occur in long chains, such as logical AND (`&&`) and OR (`||`) in conditional
  /// statements. In this case, the extra level of indentation helps to improve readability with the
  /// operators inside those conditions even when parentheses are not used.
  private func stackedIndentationBehavior(
    after operatorExpr: ExprSyntax? = nil,
    rhs: ExprSyntax
  ) -> (unindentingNode: Syntax, shouldReset: Bool, breakKind: OpenBreakKind, shouldGroup: Bool)? {
    // Check for logical operators first, and if it's that kind of operator, stack indentation
    // around the entire right-hand-side. We have to do this check before checking the RHS for
    // parentheses because if the user writes something like `... && (foo) > bar || ...`, we don't
    // want the indentation stacking that starts before the `&&` to stop after the closing
    // parenthesis in `(foo)`.
    //
    // We also want to reset after undoing the stacked indentation so that we have a visual
    // indication that the subexpression has ended.
    if let binOpExpr = operatorExpr?.as(BinaryOperatorExprSyntax.self) {
      if let binOp = operatorTable.infixOperator(named: binOpExpr.operator.text),
        let precedenceGroup = binOp.precedenceGroup,
        precedenceGroup == "LogicalConjunctionPrecedence"
          || precedenceGroup == "LogicalDisjunctionPrecedence"
      {
        // When `rhs` side is the last sequence in an enclosing parenthesized expression, absorb the
        // paren into the right hand side by unindenting after the final closing paren. This glues
        // the paren to the last token of `rhs`.
        if let unindentingParenExpr = outermostEnclosingNode(from: Syntax(rhs)) {
          return (
            unindentingNode: unindentingParenExpr,
            shouldReset: true,
            breakKind: .continuation,
            shouldGroup: true
          )
        }
        return (
          unindentingNode: Syntax(rhs),
          shouldReset: true,
          breakKind: .continuation,
          shouldGroup: true
        )
      }
    }

    // If the right-hand-side is a ternary expression, stack indentation around the condition so
    // that it is indented relative to the `?` and `:` tokens.
    if let ternaryExpr = rhs.as(TernaryExprSyntax.self) {
      // We don't try to absorb any parens in this case, because the condition of a ternary cannot
      // be grouped with any exprs outside of the condition.
      return (
        unindentingNode: Syntax(ternaryExpr.condition),
        shouldReset: false,
        breakKind: .continuation,
        shouldGroup: true
      )
    }

    // If the right-hand-side of the operator is or starts with a parenthesized expression, stack
    // indentation around the operator and those parentheses. We don't need to reset here because
    // the parentheses are sufficient to provide a visual indication of the nesting relationship.
    if let parenthesizedExpr = parenthesizedLeftmostExpr(of: rhs) {
      // When `rhs` side is the last sequence in an enclosing parenthesized expression, absorb the
      // paren into the right hand side by unindenting after the final closing paren. This glues the
      // paren to the last token of `rhs`.
      if let unindentingParenExpr = outermostEnclosingNode(from: Syntax(rhs)) {
        return (
          unindentingNode: unindentingParenExpr,
          shouldReset: true,
          breakKind: .continuation,
          shouldGroup: false
        )
      }

      if let innerExpr = parenthesizedExpr.elements.first?.expression,
        let stringLiteralExpr = innerExpr.as(StringLiteralExprSyntax.self),
        stringLiteralExpr.openingQuote.tokenKind == .multilineStringQuote
      {
        pendingMultilineStringBreakKinds[stringLiteralExpr] = .continue
        return nil
      }

      return (
        unindentingNode: Syntax(parenthesizedExpr),
        shouldReset: false,
        breakKind: .continuation,
        shouldGroup: false
      )
    }

    // If the expression is a multiline string that is unparenthesized, create a block-based
    // indentation scope and have the segments aligned inside it.
    if let stringLiteralExpr = leftmostMultilineStringLiteral(of: rhs) {
      pendingMultilineStringBreakKinds[stringLiteralExpr] = .same
      return (
        unindentingNode: Syntax(stringLiteralExpr),
        shouldReset: false,
        breakKind: .block,
        shouldGroup: false
      )
    }

    if let leftmostExpr = leftmostExpr(
      of: rhs,
      ifMatching: {
        $0.is(IfExprSyntax.self) || $0.is(SwitchExprSyntax.self)
      }
    ) {
      return (
        unindentingNode: Syntax(leftmostExpr),
        shouldReset: false,
        breakKind: .block,
        shouldGroup: true
      )
    }

    // Otherwise, don't stack--use regular continuation breaks instead.
    return nil
  }

  /// Returns a value indicating whether whitespace should be required around the given operator,
  /// for the given configuration.
  ///
  /// If spaces are not required (for example, range operators), then the formatter will also forbid
  /// breaks around the operator. This is to prevent situations where a break could occur before an
  /// unspaced operator (e.g., turning `0...10` into `0<newline>...10`), which would be a breaking
  /// change because it would treat it as a prefix operator `...10` instead of an infix operator.
  private func shouldRequireWhitespace(around operatorExpr: ExprSyntax) -> Bool {
    // Note that we look at the operator itself to make this determination, not the token kind.
    // The token kind (spaced or unspaced operator) represents how the *user* wrote it, and we want
    // to ignore that and apply our own rules.
    if let binaryOperator = operatorExpr.as(BinaryOperatorExprSyntax.self) {
      let token = binaryOperator.operator
      if !config.spacesAroundRangeFormationOperators,
        let binOp = operatorTable.infixOperator(named: token.text),
        let precedenceGroup = binOp.precedenceGroup, precedenceGroup == "RangeFormationPrecedence"
      {
        // We want to omit whitespace around range formation operators if possible. We can't do this
        // if the token is either preceded by a postfix operator, followed by a prefix operator, or
        // followed by a dot (for example, in an implicit member reference)---removing the spaces in
        // those situations would cause the parser to greedily treat the combined sequence of
        // operator characters as a single operator.
        if case .postfixOperator? = token.previousToken(viewMode: .all)?.tokenKind { return true }

        switch token.nextToken(viewMode: .all)?.tokenKind {
        case .prefixOperator?, .period?: return true
        default: return false
        }
      }
    }

    // For all other operators, we want to require whitespace on each side. That's always safe, so
    // we don't need to be concerned about neighboring operator tokens. For example, we don't need
    // to be concerned about the user writing "4+-5" when they meant "4 + -5", because Swift would
    // always parse the former as "4 +- 5".
    return true
  }

  /// Appends the given node to the token stream without applying any formatting or printing tokens.
  ///
  /// - Parameter node: A node that is ignored by the formatter.
  private func appendFormatterIgnored(node: Syntax) {
    // The first line of text in the `verbatim` token is printed with correct indentation, based on
    // the previous tokens. The leading trivia of the first token needs to be excluded from the
    // `verbatim` token in order for the first token to be printed with correct indentation. All
    // following lines in the ignored node are printed as-is with no changes to indentation.
    var nodeText = node.description
    let firstToken = node.firstToken(viewMode: .sourceAccurate)
    if let firstToken {
      extractLeadingTrivia(firstToken)
      let leadingTriviaText = firstToken.leadingTrivia.reduce(into: "") { $1.write(to: &$0) }
      nodeText = String(nodeText.dropFirst(leadingTriviaText.count))
    }

    // The leading trivia of the next token, after the ignored node, may contain content that
    // belongs with the ignored node. The trivia extraction that is performed for `lastToken` later
    // excludes that content so it needs to be extracted and added to the token stream here.
    var endPosition = node.endPosition
    if let next = node.lastToken(viewMode: .sourceAccurate)?.nextToken(viewMode: .all),
      let trivia = next.leadingTrivia.first
    {
      switch trivia {
      case .lineComment, .blockComment, .docLineComment, .docBlockComment:
        trivia.write(to: &nodeText)
        endPosition = next.position + trivia.sourceLength
      default:
        // All other kinds of trivia are inserted into the token stream by `extractLeadingTrivia`
        // when the relevant token is visited.
        break
      }
    }

    if let firstToken {
      generateEnableFormattingIfNecessary(
        firstToken.positionAfterSkippingLeadingTrivia..<firstToken.endPositionBeforeTrailingTrivia
      )
    }
    appendToken(.verbatim(Verbatim(text: nodeText, indentingBehavior: .firstLine)))
    generateDisableFormattingIfNecessary(endPosition)

    // Add this break so that trivia parsing will allow discretionary newlines after the node.
    appendToken(.break(.same, size: 0))
  }

  /// Cleans up state related to inserting contextual breaks throughout expressions during
  /// `visitPost` for an expression that is the root of an expression tree.
  private func clearContextualBreakState<T: ExprSyntaxProtocol>(_ expr: T) {
    let exprID = expr.id
    if rootExprs.remove(exprID) != nil {
      preVisitedExprs.removeAll()
    }
  }

  /// Visits the given expression node and all of the nested expression nodes, inserting tokens
  /// necessary for contextual breaking throughout the expression. Records the nodes that were
  /// visited so that they can be skipped later.
  private func preVisitInsertingContextualBreaks<T: ExprSyntaxProtocol & Equatable>(_ expr: T) {
    let exprID = expr.id
    if !preVisitedExprs.contains(exprID) {
      rootExprs.insert(exprID)
      insertContextualBreaks(ExprSyntax(expr), isTopLevel: true)
    }
  }

  /// Recursively visits nested expressions from the given expression inserting contextual breaking
  /// tokens. When visiting an expression node, `preVisitInsertingContextualBreaks(_:)` should be
  /// called instead of this helper.
  @discardableResult
  private func insertContextualBreaks(
    _ expr: ExprSyntax,
    isTopLevel: Bool
  ) -> (hasCompoundExpression: Bool, hasMemberAccess: Bool) {
    preVisitedExprs.insert(expr.id)
    if let memberAccessExpr = expr.as(MemberAccessExprSyntax.self) {
      // When the member access is part of a calling expression, the break before the dot is
      // inserted when visiting the parent node instead so that the break is inserted before any
      // scoping tokens (e.g. `contextualBreakingStart`, `open`).
      if memberAccessExpr.base != nil && expr.parent?.isProtocol(CallingExprSyntaxProtocol.self) != true {
        before(memberAccessExpr.period, tokens: .break(.contextual, size: 0))
      }
      var hasCompoundExpression = false
      if let base = memberAccessExpr.base {
        (hasCompoundExpression, _) = insertContextualBreaks(base, isTopLevel: false)
      }
      if isTopLevel {
        before(expr.firstToken(viewMode: .sourceAccurate), tokens: .contextualBreakingStart)
        after(expr.lastToken(viewMode: .sourceAccurate), tokens: .contextualBreakingEnd)
      }
      return (hasCompoundExpression, true)
    } else if let postfixIfExpr = expr.as(PostfixIfConfigExprSyntax.self),
      let base = postfixIfExpr.base
    {
      // For postfix-if expressions with bases (i.e., they aren't the first `#if` nested inside
      // another `#if`), add contextual breaks before the top-level clauses (and the terminating
      // `#endif`) so that they nest or line-up properly based on the preceding node. We don't do
      // this for initial nested `#if`s because they will already get open/close breaks to control
      // their indentation from their parent clause.
      before(postfixIfExpr.firstToken(viewMode: .sourceAccurate), tokens: .contextualBreakingStart)
      after(postfixIfExpr.lastToken(viewMode: .sourceAccurate), tokens: .contextualBreakingEnd)

      for clause in postfixIfExpr.config.clauses {
        before(clause.poundKeyword, tokens: .break(.contextual, size: 0, newlines: .soft))
      }
      before(postfixIfExpr.config.poundEndif, tokens: .break(.contextual, size: 0, newlines: .soft))

      return insertContextualBreaks(base, isTopLevel: false)
    } else if let callingExpr = expr.asProtocol(CallingExprSyntaxProtocol.self) {
      let calledExpression = callingExpr.calledExpression
      let (hasCompoundExpression, hasMemberAccess) =
        insertContextualBreaks(calledExpression, isTopLevel: false)

      let shouldGroup =
        hasMemberAccess && (hasCompoundExpression || !isTopLevel)
        && config.lineBreakAroundMultilineExpressionChainComponents
      let beforeTokens: [Token] =
        shouldGroup ? [.contextualBreakingStart, .open] : [.contextualBreakingStart]
      let afterTokens: [Token] =
        shouldGroup ? [.contextualBreakingEnd, .close] : [.contextualBreakingEnd]

      if let calledMemberAccessExpr = calledExpression.as(MemberAccessExprSyntax.self) {
        if calledMemberAccessExpr.base != nil {
          if isNestedInPostfixIfConfig(node: Syntax(calledMemberAccessExpr)) {
            before(calledMemberAccessExpr.period, tokens: [.break(.same, size: 0)])
          } else {
            before(calledMemberAccessExpr.period, tokens: [.break(.contextual, size: 0)])
          }
        }
        before(calledMemberAccessExpr.period, tokens: beforeTokens)
        after(expr.lastToken(viewMode: .sourceAccurate), tokens: afterTokens)
        if isTopLevel {
          before(expr.firstToken(viewMode: .sourceAccurate), tokens: .contextualBreakingStart)
          after(expr.lastToken(viewMode: .sourceAccurate), tokens: .contextualBreakingEnd)
        }
      } else {
        before(expr.firstToken(viewMode: .sourceAccurate), tokens: beforeTokens)
        after(expr.lastToken(viewMode: .sourceAccurate), tokens: afterTokens)
      }
      return (true, hasMemberAccess)
    }

    // Otherwise, it's an expression that isn't calling another expression (e.g. array or
    // dictionary, identifier, etc.). Wrap it in a breaking context but don't try to pre-visit
    // children nodes.
    before(expr.firstToken(viewMode: .sourceAccurate), tokens: .contextualBreakingStart)
    after(expr.lastToken(viewMode: .sourceAccurate), tokens: .contextualBreakingEnd)
    let hasCompoundExpression = !expr.is(DeclReferenceExprSyntax.self)
    return (hasCompoundExpression, false)
  }

  /// Marks a comma-delimited region for the given list, inserting start/end tokens
  /// and recording the last element’s trailing comma (if any) to be ignored.
  ///
  /// - Parameters:
  ///   - node: The comma-separated list syntax node.
  ///   - isCollectionLiteral: Indicates whether the list should be treated as a collection literal during formatting.
  ///     If `true`, the list is affected by the `multiElementCollectionTrailingCommas` configuration.
  private func markCommaDelimitedRegion<Node: CommaSeparatedListSyntaxProtocol>(
    _ node: Node,
    isCollectionLiteral: Bool
  ) {
    if let lastElement = node.last {
      if let trailingComma = lastElement.trailingComma {
        ignoredTokens.insert(trailingComma)
      }
      before(node.first?.firstToken(viewMode: .sourceAccurate), tokens: .commaDelimitedRegionStart)
      if let lastToken = node.lastNodeForTrailingComma?.lastToken(viewMode: .sourceAccurate) {
        let position =
          lastElement.trailingComma?.positionAfterSkippingLeadingTrivia
          ?? lastToken.endPositionBeforeTrailingTrivia
        let endToken =
          Token.commaDelimitedRegionEnd(
            isCollection: isCollectionLiteral,
            hasTrailingComma: lastElement.trailingComma != nil,
            isSingleElement: node.first == lastElement,
            position: position
          )
        after(lastToken, tokens: [endToken])
      }
    }
  }
}

private func isNestedInPostfixIfConfig(node: Syntax) -> Bool {
  var this: Syntax? = node

  while this?.parent != nil {
    // This guard handles the situation where a type with its own modifiers
    // is nested inside of an if config. That type should not count as being
    // in a postfix if config because its entire body is inside the if config.
    if this?.is(LabeledExprSyntax.self) == true {
      return false
    }

    if this?.is(IfConfigDeclSyntax.self) == true && this?.parent?.is(PostfixIfConfigExprSyntax.self) == true {
      return true
    }

    this = this?.parent
  }

  return false
}

extension Syntax {
  /// Creates a pretty-printable token stream for the provided Syntax node.
  func makeTokenStream(
    configuration: Configuration,
    selection: Selection,
    operatorTable: OperatorTable,
    whitespaceOnly: Bool = false
  ) -> [Token] {
    // In whitespace-only mode (used by WhitespaceLinter), comments must not be moved across infix
    // operators because doing so reorders non-whitespace tokens relative to the user's source text.
    let commentsMoved =
      whitespaceOnly ? self : CommentMovingRewriter(selection: selection).rewrite(self)
    return TokenStreamCreator(
      configuration: configuration,
      selection: selection,
      operatorTable: operatorTable,
      whitespaceOnly: whitespaceOnly
    ).makeStream(from: commentsMoved)
  }
}

/// Rewriter that relocates comment trivia around nodes where comments are known to be better
/// formatted when placed before or after the node.
///
/// For example, comments after binary operators are relocated to be before the operator, which
/// results in fewer line breaks with the comment closer to the relevant tokens.
class CommentMovingRewriter: SyntaxRewriter {
  init(selection: Selection = .infinite) {
    self.selection = selection
  }

  private let selection: Selection

  override func visit(_ node: SourceFileSyntax) -> SourceFileSyntax {
    if shouldFormatterIgnore(file: node) {
      return node
    }
    return super.visit(node)
  }

  override func visit(_ node: CodeBlockItemSyntax) -> CodeBlockItemSyntax {
    if shouldFormatterIgnore(node: Syntax(node))
      || !selection.overlapsOrTouches(node.position..<node.endPosition)
    {
      return node
    }
    return super.visit(node)
  }

  override func visit(_ node: MemberBlockItemSyntax) -> MemberBlockItemSyntax {
    if shouldFormatterIgnore(node: Syntax(node))
      || !selection.overlapsOrTouches(node.position..<node.endPosition)
    {
      return node
    }
    return super.visit(node)
  }

  override func visit(_ node: InfixOperatorExprSyntax) -> ExprSyntax {
    var node = super.visit(node).as(InfixOperatorExprSyntax.self)!
    guard
      node.rightOperand.hasAnyPrecedingComment,
      isReorderedOperatorSpanInsideSelection(node)
    else {
      return ExprSyntax(node)
    }

    // Rearrange the comments around the operators to make it easier to break properly later.
    // Since we break on the left of operators (except for assignment), line comments between an
    // operator and the right-hand-side of an expression should be moved to the left of the
    // operator. Block comments can remain where they're originally located since they don't force
    // breaks.
    let operatorLeading = node.operator.leadingTrivia
    var operatorTrailing = node.operator.trailingTrivia
    let rhsLeading = node.rightOperand.leadingTrivia

    let operatorTrailingLineComment: Trivia
    if operatorTrailing.hasLineComment {
      operatorTrailingLineComment = [operatorTrailing.pieces.last!]
      operatorTrailing = Trivia(pieces: operatorTrailing.dropLast())
    } else {
      operatorTrailingLineComment = []
    }

    if operatorLeading.containsNewlines {
      node.operator.leadingTrivia = operatorLeading + operatorTrailingLineComment + rhsLeading
      node.operator.trailingTrivia = operatorTrailing
    } else {
      node.leftOperand.trailingTrivia += operatorTrailingLineComment
      node.operator.leadingTrivia = rhsLeading
      node.operator.trailingTrivia = operatorTrailing
    }
    node.rightOperand.leadingTrivia = []

    return ExprSyntax(node)
  }

  /// Returns `true` if the span between `node.operator` and `node.rightOperand` (excluding the
  /// right operand's leading trivia) is completely contained within a single selection range.
  private func isReorderedOperatorSpanInsideSelection(_ node: InfixOperatorExprSyntax) -> Bool {
    switch selection {
    case .infinite:
      return true
    case .ranges(let ranges):
      let start = node.operator.position
      let end = node.rightOperand.positionAfterSkippingLeadingTrivia
      return ranges.contains { $0.lowerBound <= start && end <= $0.upperBound }
    case .unresolvedLineRanges:
      fatalError("Must resolve Selection before calling isReorderedOperatorSpanInsideSelection")
    }
  }

  /// Extracts trivia containing and related to line comments from `token`'s leading trivia. Returns
  /// 2 trivia collections: the trivia that wasn't extracted and should remain in `token`'s leading
  /// trivia and the trivia that meets the criteria for extraction.
  /// - Parameter token: A token whose leading trivia should be split to extract line comments.
  private func extractLineCommentTrivia(
    from token: TokenSyntax
  ) -> (remainingTrivia: Trivia, extractedTrivia: Trivia) {
    var pendingPieces = [TriviaPiece]()
    var keepWithTokenPieces = [TriviaPiece]()
    var extractingPieces = [TriviaPiece]()

    // Line comments and adjacent newlines are extracted so they can be moved to a different token's
    // leading trivia, while all other kinds of tokens are left as-is.
    var lastPiece: TriviaPiece?
    for piece in token.leadingTrivia {
      defer { lastPiece = piece }
      switch piece {
      case .lineComment:
        extractingPieces.append(contentsOf: pendingPieces)
        pendingPieces.removeAll()
        extractingPieces.append(piece)
      case .blockComment, .docLineComment, .docBlockComment:
        keepWithTokenPieces.append(contentsOf: pendingPieces)
        pendingPieces.removeAll()
        keepWithTokenPieces.append(piece)
      case .newlines, .carriageReturns, .carriageReturnLineFeeds:
        if case .lineComment = lastPiece {
          extractingPieces.append(piece)
        } else {
          pendingPieces.append(piece)
        }
      default:
        pendingPieces.append(piece)
      }
    }
    keepWithTokenPieces.append(contentsOf: pendingPieces)
    return (Trivia(pieces: keepWithTokenPieces), Trivia(pieces: extractingPieces))
  }
}

extension TriviaPiece {
  /// True if the trivia piece is unexpected text.
  fileprivate var isUnexpectedText: Bool {
    switch self {
    case .unexpectedText: return true
    default: return false
    }
  }
}

/// Returns whether the given trivia includes a directive to ignore formatting for the next node.
///
/// - Parameters:
///   - trivia: Leading trivia for a node that the formatter supports ignoring.
///   - isWholeFile: Whether to search for a whole-file ignore directive or per node ignore.
/// - Returns: Whether the trivia contains the specified type of ignore directive.
private func isFormatterIgnorePresent(inTrivia trivia: Trivia, isWholeFile: Bool) -> Bool {
  func isFormatterIgnore(in commentText: String, prefix: String, suffix: String) -> Bool {
    let trimmed =
      commentText.dropFirst(prefix.count)
      .dropLast(suffix.count)
      .trimmingCharacters(in: .whitespaces)
    let pattern = isWholeFile ? "swift-format-ignore-file" : "swift-format-ignore"
    return trimmed == pattern
  }

  for piece in trivia {
    switch piece {
    case .lineComment(let text):
      if isFormatterIgnore(in: text, prefix: "//", suffix: "") { return true }
      break
    case .blockComment(let text):
      if isFormatterIgnore(in: text, prefix: "/*", suffix: "*/") { return true }
      break
    default:
      break
    }
  }
  return false
}

/// Returns whether the formatter should ignore the given node by printing it without changing the
/// node's internal text representation (i.e. print all text inside of the node as it was in the
/// original source).
///
/// - Note: The caller is responsible for ensuring that the given node is a type of node that can
/// be safely ignored.
///
/// - Parameter node: A node that can be safely ignored.
private func shouldFormatterIgnore(node: Syntax) -> Bool {
  // Regardless of the level of nesting, if the ignore directive is present on the first token
  // contained within the node then the entire node is eligible for ignoring.
  return isFormatterIgnorePresent(inTrivia: node.allPrecedingTrivia, isWholeFile: false)
}

/// Returns whether the formatter should ignore the given file by printing it without changing the
/// any if its nodes' internal text representation (i.e. print all text inside of the file as it was
/// in the original source).
///
/// - Parameter file: The root syntax node for a source file.
private func shouldFormatterIgnore(file: SourceFileSyntax) -> Bool {
  return isFormatterIgnorePresent(inTrivia: file.allPrecedingTrivia, isWholeFile: true)
}

/// Returns whether the given token is the first token of a declaration that the compiler attaches
/// the comments before that token to as documentation.
///
/// These are the declarations that are items of a code block or member block, except for those that
/// the compiler handles before it looks for documentation comments (`#if`, `#sourceLocation`,
/// `#warning`, and `#error`).
///
/// - Parameter token: The token to test.
private func startsDocumentableDeclaration(_ token: TokenSyntax) -> Bool {
  var node = Syntax(token)
  while let parent = node.parent, parent.firstToken(viewMode: .sourceAccurate) == token {
    if parent.is(CodeBlockItemSyntax.self) || parent.is(MemberBlockItemSyntax.self) {
      guard let decl = node.as(DeclSyntax.self) else { return false }
      if decl.is(IfConfigDeclSyntax.self) || decl.is(PoundSourceLocationSyntax.self) {
        return false
      }
      if let macroExpansion = decl.as(MacroExpansionDeclSyntax.self),
        ["warning", "error"].contains(macroExpansion.macroName.text)
      {
        return false
      }
      return true
    }
    node = parent
  }
  return false
}

/// Returns whether the given token is contained within a formatter-ignored item.
///
/// When an item is formatter-ignored, its entire subtree is emitted as a single verbatim token and
/// none of its tokens are visited individually. Code that wants to attach tokens after such a token
/// (via `after(_:tokens:)`) must account for the fact that those tokens would be silently dropped.
///
/// - Parameter token: The token to test.
private func isFormatterIgnored(_ token: TokenSyntax) -> Bool {
  // Only `CodeBlockItem` and `MemberBlockItem` nodes are emitted verbatim via the per-item ignore
  // path, so those are the only ancestors that can prevent `token` from being visited.
  var node = Syntax(token).parent
  while let current = node {
    if current.is(CodeBlockItemSyntax.self) || current.is(MemberBlockItemSyntax.self) {
      return shouldFormatterIgnore(node: current)
    }
    node = current.parent
  }
  return false
}

extension NewlineBehavior {
  static func + (lhs: NewlineBehavior, rhs: NewlineBehavior) -> NewlineBehavior {
    switch (lhs, rhs) {
    case (.elective, _):
      // `rhs` is either also elective or a required newline, which overwrites elective.
      return rhs
    case (_, .elective):
      // `lhs` is either also elective or a required newline, which overwrites elective.
      return lhs

    case (.escaped, _):
      return rhs
    case (_, .escaped):
      return lhs
    case (.soft(let lhsCount, let lhsDiscretionary), .soft(let rhsCount, let rhsDiscretionary)):
      let mergedCount: Int
      if lhsDiscretionary && rhsDiscretionary {
        mergedCount = lhsCount + rhsCount
      } else if lhsDiscretionary {
        mergedCount = lhsCount
      } else if rhsDiscretionary {
        mergedCount = rhsCount
      } else {
        mergedCount = max(lhsCount, rhsCount)
      }
      return .soft(count: mergedCount, discretionary: lhsDiscretionary || rhsDiscretionary)

    case (.soft(let softCount, _), .hard(let hardCount)),
      (.hard(let hardCount), .soft(let softCount, _)):
      return .hard(count: max(softCount, hardCount))

    case (.hard(let lhsCount), .hard(let rhsCount)):
      return .hard(count: lhsCount + rhsCount)
    }
  }
}
