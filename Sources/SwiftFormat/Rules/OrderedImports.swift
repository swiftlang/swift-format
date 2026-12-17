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

/// Imports must be lexicographically ordered and (optionally) logically grouped at the top of each source file.
/// The order of the import groups is 1) regular imports, 2) declaration imports, 3) @\_implementationOnly
/// imports, and 4) @testable imports. These groups are separated by a single blank line. Blank lines in
/// between the import declarations are removed.
///
/// Logical grouping is enabled by default but can be disabled via the `orderedImports.shouldGroupImports`
/// configuration option to limit this rule to lexicographic ordering.
///
/// By default, imports within conditional compilation blocks (`#if`, `#elseif`, `#else`) are not ordered.
/// This behavior can be controlled via the `orderedImports.includeConditionalImports` configuration option.
///
/// Lint: If an import appears anywhere other than the beginning of the file it resides in,
///       not lexicographically ordered, (optionally) not in the appropriate import group, or not separated
///       from other import groups and the following code by exactly one blank line, a lint error is raised.
///
/// Format: Imports will be reordered and (optionally) grouped at the top of the file.
@_spi(Rules)
public final class OrderedImports: SyntaxFormatRule {

  public override func visit(_ node: SourceFileSyntax) -> SourceFileSyntax {
    var newNode = node
    newNode.statements = orderImports(in: node.statements)

    // A shebang line ends with a newline that is stored as leading trivia on
    // the first statement. Reordering can treat that newline (and any blank
    // lines right after it) as leading blank lines of the file header and drop
    // them, which pulls the following comment or import up onto the shebang
    // line. Put the leading newlines back so the shebang keeps its own line.
    if node.shebang != nil, !newNode.statements.isEmpty {
      let original = leadingNewlineCount(of: node.statements)
      let updated = leadingNewlineCount(of: newNode.statements)
      if updated < original {
        newNode.statements.leadingTrivia =
          .newlines(original - updated) + newNode.statements.leadingTrivia
      }
    }
    return newNode
  }

  private func orderImports(in codeBlockItemList: CodeBlockItemListSyntax) -> CodeBlockItemListSyntax {
    if case .ranges = context.selection {
      return orderImportsWithSelection(in: codeBlockItemList)
    }
    return orderImportsInSlice(codeBlockItemList)
  }

  /// Orders imports in `codeBlockItemList` when a partial line/offset selection is active.
  ///
  /// Reordering a group of imports can move declarations across the entire import span (and across
  /// any code blocks that appear before a misplaced import). Therefore, imports at a given scope
  /// are reordered and diagnosed only when all statements in the affected span lie inside the
  /// active selection. When only part of the file is selected, trailing statements after the last
  /// import that lie outside the selection are left untouched so their leading trivia and AST nodes
  /// are preserved verbatim.
  private func orderImportsWithSelection(
    in codeBlockItemList: CodeBlockItemListSyntax
  ) -> CodeBlockItemListSyntax {
    let sortableImportIndices = codeBlockItemList.indices.filter { index in
      let item = codeBlockItemList[index]
      return item.item.is(ImportDeclSyntax.self)
        && context.isRuleEnabled(OrderedImports.self, node: Syntax(item))
    }

    guard
      let firstImportIndex = sortableImportIndices.first,
      let lastImportIndex = sortableImportIndices.last
    else {
      return rewriteConditionalImportsIfEnabled(in: codeBlockItemList)
    }

    let firstNonImportIndex = codeBlockItemList[..<lastImportIndex].firstIndex {
      !$0.item.is(ImportDeclSyntax.self)
    }
    let firstAffectedIndex = min(firstImportIndex, firstNonImportIndex ?? firstImportIndex)
    let affectedSlice = codeBlockItemList[firstAffectedIndex...lastImportIndex]

    guard affectedSlice.allSatisfy({ Syntax($0).isInsideSelection(context.selection) }) else {
      return rewriteConditionalImportsIfEnabled(in: codeBlockItemList)
    }

    if codeBlockItemList.allSatisfy({ Syntax($0).isInsideSelection(context.selection) }) {
      return orderImportsInSlice(codeBlockItemList)
    }

    let prefix = Array(codeBlockItemList[..<firstAffectedIndex])
    let target = CodeBlockItemListSyntax(Array(affectedSlice))
    let afterLastImport = codeBlockItemList.index(after: lastImportIndex)
    let suffix = rewriteConditionalImportsIfEnabled(
      in: CodeBlockItemListSyntax(Array(codeBlockItemList[afterLastImport...]))
    )

    var orderedTarget = orderImportsInSlice(target)
    if !prefix.isEmpty, !orderedTarget.isEmpty, !orderedTarget.leadingTrivia.containsNewlines {
      orderedTarget.leadingTrivia = .newlines(1) + orderedTarget.leadingTrivia
    }
    return CodeBlockItemListSyntax(prefix + Array(orderedTarget) + Array(suffix))
  }

