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

final class OrderedImportsTests: LintOrFormatRuleTestCase {
  func testInvalidImportsOrder() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Foundation
        // Starts Imports
        1️⃣import Core


        // Comment with new lines
        import UIKit

        @testable import SwiftFormat
        🔟import enum Darwin.D.isatty
        // Starts Test
        3️⃣@testable import MyModuleUnderTest
        // Starts Ind
        2️⃣8️⃣import func Darwin.C.isatty

        // Starts ImplementationOnly
        9️⃣@_implementationOnly import InternalModule

        let a = 3
        4️⃣5️⃣6️⃣7️⃣import SwiftSyntax
        """,
      expected: """
        // Starts Imports
        import Core
        import Foundation
        import SwiftSyntax
        // Comment with new lines
        import UIKit

        // Starts Ind
        import func Darwin.C.isatty
        import enum Darwin.D.isatty

        // Starts ImplementationOnly
        @_implementationOnly import InternalModule

        // Starts Test
        @testable import MyModuleUnderTest
        @testable import SwiftFormat

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "place declaration imports before testable imports"),
        FindingSpec("3️⃣", message: "sort import statements lexicographically"),
        FindingSpec("4️⃣", message: "place imports at the top of the file"),
        FindingSpec("5️⃣", message: "place regular imports before testable imports"),
        FindingSpec("6️⃣", message: "place regular imports before implementationOnly imports"),
        FindingSpec("7️⃣", message: "place regular imports before declaration imports"),
        FindingSpec("8️⃣", message: "sort import statements lexicographically"),
        FindingSpec("9️⃣", message: "place implementationOnly imports before testable imports"),
        FindingSpec("🔟", message: "place declaration imports before testable imports"),
      ]
    )
  }

  func testImportsOrderWithoutModuleType() {
    assertFormatting(
      OrderedImports.self,
      input: """
        @testable import SwiftFormat
        1️⃣import func Darwin.D.isatty
        4️⃣@testable import MyModuleUnderTest
        2️⃣3️⃣import func Darwin.C.isatty

        let a = 3
        """,
      expected: """
        import func Darwin.C.isatty
        import func Darwin.D.isatty

        @testable import MyModuleUnderTest
        @testable import SwiftFormat

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "place declaration imports before testable imports"),
        FindingSpec("2️⃣", message: "place declaration imports before testable imports"),
        FindingSpec("3️⃣", message: "sort import statements lexicographically"),
        FindingSpec("4️⃣", message: "sort import statements lexicographically"),
      ]
    )
  }

  func testImportsWithAttributes() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Foundation
        1️⃣@preconcurrency import AVFoundation

        @preconcurrency @_implementationOnly import InternalModuleC

        2️⃣@_implementationOnly import InternalModuleA

        3️⃣import Core

        @testable @preconcurrency import TestServiceB
        4️⃣@preconcurrency @testable import TestServiceA

        5️⃣@_implementationOnly @preconcurrency import InternalModuleB

        let a = 3
        """,
      expected: """
        @preconcurrency import AVFoundation
        import Core
        import Foundation

        @_implementationOnly import InternalModuleA
        @_implementationOnly @preconcurrency import InternalModuleB
        @preconcurrency @_implementationOnly import InternalModuleC

        @preconcurrency @testable import TestServiceA
        @testable @preconcurrency import TestServiceB

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "sort import statements lexicographically"),
        FindingSpec("3️⃣", message: "place regular imports before implementationOnly imports"),
        FindingSpec("4️⃣", message: "sort import statements lexicographically"),
        FindingSpec("5️⃣", message: "place implementationOnly imports before testable imports"),
      ]
    )
  }

  func testImportsOrderWithDocComment() {
    assertFormatting(
      OrderedImports.self,
      input: """
        /// Test imports with comments.
        ///
        /// Comments at the top of the file
        /// should be preserved.

        // Line comment for import
        // Foundation.
        import Foundation
        // Line comment for Core
        1️⃣import Core
        import UIKit

        let a = 3
        """,
      expected: """
        /// Test imports with comments.
        ///
        /// Comments at the top of the file
        /// should be preserved.

        // Line comment for Core
        import Core
        // Line comment for import
        // Foundation.
        import Foundation
        import UIKit

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testValidOrderedImport() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import CoreLocation
        import MyThirdPartyModule
        import SpriteKit
        import UIKit

        import func Darwin.C.isatty

        @_implementationOnly import InternalModuleA
        @preconcurrency @_implementationOnly import InternalModuleB

        @testable import MyModuleUnderTest
        """,
      expected: """
        import CoreLocation
        import MyThirdPartyModule
        import SpriteKit
        import UIKit

        import func Darwin.C.isatty

        @_implementationOnly import InternalModuleA
        @preconcurrency @_implementationOnly import InternalModuleB

        @testable import MyModuleUnderTest
        """,
      findings: []
    )
  }

  func testSeparatedFileHeader() {
    assertFormatting(
      OrderedImports.self,
      input: """
        // This is part of the file header.

        // So is this.

        // Top comment
        import Bimport
        1️⃣import Aimport

        struct MyStruct {
          // do stuff
        }

        2️⃣import HoistMe
        """,
      expected: """
        // This is part of the file header.

        // So is this.

        import Aimport
        // Top comment
        import Bimport
        import HoistMe

        struct MyStruct {
          // do stuff
        }
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "place imports at the top of the file"),
      ]
    )
  }

  func testShebangWithFileHeaderAndImport() {
    // The newline that ends a shebang line is leading trivia on the first
    // statement; reordering must not pull the file header up onto the shebang.
    assertFormatting(
      OrderedImports.self,
      input: """
        #!/usr/bin/swift
        //
        // some file comment

        import Foundation

        someCode()
        """,
      expected: """
        #!/usr/bin/swift
        //
        // some file comment

        import Foundation

        someCode()
        """
    )
  }

  func testShebangWithReorderedImports() {
    assertFormatting(
      OrderedImports.self,
      input: """
        #!/usr/bin/swift
        // File header.

        import Zebra
        1️⃣import Apple

        someCode()
        """,
      expected: """
        #!/usr/bin/swift
        // File header.

        import Apple
        import Zebra

        someCode()
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testNonHeaderComment() {
    let input =
      """
      // Top comment
      import Bimport
      1️⃣import Aimport

      let A = 123
      """

    let expected =
      """
      import Aimport
      // Top comment
      import Bimport

      let A = 123
      """

    assertFormatting(
      OrderedImports.self,
      input: input,
      expected: expected,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testCommentBetweenImportGroupsIsPreserved() {
    // A free-standing comment, separated from the surrounding imports by
    // blank lines, was previously dropped entirely when the rule ran the
    // import group through its line/trivia normalisation. See
    // https://github.com/swiftlang/swift-format/issues/1080.
    assertFormatting(
      OrderedImports.self,
      input: """
        import A

        // Comment

        import B
        """,
      expected: """
        import A
        import B

        // Comment
        """,
      findings: []
    )
  }

  func testMultipleCodeBlocksPerLine() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import A;import Z;1️⃣import D;import C;
        foo();bar();baz();quxxe();
        """,
      expected: """
        import A;
        import C;
        import D;
        import Z;

        foo();bar();baz();quxxe();
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testMultipleCodeBlocksWithImportsPerLine() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import A;import Z;1️⃣import D;import C;foo();bar();baz();quxxe();
        """,
      expected: """
        import A;
        import C;
        import D;
        import Z;

        foo();bar();baz();quxxe();
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testDisableOrderedImports() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import C
        1️⃣import B
        // swift-format-ignore: OrderedImports
        import A
        let a = 123
        2️⃣import func Darwin.C.isatty

        // swift-format-ignore
        import a
        """,
      expected: """
        import B
        import C

        // swift-format-ignore: OrderedImports
        import A

        import func Darwin.C.isatty

        let a = 123

        // swift-format-ignore
        import a
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "place imports at the top of the file"),
      ]
    )
  }

  func testDisableOrderedImportsMovingComments() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import C  // Trailing comment about C
        1️⃣import B
        // Comment about ignored A
        // swift-format-ignore: OrderedImports
        import A  // trailing comment about ignored A
        // Comment about Z
        import Z
        2️⃣import D
        // swift-format-ignore
        // Comment about testable testA
        @testable import testA
        @testable import testZ  // trailing comment about testZ
        3️⃣@testable import testC
        // swift-format-ignore
        @_implementationOnly import testB
        // Comment about Bar
        import enum Bar

        let a = 2
        """,
      expected: """
        import B
        import C  // Trailing comment about C

        // Comment about ignored A
        // swift-format-ignore: OrderedImports
        import A  // trailing comment about ignored A

        import D
        // Comment about Z
        import Z

        // swift-format-ignore
        // Comment about testable testA
        @testable import testA

        @testable import testC
        @testable import testZ  // trailing comment about testZ

        // swift-format-ignore
        @_implementationOnly import testB

        // Comment about Bar
        import enum Bar

        let a = 2
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "sort import statements lexicographically"),
        FindingSpec("3️⃣", message: "sort import statements lexicographically"),
      ]
    )
  }

  func testEmptyFile() {
    assertFormatting(
      OrderedImports.self,
      input: "",
      expected: "",
      findings: []
    )

    assertFormatting(
      OrderedImports.self,
      input: "// test",
      expected: "// test",
      findings: []
    )
  }

  func testImportsContainingNewlines() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import
          zeta
        1️⃣import Zeta
        import
          Alpha
        import Beta
        """,
      expected: """
        import
          Alpha
        import Beta
        import Zeta
        import
          zeta
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testRemovesDuplicateImports() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import CoreLocation
        import UIKit
        1️⃣import CoreLocation
        import ZeeFramework
        bar()
        """,
      expected: """
        import CoreLocation
        import UIKit
        import ZeeFramework

        bar()
        """,
      findings: [
        FindingSpec("1️⃣", message: "remove this duplicate import")
      ]
    )
  }

  func testDuplicateCommentedImports() {
    // Verify that we diagnose redundant imports if they have comments, but don't remove them.
    assertFormatting(
      OrderedImports.self,
      input: """
        import AppKit
        // CoreLocation is necessary to get location stuff.
        import CoreLocation  // This import must stay.
        // UIKit does UI Stuff?
        import UIKit
        // This is the second CoreLocation import.
        1️⃣import CoreLocation  // The 2nd CL import has a comment here too.
        // Comment about ZeeFramework.
        import ZeeFramework
        import foo
        // Second comment about ZeeFramework.
        2️⃣import ZeeFramework  // This one has a trailing comment too.
        foo()
        """,
      expected: """
        import AppKit
        // CoreLocation is necessary to get location stuff.
        import CoreLocation  // This import must stay.
        // This is the second CoreLocation import.
        import CoreLocation  // The 2nd CL import has a comment here too.
        // UIKit does UI Stuff?
        import UIKit
        // Comment about ZeeFramework.
        // Second comment about ZeeFramework.
        import ZeeFramework  // This one has a trailing comment too.
        import foo

        foo()
        """,
      findings: [
        // Even though this import is technically also not sorted, that won't matter if the import
        // is removed so there should only be a warning to remove it.
        FindingSpec("1️⃣", message: "remove this duplicate import"),
        FindingSpec("2️⃣", message: "remove this duplicate import"),
      ]
    )
  }

  func testDuplicateIgnoredImports() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import AppKit
        1️⃣// swift-format-ignore
        import CoreLocation
        2️⃣// Second CoreLocation import here.
        import CoreLocation
        // Comment about ZeeFramework.
        import ZeeFramework
        3️⃣// swift-format-ignore
        import ZeeFramework  // trailing comment
        4️⃣foo()
        """,
      expected: """
        import AppKit

        // swift-format-ignore
        import CoreLocation

        // Second CoreLocation import here.
        import CoreLocation
        // Comment about ZeeFramework.
        import ZeeFramework

        // swift-format-ignore
        import ZeeFramework  // trailing comment

        foo()
        """,
      findings: [
        FindingSpec("1️⃣", message: "separate import groups with a blank line"),
        FindingSpec("2️⃣", message: "separate import groups with a blank line"),
        FindingSpec("3️⃣", message: "separate import groups with a blank line"),
        FindingSpec("4️⃣", message: "separate imports from code with a blank line"),
      ]
    )
  }

  func testDuplicateAttributedImports() {
    assertFormatting(
      OrderedImports.self,
      input: """
        // exported import of bar
        @_exported import bar
        @preconcurrency import bar
        import bar
        0️⃣import foo
        // second import of foo
        1️⃣import foo

        // imports an enum
        import enum Darwin.D.isatty
        // this is a dup
        2️⃣import enum Darwin.D.isatty

        @testable import foo

        baz()
        """,
      expected: """
        // exported import of bar
        @_exported import bar
        @preconcurrency import bar
        import bar

        // imports an enum
        // this is a dup
        import enum Darwin.D.isatty

        // second import of foo
        @testable import foo

        baz()
        """,
      findings: [
        FindingSpec("0️⃣", message: "remove this duplicate import"),
        FindingSpec("1️⃣", message: "remove this duplicate import"),
        FindingSpec("2️⃣", message: "remove this duplicate import"),
      ]
    )
  }

  func testRemovesImportRedundantWithTestableImport() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Foundation
        0️⃣import MyModule
        import UIKit

        @testable import MyModule

        foo()
        """,
      expected: """
        import Foundation
        import UIKit

        @testable import MyModule

        foo()
        """,
      findings: [
        FindingSpec("0️⃣", message: "remove this duplicate import")
      ]
    )
  }

  func testRemovesImportRedundantWithEarlierTestableImport() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Foundation

        // MyModule under test.
        @testable import MyModule
        // MyModule is needed for X.
        0️⃣import MyModule  // trailing note
        """,
      expected: """
        import Foundation

        // MyModule under test.
        // MyModule is needed for X.
        @testable import MyModule  // trailing note
        """,
      findings: [
        FindingSpec("0️⃣", message: "remove this duplicate import")
      ]
    )
  }

  func testKeepsImportRedundantWithTestableImportWhenBothHaveTrailingComments() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Foundation
        0️⃣import MyModule  // first

        @testable import MyModule  // second
        """,
      expected: """
        import Foundation
        import MyModule  // first

        @testable import MyModule  // second
        """,
      findings: [
        FindingSpec("0️⃣", message: "remove this duplicate import")
      ]
    )
  }

  func testRemovesImportRedundantWithTestableImportWithGroupingDisabled() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.shouldGroupImports = false

    assertFormatting(
      OrderedImports.self,
      input: """
        import Foundation
        0️⃣import MyModule
        @testable import MyModule
        import UIKit
        """,
      expected: """
        import Foundation
        @testable import MyModule
        import UIKit
        """,
      findings: [
        FindingSpec("0️⃣", message: "remove this duplicate import")
      ],
      configuration: configuration
    )

    assertFormatting(
      OrderedImports.self,
      input: """
        @testable import MyModule
        1️⃣import Foundation
        // Comment about MyModule.
        0️⃣import MyModule
        """,
      expected: """
        import Foundation
        // Comment about MyModule.
        @testable import MyModule
        """,
      findings: [
        FindingSpec("0️⃣", message: "remove this duplicate import"),
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
      ],
      configuration: configuration
    )
  }

  func testRemovesImportRedundantWithTestableImportWithSameOtherAttributes() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Foundation
        0️⃣@preconcurrency import MyModule

        @preconcurrency @testable import MyModule
        """,
      expected: """
        import Foundation

        @preconcurrency @testable import MyModule
        """,
      findings: [
        FindingSpec("0️⃣", message: "remove this duplicate import")
      ]
    )
  }

  func testKeepsImportsThatDifferFromTestableImportByMoreThanTestable() {
    let code = """
      @_exported import MyModule
      @preconcurrency import MyModule
      public import MyModule

      import struct MyModule.Thing

      @_implementationOnly import MyModule

      @testable import MyModule
      """

    assertFormatting(
      OrderedImports.self,
      input: code,
      expected: code,
      findings: []
    )

    var configuration = Configuration.forTesting
    configuration.orderedImports.shouldGroupImports = false

    let ungroupedCode = """
      @_exported import MyModule
      @preconcurrency import MyModule
      public import MyModule
      @testable import MyModule
      """

    assertFormatting(
      OrderedImports.self,
      input: ungroupedCode,
      expected: ungroupedCode,
      findings: [],
      configuration: configuration
    )
  }

  func testKeepsIgnoredImportRedundantWithTestableImport() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Bar
        1️⃣// swift-format-ignore
        import MyModule
        2️⃣@testable import MyModule
        """,
      expected: """
        import Bar

        // swift-format-ignore
        import MyModule

        @testable import MyModule
        """,
      findings: [
        FindingSpec("1️⃣", message: "separate import groups with a blank line"),
        FindingSpec("2️⃣", message: "separate import groups with a blank line"),
      ]
    )
  }

  func testKeepsImportRedundantWithConditionalTestableImport() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.includeConditionalImports = true

    let code = """
      import MyModule

      #if DEBUG
        @testable import MyModule
      #endif

      foo()
      """

    assertFormatting(
      OrderedImports.self,
      input: code,
      expected: code,
      findings: [],
      configuration: configuration
    )
  }

  func testConditionalImportsWhenEnabled() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.includeConditionalImports = true

    assertFormatting(
      OrderedImports.self,
      input: """
        import Zebras
        1️⃣import Apples
        #if canImport(Darwin)
          import Foundation
          2️⃣import Darwin
        #elseif canImport(Glibc)
          import Glibc
          3️⃣import Foundation
        #endif
        4️⃣import Aardvarks

        foo()
        bar()
        baz()
        """,
      expected: """
        import Aardvarks
        import Apples
        import Zebras

        #if canImport(Darwin)
          import Darwin
          import Foundation
        #elseif canImport(Glibc)
          import Foundation
          import Glibc
        #endif

        foo()
        bar()
        baz()
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "sort import statements lexicographically"),
        FindingSpec("3️⃣", message: "sort import statements lexicographically"),
        FindingSpec("4️⃣", message: "place imports at the top of the file"),
      ],
      configuration: configuration
    )
  }

  func testConditionalImportsWhenDisabled() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.includeConditionalImports = false

    assertFormatting(
      OrderedImports.self,
      input: """
        import Zebras
        1️⃣import Apples
        #if canImport(Darwin)
          import Foundation
          import Darwin
        #elseif canImport(Glibc)
          import Glibc
          import Foundation
        #endif
        2️⃣import Aardvarks

        foo()
        bar()
        baz()
        """,
      expected: """
        import Aardvarks
        import Apples
        import Zebras

        #if canImport(Darwin)
          import Foundation
          import Darwin
        #elseif canImport(Glibc)
          import Glibc
          import Foundation
        #endif

        foo()
        bar()
        baz()
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "place imports at the top of the file"),
      ],
      configuration: configuration
    )
  }

  func testNestedConditionalImports() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.includeConditionalImports = true

    assertFormatting(
      OrderedImports.self,
      input: """
        import A
        #if FOO
          import D
          #if BAR
            import F
            1️⃣import E
          #else
            import H
            2️⃣import G
          #endif
          3️⃣5️⃣import C
        #endif
        4️⃣import B
        """,
      expected: """
        import A
        import B

        #if FOO
          import C
          import D

          #if BAR
            import E
            import F
          #else
            import G
            import H
          #endif
        #endif
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "sort import statements lexicographically"),
        FindingSpec("3️⃣", message: "place imports at the top of the file"),
        FindingSpec("4️⃣", message: "place imports at the top of the file"),
        FindingSpec("5️⃣", message: "sort import statements lexicographically"),
      ],
      configuration: configuration
    )
  }

  func testIgnoredConditionalImports() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Zebras
        1️⃣import Apples
        #if canImport(Darwin)
          import Darwin
        #elseif canImport(Glibc)
          import Glibc
        #endif
        // swift-format-ignore
        import Aardvarks

        foo()
        bar()
        baz()
        """,
      expected: """
        import Apples
        import Zebras

        #if canImport(Darwin)
          import Darwin
        #elseif canImport(Glibc)
          import Glibc
        #endif
        // swift-format-ignore
        import Aardvarks

        foo()
        bar()
        baz()
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testTrailingCommentsOnTopLevelCodeItems() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Zebras
        1️⃣import Apples
        #if canImport(Darwin)
          import Darwin
        #elseif canImport(Glibc)
          import Glibc
        #endif  // canImport(Darwin)

        foo()  // calls the foo
        bar()  // calls the bar
        """,
      expected: """
        import Apples
        import Zebras

        #if canImport(Darwin)
          import Darwin
        #elseif canImport(Glibc)
          import Glibc
        #endif  // canImport(Darwin)

        foo()  // calls the foo
        bar()  // calls the bar
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testFileIgnoreDirectiveOnly() {
    assertFormatting(
      OrderedImports.self,
      input: """
        // swift-format-ignore-file: DoNotUseSemicolons, FullyIndirectEnum
        import Zoo
        1️⃣import Arrays

        struct Foo {
          func foo() { bar();baz(); }
        }
        """,
      expected: """
        // swift-format-ignore-file: DoNotUseSemicolons, FullyIndirectEnum

        import Arrays
        import Zoo

        struct Foo {
          func foo() { bar();baz(); }
        }
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testFileIgnoreDirectiveWithAlreadySortedImports() {
    assertFormatting(
      OrderedImports.self,
      input: """
        // swift-format-ignore-file: DoNotUseSemicolons, FullyIndirectEnum
        1️⃣import Arrays
        import Zoo

        struct Foo {
          func foo() { bar();baz(); }
        }
        """,
      expected: """
        // swift-format-ignore-file: DoNotUseSemicolons, FullyIndirectEnum

        import Arrays
        import Zoo

        struct Foo {
          func foo() { bar();baz(); }
        }
        """,
      findings: [
        FindingSpec("1️⃣", message: "separate the file header from the imports with a blank line")
      ]
    )
  }

  func testFileIgnoreDirectiveWithOtherComments() {
    assertFormatting(
      OrderedImports.self,
      input: """
        // We need to ignore this file because it is generated
        // swift-format-ignore-file: DoNotUseSemicolons, FullyIndirectEnum
        // Line comment for Zoo
        import Zoo
        // Line comment for Array
        1️⃣import Arrays

        struct Foo {
          func foo() { bar();baz(); }
        }
        """,
      expected: """
        // We need to ignore this file because it is generated
        // swift-format-ignore-file: DoNotUseSemicolons, FullyIndirectEnum

        // Line comment for Array
        import Arrays
        // Line comment for Zoo
        import Zoo

        struct Foo {
          func foo() { bar();baz(); }
        }
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testFileHeaderContainsFileIgnoreDirective() {
    assertFormatting(
      OrderedImports.self,
      input: """
        // This file has important contents.
        // swift-format-ignore-file: DoNotUseSemicolons
        // swift-format-ignore-file: FullyIndirectEnum
        // Everything in this file is ignored.

        import Zoo
        1️⃣import Arrays

        struct Foo {
          func foo() { bar();baz(); }
        }
        """,
      expected: """
        // This file has important contents.
        // swift-format-ignore-file: DoNotUseSemicolons
        // swift-format-ignore-file: FullyIndirectEnum
        // Everything in this file is ignored.

        import Arrays
        import Zoo

        struct Foo {
          func foo() { bar();baz(); }
        }
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )
  }

  func testPreservesEmptyConditionalCompilationBlock() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.includeConditionalImports = true

    let code = """
      import Apples
      import Zebras

      #if FOO
      #endif

      foo()
      """

    assertFormatting(
      OrderedImports.self,
      input: code,
      expected: code,
      configuration: configuration
    )
  }

  func testPreservesHeaderCommentInConditionalCompilationBlock() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.includeConditionalImports = true

    let code = """
      import Apples

      #if FOO
        // Performing FOO-specific logic

        import Foundation
      #endif

      foo()
      """

    assertFormatting(
      OrderedImports.self,
      input: code,
      expected: code,
      configuration: configuration
    )
  }

  func testPreservesCommentsOnlyInConditionalCompilationBlock() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.includeConditionalImports = true

    let code = """
      import Apples

      #if FOO
        // Just a comment
        // Another comment
      #endif

      foo()
      """

    assertFormatting(
      OrderedImports.self,
      input: code,
      expected: code,
      configuration: configuration
    )
  }

  func testOrderingWithGroupingDisabled() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.shouldGroupImports = false

    let code = """
      import Core
      @testable import func Darwin.C.isatty
      import enum Darwin.D.isatty
      import Foundation
      @_implementationOnly import InternalModule
      import MyModuleUnderTest
      @testable import SwiftFormat
      import SwiftSyntax
      import UIKit

      let a = 3
      """

    assertFormatting(
      OrderedImports.self,
      input: code,
      expected: code,
      findings: [],
      configuration: configuration
    )
  }

  func testMixedContentOrderingWithGroupingDisabled() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.shouldGroupImports = false

    assertFormatting(
      OrderedImports.self,
      input: """
        // Header comment

        import Core
        let a = 3
        1️⃣@testable import func Darwin.C.isatty
        // Third comment
        2️⃣import Foundation
        let b = 4
        // Second comment
        3️⃣4️⃣import enum Darwin.D.isatty
        """,
      expected: """
        // Header comment

        import Core
        @testable import func Darwin.C.isatty
        // Second comment
        import enum Darwin.D.isatty
        // Third comment
        import Foundation

        let a = 3
        let b = 4
        """,
      findings: [
        FindingSpec("1️⃣", message: "place imports at the top of the file"),
        FindingSpec("2️⃣", message: "place imports at the top of the file"),
        FindingSpec("3️⃣", message: "place imports at the top of the file"),
        FindingSpec("4️⃣", message: "sort import statements lexicographically"),
      ],
      configuration: configuration
    )
  }

  func testInvalidOrderingWithGroupingDisabled() {
    var configuration = Configuration.forTesting
    configuration.orderedImports.shouldGroupImports = false

    assertFormatting(
      OrderedImports.self,
      input: """
        import Core
        import func Darwin.C.isatty
        @testable import SwiftFormat
        1️⃣import enum Darwin.D.isatty
        @_implementationOnly import InternalModule
        @testable import MyModuleUnderTest
        import SwiftSyntax
        import Foundation
        import UIKit

        let a = 3
        """,
      expected: """
        import Core
        import func Darwin.C.isatty
        import enum Darwin.D.isatty
        import Foundation
        @_implementationOnly import InternalModule
        @testable import MyModuleUnderTest
        @testable import SwiftFormat
        import SwiftSyntax
        import UIKit

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ],
      configuration: configuration
    )
  }

  func testRawIdentifierSorting() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import Zebra
        1️⃣import `Beta`
        import Alpha
        """,
      expected: """
        import Alpha
        import `Beta`
        import Zebra
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )

    assertFormatting(
      OrderedImports.self,
      input: """
        import Foo.Baz
        1️⃣import `Foo`.`Bar`
        """,
      expected: """
        import `Foo`.`Bar`
        import Foo.Baz
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically")
      ]
    )

    assertFormatting(
      OrderedImports.self,
      input: """
        import Alpha
        import `Beta`
        import Gamma
        """,
      expected: """
        import Alpha
        import `Beta`
        import Gamma
        """,
      findings: []
    )

    assertFormatting(
      OrderedImports.self,
      input: """
        import class Foundation.Date
        1️⃣import class `Foundation`.Data
        2️⃣import Foundation
        """,
      expected: """
        import Foundation

        import class `Foundation`.Data
        import class Foundation.Date
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "place regular imports before declaration imports"),
      ]
    )

    assertFormatting(
      OrderedImports.self,
      input: """
        import Zoo
        1️⃣import `Beta`
        @testable import Zebra
        2️⃣@testable import `Alpha`
        """,
      expected: """
        import `Beta`
        import Zoo

        @testable import `Alpha`
        @testable import Zebra
        """,
      findings: [
        FindingSpec("1️⃣", message: "sort import statements lexicographically"),
        FindingSpec("2️⃣", message: "sort import statements lexicographically"),
      ]
    )
  }

  func testBlankLineBetweenImportsInSameGroup() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import A

        1️⃣import B

        let a = 3
        """,
      expected: """
        import A
        import B

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "remove blank lines between imports")
      ]
    )
  }

  func testBlankLineBeforeCommentedImportInSameGroup() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import A

        1️⃣// Comment for B
        import B

        let a = 3
        """,
      expected: """
        import A
        // Comment for B
        import B

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "remove blank lines between imports")
      ]
    )
  }

  func testMissingBlankLineBetweenImportGroups() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import A
        @testable import B
        // Comment for C
        1️⃣@_implementationOnly import C
        """,
      expected: """
        import A

        // Comment for C
        @_implementationOnly import C

        @testable import B
        """,
      findings: [
        FindingSpec("1️⃣", message: "place implementationOnly imports before testable imports")
      ]
    )

    assertFormatting(
      OrderedImports.self,
      input: """
        import A
        1️⃣// Comment for C
        @_implementationOnly import C
        2️⃣@testable import B
        """,
      expected: """
        import A

        // Comment for C
        @_implementationOnly import C

        @testable import B
        """,
      findings: [
        FindingSpec("1️⃣", message: "separate import groups with a blank line"),
        FindingSpec("2️⃣", message: "separate import groups with a blank line"),
      ]
    )
  }

  func testMissingBlankLineBetweenImportsAndCode() {
    assertFormatting(
      OrderedImports.self,
      input: """
        import A
        import B
        1️⃣let a = 3
        """,
      expected: """
        import A
        import B

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "separate imports from code with a blank line")
      ]
    )
  }

  func testMissingBlankLineAfterIgnoredImport() {
    assertFormatting(
      OrderedImports.self,
      input: """
        // swift-format-ignore
        import Z
        1️⃣import A

        let a = 3
        """,
      expected: """
        // swift-format-ignore
        import Z

        import A

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "separate import groups with a blank line")
      ]
    )
  }

  func testExtraBlankLinesBetweenImportsAndCode() {
    var configuration = Configuration.forTesting(enabledRule: OrderedImports.ruleName)
    configuration.maximumBlankLines = 2

    assertFormatting(
      OrderedImports.self,
      input: """
        import A


        1️⃣let a = 3
        """,
      expected: """
        import A

        let a = 3
        """,
      findings: [
        FindingSpec("1️⃣", message: "remove extra blank lines between imports and code")
      ],
      configuration: configuration
    )
  }
}