  /// Recurses into `#if` conditional compilation blocks to order their imports when
  /// `includeConditionalImports` is enabled, without reordering top-level statements in
  /// `codeBlockItemList`.
  private func rewriteConditionalImportsIfEnabled(
    in codeBlockItemList: CodeBlockItemListSyntax
  ) -> CodeBlockItemListSyntax {
    guard context.configuration.orderedImports.includeConditionalImports else {
      return codeBlockItemList
    }
    var modified = false
    let newItems = codeBlockItemList.map { item -> CodeBlockItemSyntax in
      guard
        context.selection.overlapsOrTouches(item.position..<item.endPosition),
        var ifConfigDecl = item.item.as(IfConfigDeclSyntax.self)
      else {
        return item
      }
      let newClauses = ifConfigDecl.clauses.map { clause -> IfConfigClauseSyntax in
        guard case .statements(let statements) = clause.elements else {
          return clause
        }
        let ordered = orderImports(in: statements)
        guard ordered.detached != statements.detached else {
          return clause
        }
        modified = true
        var newClause = clause
        var newStatements = ordered
        if !newStatements.leadingTrivia.containsNewlines {
          newStatements.leadingTrivia = .newline + newStatements.leadingTrivia
        }
        newClause.elements = .statements(newStatements)
        return newClause
      }
      guard modified else { return item }
      ifConfigDecl.clauses = IfConfigClauseListSyntax(newClauses)
      var newItem = item
      newItem.item = .decl(DeclSyntax(ifConfigDecl))
      return newItem
    }
    return modified ? CodeBlockItemListSyntax(newItems) : codeBlockItemList
  }

  private func orderImportsInSlice(
    _ codeBlockItemList: CodeBlockItemListSyntax
  ) -> CodeBlockItemListSyntax {
    let lines = generateLines(codeBlockItemList: codeBlockItemList, context: context)

    // Stores the formatted and sorted lines that will be used to reconstruct the list of code block
    // items later.
    var formattedLines: [Line] = []

    var regularImports: [Line] = []
    var declImports: [Line] = []
    var implementationOnlyImports: [Line] = []
    var testableImports: [Line] = []

    var codeBlocks: [Line] = []
    var fileHeader: [Line] = []
    var atStartOfFile = true
    var commentBuffer: [Line] = []

    func formatAndAppend(linesSection: ArraySlice<Line>) {
      codeBlocks.append(contentsOf: commentBuffer)

      let redundantImports = importsRedundantWithTestableImports(in: linesSection)

      // Perform linting on the grouping of the imports.
      checkGrouping(linesSection, ignoring: Set(redundantImports.map { ObjectIdentifier($0.redundant) }))

      if let firstLine = fileHeader.first, firstLine.type == .blankLine {
        fileHeader.removeFirst()
      }

      if let lastLine = fileHeader.last, lastLine.type == .blankLine {
        fileHeader.removeLast()
      }

      for (redundantImport, testableImport) in redundantImports {
        // Even if automatically removing this import is impossible, alert the user that it is
        // redundant so they can manually fix it.
        diagnose(.removeDuplicateImport, on: redundantImport.firstToken)

        // It's unsafe to combine trailing comments, so leave both imports if they each have one.
        guard redundantImport.trailingTrivia.isEmpty || testableImport.trailingTrivia.isEmpty else {
          continue
        }

        let shouldGroupImports = context.configuration.orderedImports.shouldGroupImports
        let leadingComments: [Line]
        switch redundantImport.type {
        case .declImport where shouldGroupImports:
          leadingComments = removeImport(redundantImport, from: &declImports)
        case .implementationOnlyImport where shouldGroupImports:
          leadingComments = removeImport(redundantImport, from: &implementationOnlyImports)
        default:
          leadingComments = removeImport(redundantImport, from: &regularImports)
        }

        // Keep the comments of the removed import by moving them to the `@testable` import.
        if shouldGroupImports {
          insertComments(leadingComments, before: testableImport, in: &testableImports)
        } else {
          insertComments(leadingComments, before: testableImport, in: &regularImports)
        }
        if !redundantImport.trailingTrivia.isEmpty {
          testableImport.trailingTrivia = redundantImport.trailingTrivia
        }
      }

      regularImports = formatImports(regularImports)
      declImports = formatImports(declImports)
      implementationOnlyImports = formatImports(implementationOnlyImports)
      testableImports = formatImports(testableImports)
      formatCodeblocks(&codeBlocks)

      let joined = joinLines(
        fileHeader,
        regularImports,
        declImports,
        implementationOnlyImports,
        testableImports,
        codeBlocks
      )
      formattedLines.append(contentsOf: joined)

      regularImports = []
      declImports = []
      implementationOnlyImports = []
      testableImports = []
      codeBlocks = []
      fileHeader = []
      commentBuffer = []
    }

    var lastSliceStartIndex = 0
    for (index, line) in lines.enumerated() {

      if let syntaxNode = line.syntaxNode,
        case .importCodeBlock(_, let sortable) = syntaxNode, !sortable
      {
        formatAndAppend(linesSection: lines[lastSliceStartIndex..<index])
        formattedLines.append(line)
        // Insert a blank line after the unsorted import to show that it's a separate "group" from
        // the sorted imports.
        formattedLines.append(Line())
        lastSliceStartIndex = index + 1  // Add 1 to skip the current line.
        continue
      }

      // Capture any leading comments as the file header. It is assumed to be separated from the
      // rest of the file by a blank line.
      if atStartOfFile {
        switch line.type {
        case .comment:
          if line.description.contains(IgnoreDirective.file.description) {
            // If the file-level ignore directive is included in the comments of the import statements,
            // consider the comments before the file-level ignore directive as part of the fileHeader.
            fileHeader.append(contentsOf: commentBuffer)
            fileHeader.append(line)
            commentBuffer = []
          } else {
            commentBuffer.append(line)
          }
          continue

        case .blankLine:
          fileHeader.append(contentsOf: commentBuffer)
          fileHeader.append(line)
          commentBuffer = []
          continue

        default:
          atStartOfFile = false
        }
      }

      if context.configuration.orderedImports.includeConditionalImports,
        let syntaxNode = line.syntaxNode,
        case .ifConfigCodeBlock(let ifConfigCodeBlock) = syntaxNode
      {
        var ifConfigDecl = ifConfigCodeBlock.item.cast(IfConfigDeclSyntax.self)

        let newClauses = ifConfigDecl.clauses.map { clause in
          guard case .statements(let codeBlockItemList) = clause.elements else {
            return clause
          }
          var newClause = clause
          var newCodeBlockItemList = orderImports(in: codeBlockItemList)
          newCodeBlockItemList.leadingTrivia = .newline + newCodeBlockItemList.leadingTrivia
          newClause.elements = .statements(newCodeBlockItemList)
          return newClause
        }

        ifConfigDecl.clauses = IfConfigClauseListSyntax(newClauses)
        line.syntaxNode = .ifConfigCodeBlock(CodeBlockItemSyntax(item: .decl(DeclSyntax(ifConfigDecl))))
      }

      if context.configuration.orderedImports.shouldGroupImports {
        // Separate lines into different categories along with any associated comments.
        switch line.type {
        case .regularImport:
          regularImports.append(contentsOf: commentBuffer)
          regularImports.append(line)
          commentBuffer = []

        case .implementationOnlyImport:
          implementationOnlyImports.append(contentsOf: commentBuffer)
          implementationOnlyImports.append(line)
          commentBuffer = []

        case .testableImport:
          testableImports.append(contentsOf: commentBuffer)
          testableImports.append(line)
          commentBuffer = []

        case .declImport:
          declImports.append(contentsOf: commentBuffer)
          declImports.append(line)
          commentBuffer = []

        case .codeBlock, .blankLine:
          codeBlocks.append(contentsOf: commentBuffer)
          codeBlocks.append(line)
          commentBuffer = []

        case .comment:
          commentBuffer.append(line)
        }
      } else {
        switch line.type {
        case .regularImport, .implementationOnlyImport, .testableImport, .declImport:
          regularImports.append(contentsOf: commentBuffer)
          regularImports.append(line)
          commentBuffer = []
        case .codeBlock, .blankLine:
          codeBlocks.append(contentsOf: commentBuffer)
          codeBlocks.append(line)
          commentBuffer = []

        case .comment:
          commentBuffer.append(line)
        }
      }
    }

    if lastSliceStartIndex < lines.endIndex {
      formatAndAppend(linesSection: lines[lastSliceStartIndex..<lines.endIndex])
    }

    diagnoseBlankLineChanges(from: lines, to: formattedLines)

    return CodeBlockItemListSyntax(convertToCodeBlockItems(lines: formattedLines))
  }

  /// Raise lint errors for blank lines that are added or removed between lines that otherwise keep
  /// their relative order.
  ///
  /// Grouping and sorting imports normalizes the blank lines around them: imports in the same group
  /// are joined without blank lines, and groups are separated by exactly one blank line; so is the
  /// code following the imports. The pretty printer only preserves or removes blank lines in
  /// whitespace-only mode, so these changes must be diagnosed here.
  private func diagnoseBlankLineChanges(from originalLines: [Line], to formattedLines: [Line]) {
    let original = nonBlankLinesWithPrecedingBlankLineCounts(originalLines)
    let formatted = nonBlankLinesWithPrecedingBlankLineCounts(formattedLines)

    // If lines were reordered or removed, that has already been diagnosed (e.g., as unsorted,
    // misplaced, or duplicate imports) and the blank lines between them are no longer comparable.
    guard original.count == formatted.count, zip(original, formatted).allSatisfy({ $0.line === $1.line }) else {
      return
    }

    // Blank lines beyond the configured maximum are already diagnosed by the pretty printer, so only
    // report the differences that remain after clamping to that maximum. The blank lines before the
    // first line are skipped as well, since they are handled by the pretty printer or belong to the
    // line preceding this code block item list (e.g., an `#if` directive).
    let maximumBlankLines = context.configuration.maximumBlankLines
    for index in original.indices.dropFirst() {
      let originalCount = min(original[index].blankLinesBefore, maximumBlankLines)
      let formattedCount = min(formatted[index].blankLinesBefore, maximumBlankLines)
      guard originalCount != formattedCount, let anchor = original[index].line.findingAnchor else {
        continue
      }

      // Comments are attached to the line that follows them, so use that line to describe the finding.
      let isBeforeImport = original[index...].first(where: { $0.line.type != .comment })?.line.type.isImport ?? false
      let isAfterImport = original[..<index].contains { $0.line.type.isImport }
      let message: Finding.Message =
        switch (formattedCount > originalCount, isBeforeImport) {
        case (true, true): isAfterImport ? .separateImportGroups : .separateFileHeader
        case (true, false): .separateImportsFromCode
        case (false, true): .removeBlankLinesBetweenImports
        case (false, false): .removeExtraBlankLinesBetweenImportsAndCode
        }
      diagnose(message, on: anchor.node, anchor: anchor.anchor)
    }
  }

  /// Raise lint errors if the different import types appear in the wrong order, and if import
  /// statements do not appear at the top of the file.
  /// Imports in `ignoredLines` are skipped because they are going to be removed.
  private func checkGrouping<C: Collection>(
    _ lines: C,
    ignoring ignoredLines: Set<ObjectIdentifier>
  ) where C.Element == Line {
    var declGroup = false
    var implementationOnlyGroup = false
    var testableGroup = false
    var codeGroup = false

    for line in lines where !ignoredLines.contains(ObjectIdentifier(line)) {
      let lineType = line.type

      switch lineType {
      case .declImport:
        declGroup = true
      case .implementationOnlyImport:
        implementationOnlyGroup = true
      case .testableImport:
        testableGroup = true
      case .codeBlock:
        codeGroup = true
      default: ()
      }

      if codeGroup {
        switch lineType {
        case .regularImport, .declImport, .implementationOnlyImport, .testableImport:
          diagnose(.placeAtTopOfFile, on: line.firstToken)
        default: ()
        }
      }

      guard context.configuration.orderedImports.shouldGroupImports else {
        continue
      }

      if testableGroup {
        switch lineType {
        case .regularImport, .declImport, .implementationOnlyImport:
          diagnose(
            .groupImports(before: lineType, after: LineType.testableImport),
            on: line.firstToken
          )
        default: ()
        }
      }

      if implementationOnlyGroup {
        switch lineType {
        case .regularImport, .declImport:
          diagnose(
            .groupImports(before: lineType, after: LineType.implementationOnlyImport),
            on: line.firstToken
          )
        default: ()
        }
      }

      if declGroup {
        switch lineType {
        case .regularImport:
          diagnose(
            .groupImports(before: lineType, after: LineType.declImport),
            on: line.firstToken
          )
        default: ()
        }
      }
    }
  }

  /// Sort the list of import lines lexicographically by the import path name. Any comments above an
  /// import lines should be associated with it, and move with the line during sorting. We also emit
  /// a linter error if an import line is discovered to be out of order.
  private func formatImports(_ imports: [Line]) -> [Line] {
    var linesWithLeadingComments: [(import: Line, comments: [Line])] = []
    var visitedImports: [String: Int] = [:]
    var commentBuffer: [Line] = []
    var previousImport: Line? = nil
    var diagnosed = false

    for line in imports {
      switch line.type {
      case .regularImport, .declImport, .implementationOnlyImport, .testableImport:
        let fullyQualifiedImport = line.fullyQualifiedImport
        // Check for duplicate imports and potentially remove them.
        if let previousMatchingImportIndex = visitedImports[fullyQualifiedImport] {
          // Even if automatically removing this import is impossible, alert the user that this is a
          // duplicate so they can manually fix it.
          diagnose(.removeDuplicateImport, on: line.firstToken)
          var duplicateLine = linesWithLeadingComments[previousMatchingImportIndex]

          // We can combine multiple leading comments, but it's unsafe to combine trailing comments.
          // Any extra comments must go on a new line, and would be grouped with the next import.
          guard !duplicateLine.import.trailingTrivia.isEmpty && !line.trailingTrivia.isEmpty else {
            duplicateLine.comments.append(contentsOf: commentBuffer)
            commentBuffer = []
            // Keep the Line that has the trailing comment, if there is one.
            if !line.trailingTrivia.isEmpty {
              duplicateLine.import = line
            }
            linesWithLeadingComments[previousMatchingImportIndex] = duplicateLine
            continue
          }
          // Otherwise, both lines have trailing trivia so it's not safe to automatically merge
          // them. Leave this duplicate import.
        }
        if let previousImport = previousImport,
          let currentName = line.parsedImportPath,
          let previousName = previousImport.parsedImportPath,
          currentName < previousName && !diagnosed
            // Only warn to sort imports that shouldn't be removed.
            && visitedImports[fullyQualifiedImport] == nil
        {
          diagnose(.sortImports, on: line.firstToken)
          diagnosed = true  // Only emit one of these errors to avoid alert fatigue.
        }

        // Pack the import line and its associated comments into a tuple.
        linesWithLeadingComments.append((line, commentBuffer))
        commentBuffer = []
        previousImport = line
        visitedImports[fullyQualifiedImport] = linesWithLeadingComments.endIndex - 1
      case .comment:
        commentBuffer.append(line)
      default: ()
      }
    }

    linesWithLeadingComments.sort {
      guard let lhs = $0.0.parsedImportPath, let rhs = $1.0.parsedImportPath else { return false }
      return lhs < rhs
    }

    // Unpack the tuples back into a list of Lines.
    var output: [Line] = []
    for lineTuple in linesWithLeadingComments {
      for comment in lineTuple.1 {
        output.append(comment)
      }
      output.append(lineTuple.0)
    }
    return output
  }
}

/// Returns the imports in `lines` that are made redundant by a `@testable` import in `lines`, paired
/// with that `@testable` import, in source order.
///
/// An import is redundant if it differs from a `@testable` import only by that `@testable` attribute,
/// because the `@testable` import already provides everything it does. Imports that differ in any
/// other way (e.g. other attributes, access level modifiers, or import kinds) are not redundant.
private func importsRedundantWithTestableImports<C: Collection>(
  in lines: C
) -> [(redundant: Line, testable: Line)] where C.Element == Line {
  var testableImportsByKey: [String: Line] = [:]
  for line in lines where line.type == .testableImport {
    if let key = line.fullyQualifiedImportWithoutTestableAttribute, testableImportsByKey[key] == nil {
      testableImportsByKey[key] = line
    }
  }
  guard !testableImportsByKey.isEmpty else { return [] }

  var result: [(redundant: Line, testable: Line)] = []
  for line in lines {
    switch line.type {
    case .regularImport, .declImport, .implementationOnlyImport:
      if let testableImport = testableImportsByKey[line.fullyQualifiedImport] {
        result.append((line, testableImport))
      }
    default: ()
    }
  }
  return result
}

/// Removes `line` and the comment lines directly above it from `lines`, and returns those comments.
private func removeImport(_ line: Line, from lines: inout [Line]) -> [Line] {
  guard let index = lines.firstIndex(where: { $0 === line }) else { return [] }
  var start = index
  while start > lines.startIndex && lines[start - 1].type == .comment {
    start -= 1
  }
  let comments = Array(lines[start..<index])
  lines.removeSubrange(start...index)
  return comments
}

/// Inserts `comments` directly above `line` in `lines`, after any comments already associated with it.
private func insertComments(_ comments: [Line], before line: Line, in lines: inout [Line]) {
  guard !comments.isEmpty, let index = lines.firstIndex(where: { $0 === line }) else { return }
  lines.insert(contentsOf: comments, at: index)
}

/// Returns the lines that aren't blank, each paired with the number of blank lines preceding it.
private func nonBlankLinesWithPrecedingBlankLineCounts(_ lines: [Line]) -> [(line: Line, blankLinesBefore: Int)] {
  var result: [(line: Line, blankLinesBefore: Int)] = []
  var blankLineCount = 0
  for line in lines {
    if line.type == .blankLine {
      blankLineCount += 1
    } else {
      result.append((line, blankLineCount))
      blankLineCount = 0
    }
  }
  return result
}

/// Remove any leading blank lines from the main code.
private func formatCodeblocks(_ codeblocks: inout [Line]) {
  if let contentIndex = codeblocks.firstIndex(where: { !$0.isBlankLine }) {
    codeblocks.removeSubrange(0..<contentIndex)
  }
}

/// Join the lists of Line objects into a single list of Lines with a blank line separating them.
private func joinLines(_ inputLineLists: [Line]...) -> [Line] {
  var lineLists = inputLineLists
  lineLists.removeAll { $0.isEmpty }
  guard lineLists.count > 0 else { return [] }
  var output: [Line] = lineLists.first ?? []
  for i in 1..<lineLists.count {
    let list = lineLists[i]
    if list.isEmpty { continue }
    output.append(Line())
    output += list
  }
  return output
}

/// Returns the number of newlines at the very start of the statement list's
/// leading trivia, or zero if it does not start with one.
private func leadingNewlineCount(of statements: CodeBlockItemListSyntax) -> Int {
  if case .newlines(let count)? = statements.leadingTrivia.pieces.first {
    return count
  }
  return 0
}

/// This function transforms the statements in a CodeBlockItemListSyntax object into a list of Line
/// objects. Blank lines and standalone comments are represented by their own Line object. Code with
/// a trailing comment are represented together in the same Line.
private func generateLines(
  codeBlockItemList: CodeBlockItemListSyntax,
  context: Context
) -> [Line] {
  var lines: [Line] = []
  var currentLine = Line()

  func appendNewLine() {
    lines.append(currentLine)
    currentLine = Line()
  }

  for block in codeBlockItemList {
    for (index, piece) in block.leadingTrivia.enumerated() {
      switch piece {
      // Create new Line objects when we encounter newlines.
      case .newlines(let N):
        for _ in 0..<N {
          appendNewLine()
        }
      default:
        currentLine.leadingTrivia.append(piece)  // This will be a standalone comment.
        if currentLine.findingAnchor == nil, piece.isComment {
          currentLine.findingAnchor = (Syntax(block), .leadingTrivia(index))
        }
      }
    }

    if currentLine.findingAnchor == nil {
      currentLine.findingAnchor = (Syntax(block), .start)
    }

    if block.item.is(ImportDeclSyntax.self) {
      // Always create a new `Line` for each import statement, so they can be reordered.
      if currentLine.syntaxNode != nil {
        appendNewLine()
      }
      let sortable = context.isRuleEnabled(OrderedImports.self, node: Syntax(block))
      var blockWithoutTrailingTrivia = block
      blockWithoutTrailingTrivia.trailingTrivia = []
      currentLine.syntaxNode = .importCodeBlock(blockWithoutTrailingTrivia, sortable: sortable)
    } else if block.item.is(IfConfigDeclSyntax.self) {
      if currentLine.syntaxNode != nil {
        appendNewLine()
      }
      currentLine.syntaxNode = .ifConfigCodeBlock(block)
    } else {
      if let syntaxNode = currentLine.syntaxNode {
        // Multiple code blocks can be merged, as long as there isn't an import statement.
        switch syntaxNode {
        case .importCodeBlock, .ifConfigCodeBlock:
          appendNewLine()
          currentLine.syntaxNode = .nonImportCodeBlocks([block])
        case .nonImportCodeBlocks(let existingCodeBlocks):
          currentLine.syntaxNode = .nonImportCodeBlocks(existingCodeBlocks + [block])
        }
      } else {
        currentLine.syntaxNode = .nonImportCodeBlocks([block])
      }
    }

    for piece in block.trailingTrivia {
      currentLine.trailingTrivia.append(piece)  // This will be a trailing line comment.
    }
  }

  lines.append(currentLine)
  return lines
}

/// This function transforms a list of Line objects into a list of CodeBlockItemSyntax objects,
/// replacing the trivia appropriately to ensure comments appear in the right location.
private func convertToCodeBlockItems(lines: [Line]) -> [CodeBlockItemSyntax] {
  var output: [CodeBlockItemSyntax] = []
  var pendingLeadingTrivia: [TriviaPiece] = []

  for line in lines {
    pendingLeadingTrivia += line.leadingTrivia

    func append(codeBlockItem: CodeBlockItemSyntax) {
      var codeBlockItem = codeBlockItem
      codeBlockItem.leadingTrivia = Trivia(pieces: pendingLeadingTrivia)
      codeBlockItem.trailingTrivia = Trivia(pieces: line.trailingTrivia)
      output.append(codeBlockItem)

      pendingLeadingTrivia = []
    }

    if let syntaxNode = line.syntaxNode {
      switch syntaxNode {
      case .importCodeBlock(let codeBlock, _):
        append(codeBlockItem: codeBlock)
      case .ifConfigCodeBlock(let ifConfigCodeBlock):
        append(codeBlockItem: ifConfigCodeBlock)
      case .nonImportCodeBlocks(let codeBlocks):
        codeBlocks.forEach(append(codeBlockItem:))
      }
    }

    // Merge multiple newlines together into a single trivia piece by updating its count.
    if let lastPiece = pendingLeadingTrivia.last, case .newlines(let count) = lastPiece {
      pendingLeadingTrivia[pendingLeadingTrivia.endIndex - 1] = .newlines(count + 1)
    } else {
      pendingLeadingTrivia.append(.newlines(1))
    }
  }

  // If trivia accumulated past the last syntax node (e.g. a trailing comment
  // that import reordering left behind), attach it to the last code block
  // item's trailing trivia so it is preserved in the output instead of being
  // silently dropped. The loop above accumulates an artificial newline after
  // every iteration to separate the current line from the next one — those
  // trailing newlines are meaningless when there is no following line and are
  // stripped before the attachment.
  while let last = pendingLeadingTrivia.last, case .newlines = last {
    pendingLeadingTrivia.removeLast()
  }
  if Trivia(pieces: pendingLeadingTrivia).hasAnyComments, !output.isEmpty {
    let lastIndex = output.index(before: output.endIndex)
    var lastItem = output[lastIndex]
    lastItem.trailingTrivia = Trivia(pieces: lastItem.trailingTrivia.pieces + pendingLeadingTrivia)
    output[lastIndex] = lastItem
  }

  return output
}

public enum LineType: CustomStringConvertible {
  case regularImport
  case declImport
  case implementationOnlyImport
  case testableImport
  case codeBlock
  case comment
  case blankLine

  public var description: String {
    switch self {
    case .regularImport:
      return "regular"
    case .declImport:
      return "declaration"
    case .implementationOnlyImport:
      return "implementationOnly"
    case .testableImport:
      return "testable"
    case .codeBlock:
      return "code"
    case .comment:
      return "comment"
    case .blankLine:
      return "blank line"
    }
  }
}

/// A Line more or less represents a literal printed line in a source file. A line can be a
/// comment, code, code with a trailing comment, or a blank line. For import statements, a Line will
/// represent a single printed line. Other types of code (e.g. structs and classes) will span
/// multiple literal lines, but can still be represented by a single Line object. This is desireable
/// since we aren't interested in rearranging those types of structures in this rule.
private class Line {
  /// Storage for the different types of AST nodes that can be held by a `Line`.
  enum SyntaxNode {
    /// A collection of code block items that aren't imports. These types of code blocks aren't
    /// reordered and there may be multiple per printed line.
    case nonImportCodeBlocks([CodeBlockItemSyntax])
    /// A single code block item whose content must be an import decl.
    case importCodeBlock(CodeBlockItemSyntax, sortable: Bool)
    /// A single code block item whose content must be an if config decl.
    /// This is used to sort conditional imports.
    case ifConfigCodeBlock(CodeBlockItemSyntax)
  }

  /// Stores line comments. `syntaxNode` need not be defined, since a comment can exist by itself on
  /// a line.
  var leadingTrivia: [TriviaPiece] = []

  /// Stores trailing line comments that follow normal code. `syntaxNode` should be defined.
  var trailingTrivia: [TriviaPiece] = []

  /// Stores one or more CodeBlockItemSyntax objects from the AST.
  var syntaxNode: SyntaxNode?

  /// The location in the original source where findings about this line are reported: its first
  /// comment for a standalone comment line, or its first code block item otherwise.
  var findingAnchor: (node: Syntax, anchor: FindingAnchor)?

  /// A Line object can represent a blank line if all of its fields are empty.
  var isBlankLine: Bool {
    return leadingTrivia.isEmpty && trailingTrivia.isEmpty && syntaxNode == nil
  }

  var type: LineType {
    if let syntaxNode = syntaxNode {
      switch syntaxNode {
      case .nonImportCodeBlocks, .ifConfigCodeBlock:
        return .codeBlock
      case .importCodeBlock(let importCodeBlock, _):
        guard let importDecl = importCodeBlock.item.as(ImportDeclSyntax.self) else {
          // Invalid `importCodeBlock` - fallback to treating it as a generic code block.
          return .codeBlock
        }
        return importType(of: importDecl)
      }
    }

    if leadingTrivia.contains(where: {
      switch $0 {
      case .lineComment, .blockComment, .docLineComment, .docBlockComment:
        return true
      default:
        return false
      }
    }) {
      return .comment
    }

    // There may be some whitespace in the leading trivia, but consider the line to be blank.
    return .blankLine
  }

  /// Returns a fully qualified description of this line's import if it's an import statement,
  /// including any attributes, modifiers, the import kind, and the import path. When this line
  /// isn't an import statement, returns an empty string.
  var fullyQualifiedImport: String {
    guard let syntaxNode = syntaxNode, case .importCodeBlock(let importCodeBlock, _) = syntaxNode,
      let importDecl = importCodeBlock.item.as(ImportDeclSyntax.self)
    else {
      return ""
    }
    // Using the description is a reliable way to include all content from the import, but
    // description includes all leading and trailing trivia. It would be unusual to have any
    // non-whitespace trivia on the components of the import. Trim off the leading trivia, where
    // comments could be, and trim whitespace that might be after the import.
    var declForDescription = importDecl
    declForDescription.leadingTrivia = []
    return declForDescription.description.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Returns `fullyQualifiedImport` with the `@testable` attribute removed if this line is a
  /// `@testable` import statement. Otherwise, returns nil.
  var fullyQualifiedImportWithoutTestableAttribute: String? {
    guard let syntaxNode = syntaxNode, case .importCodeBlock(let importCodeBlock, _) = syntaxNode,
      var importDecl = importCodeBlock.item.as(ImportDeclSyntax.self)
    else {
      return nil
    }
    guard
      let testableIndex = importDecl.attributes.firstIndex(where: { element in
        element.as(AttributeSyntax.self)?.attributeName.as(IdentifierTypeSyntax.self)?.name.text == "testable"
      })
    else {
      return nil
    }
    importDecl.attributes.remove(at: testableIndex)
    importDecl.leadingTrivia = []
    return importDecl.description.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Returns the path that is imported by this line's import statement if it's an import statement.
  /// When this line isn't an import statement, returns nil.
  var parsedImportPath: ParsedImportPath? {
    guard let syntaxNode = syntaxNode, case .importCodeBlock(let importCodeBlock, _) = syntaxNode,
      let importDecl = importCodeBlock.item.as(ImportDeclSyntax.self)
    else {
      return nil
    }
    return ParsedImportPath(importDecl.path)
  }

  /// Returns the first `TokenSyntax` in the code block(s) from this Line, or nil when this Line
  /// doesn't represent any code blocks (e.g. a comment or blank line).
  var firstToken: TokenSyntax? {
    guard let syntaxNode = syntaxNode else { return nil }
    switch syntaxNode {
    case .importCodeBlock(let codeBlock, _):
      return codeBlock.firstToken(viewMode: .sourceAccurate)
    case .nonImportCodeBlocks(let codeBlocks):
      return codeBlocks.first?.firstToken(viewMode: .sourceAccurate)
    case .ifConfigCodeBlock(let codeBlock):
      return codeBlock.firstToken(viewMode: .sourceAccurate)
    }
  }

  /// Returns a `LineType` the represents the type of import from the given import decl.
  private func importType(of importDecl: ImportDeclSyntax) -> LineType {

    let importIdentifierTypes = importDecl.attributes.compactMap { $0.as(AttributeSyntax.self)?.attributeName }
    let importAttributeNames = importIdentifierTypes.compactMap { $0.as(IdentifierTypeSyntax.self)?.name.text }

    if importAttributeNames.contains("testable") {
      return .testableImport
    }
    if importAttributeNames.contains("_implementationOnly") {
      return .implementationOnlyImport
    }
    if importDecl.importKindSpecifier != nil {
      return .declImport
    }
    return .regularImport
  }
}

extension Line: CustomStringConvertible {
  var description: String {
    var description = ""
    if !leadingTrivia.isEmpty {
      var newlinesCount = 0
      for piece in leadingTrivia {
        switch piece {
        case .newlines(let count):
          newlinesCount += count
        default:
          if newlinesCount > 0 {
            description += "\(newlinesCount) newlines "
            newlinesCount = 0
          }
          description += "\(piece) "
        }
      }
      if newlinesCount > 0 {
        description += "\(newlinesCount) newlines "
      }
    }

    if let syntaxNode = syntaxNode {
      switch syntaxNode {
      case .nonImportCodeBlocks(let codeBlocks):
        description += "\(codeBlocks.count) code blocks "
      case .importCodeBlock(_, let sortable):
        if let parsedImportPath {
          description += "\(sortable ? "sorted" : "unsorted") import \(parsedImportPath) "
        }
      case .ifConfigCodeBlock:
        description += "if config code block "
      }
    }

    if !trailingTrivia.isEmpty {
      // Trailing trivia should just be comments, so just print each piece.
      for piece in trailingTrivia {
        description += "\(piece) "
      }
    }

    return description.trimmingCharacters(in: .whitespaces)
  }
}

/// A parsed representation of an import path that allows for sorting.
///
/// This type preserves the original spelling of the import but normalizes the
/// components by removing backticks. This ensures that we don't treat
/// `import Foo` differently from `` import `Foo` `` with regard to sort order.
private struct ParsedImportPath: Comparable, CustomStringConvertible {
  let originalText: String
  let components: [Substring]

  init(_ path: ImportPathComponentListSyntax) {
    self.originalText = path.description.trimmingCharacters(in: .whitespacesAndNewlines)
    self.components = path.map { component in
      var text = component.name.text[...]
      if text.hasPrefix("`") && text.hasSuffix("`") && text.count > 2 {
        text = text.dropFirst().dropLast()
      }
      return text
    }
  }

  static func < (lhs: ParsedImportPath, rhs: ParsedImportPath) -> Bool {
    return lhs.components.lexicographicallyPrecedes(rhs.components)
  }

  static func == (lhs: ParsedImportPath, rhs: ParsedImportPath) -> Bool {
    return lhs.components == rhs.components
  }

  var description: String {
    return originalText
  }
}

extension Finding.Message {
  fileprivate static let placeAtTopOfFile: Finding.Message = "place imports at the top of the file"

  fileprivate static func groupImports(before: LineType, after: LineType) -> Finding.Message {
    "place \(before) imports before \(after) imports"
  }

  fileprivate static let removeDuplicateImport: Finding.Message = "remove this duplicate import"

  fileprivate static let sortImports: Finding.Message = "sort import statements lexicographically"

  fileprivate static let separateFileHeader: Finding.Message =
    "separate the file header from the imports with a blank line"

  fileprivate static let separateImportGroups: Finding.Message =
    "separate import groups with a blank line"

  fileprivate static let separateImportsFromCode: Finding.Message =
    "separate imports from code with a blank line"

  fileprivate static let removeBlankLinesBetweenImports: Finding.Message =
    "remove blank lines between imports"

  fileprivate static let removeExtraBlankLinesBetweenImportsAndCode: Finding.Message =
    "remove extra blank lines between imports and code"
}

extension LineType {
  /// Whether the line is an import statement of any kind.
  fileprivate var isImport: Bool {
    switch self {
    case .regularImport, .declImport, .implementationOnlyImport, .testableImport:
      true
    case .codeBlock, .comment, .blankLine:
      false
    }
  }
}
