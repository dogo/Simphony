import Foundation
import SimphonyModel
import SwiftParser
import SwiftSyntax

public struct ScannedSuite: Sendable, Hashable {
    public let targetName: String
    public let suitePath: [String]
    public let constraints: [RuntimeConstraint]
    public let location: SourcePosition

    public init(
        targetName: String,
        suitePath: [String],
        constraints: [RuntimeConstraint],
        location: SourcePosition
    ) {
        self.targetName = targetName
        self.suitePath = suitePath
        self.constraints = constraints
        self.location = location
    }
}

public struct ScannedTest: Sendable, Hashable {
    public let targetName: String
    public let suitePath: [String]
    public let functionSignature: String
    public let canonicalIdentifier: String
    public let isParameterized: Bool
    public let constraints: [RuntimeConstraint]
    public let hasInvalidRuntimeTrait: Bool
    public let location: SourcePosition

    public init(
        targetName: String,
        suitePath: [String],
        functionSignature: String,
        isParameterized: Bool,
        constraints: [RuntimeConstraint],
        hasInvalidRuntimeTrait: Bool,
        location: SourcePosition
    ) {
        self.targetName = targetName
        self.suitePath = suitePath
        self.functionSignature = functionSignature
        if suitePath.isEmpty {
            canonicalIdentifier = "\(targetName)/\(functionSignature)"
        } else {
            canonicalIdentifier = "\(targetName)/\(suitePath.joined(separator: "/"))/\(functionSignature)"
        }
        self.isParameterized = isParameterized
        self.constraints = constraints
        self.hasInvalidRuntimeTrait = hasInvalidRuntimeTrait
        self.location = location
    }
}

public struct ScanResult: Sendable, Hashable {
    public let suites: [ScannedSuite]
    public let tests: [ScannedTest]
    public let diagnostics: [DiscoveryDiagnostic]

    public init(
        suites: [ScannedSuite],
        tests: [ScannedTest],
        diagnostics: [DiscoveryDiagnostic]
    ) {
        self.suites = suites
        self.tests = tests
        self.diagnostics = diagnostics
    }
}

public struct SwiftSyntaxScanner: Sendable {
    public init() {}

    public func scan(source: String, filePath: String, targetName: String) -> ScanResult {
        let tree = Parser.parse(source: source)
        let converter = SourceLocationConverter(fileName: filePath, tree: tree)
        let visitor = TestSyntaxVisitor(
            targetName: targetName,
            filePath: filePath,
            converter: converter
        )
        visitor.walk(tree)
        return ScanResult(
            suites: visitor.suites,
            tests: visitor.tests,
            diagnostics: visitor.diagnostics
        )
    }

    public func scan(filePaths: [String], targetName: String) throws -> ScanResult {
        var allSuites: [ScannedSuite] = []
        var allTests: [ScannedTest] = []
        var allDiagnostics: [DiscoveryDiagnostic] = []

        for filePath in filePaths {
            let source = try String(contentsOfFile: filePath, encoding: .utf8)
            let result = scan(source: source, filePath: filePath, targetName: targetName)
            allSuites.append(contentsOf: result.suites)
            allTests.append(contentsOf: result.tests)
            allDiagnostics.append(contentsOf: result.diagnostics)
        }

        return ScanResult(
            suites: allSuites,
            tests: allTests,
            diagnostics: allDiagnostics
        )
    }
}

private final class TestSyntaxVisitor: SyntaxVisitor {
    let targetName: String
    let filePath: String
    let converter: SourceLocationConverter

    var typePathStack: [String] = []
    var extensionDepthStack: [Int] = []
    var suites: [ScannedSuite] = []
    var tests: [ScannedTest] = []
    var diagnostics: [DiscoveryDiagnostic] = []

    init(targetName: String, filePath: String, converter: SourceLocationConverter) {
        self.targetName = targetName
        self.filePath = filePath
        self.converter = converter
        super.init(viewMode: .sourceAccurate)
    }

    // MARK: - Type & Extension Declarations

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        enterType(name: node.name.text, attributes: node.attributes, node: Syntax(node))
        return .visitChildren
    }

    override func visitPost(_ node: StructDeclSyntax) {
        _ = typePathStack.popLast()
    }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        enterType(name: node.name.text, attributes: node.attributes, node: Syntax(node))
        return .visitChildren
    }

    override func visitPost(_ node: ClassDeclSyntax) {
        _ = typePathStack.popLast()
    }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        enterType(name: node.name.text, attributes: node.attributes, node: Syntax(node))
        return .visitChildren
    }

    override func visitPost(_ node: ActorDeclSyntax) {
        _ = typePathStack.popLast()
    }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        enterType(name: node.name.text, attributes: node.attributes, node: Syntax(node))
        return .visitChildren
    }

    override func visitPost(_ node: EnumDeclSyntax) {
        _ = typePathStack.popLast()
    }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        let components = extractTypeComponents(from: node.extendedType)
        extensionDepthStack.append(components.count)
        typePathStack.append(contentsOf: components)

        if let suiteAttr = findAttribute(named: "Suite", in: node.attributes) {
            let scope = currentSuiteScopeIdentifier()
            let parsed = parseRuntimeTraits(from: suiteAttr, scopeIdentifier: scope)
            if !parsed.constraints.isEmpty || parsed.hadInvalidTrait {
                suites.append(
                    ScannedSuite(
                        targetName: targetName,
                        suitePath: typePathStack,
                        constraints: parsed.constraints,
                        location: position(of: Syntax(node))
                    )
                )
            }
        }
        return .visitChildren
    }

    override func visitPost(_ node: ExtensionDeclSyntax) {
        if let count = extensionDepthStack.popLast() {
            typePathStack.removeLast(min(count, typePathStack.count))
        }
    }

    // MARK: - Function Declarations

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        guard let testAttr = findAttribute(named: "Test", in: node.attributes) else {
            return .skipChildren
        }

        let signature = buildFunctionSignature(for: node)
        let testScope = currentTestScopeIdentifier(signature: signature)
        let parsed = parseRuntimeTraits(from: testAttr, scopeIdentifier: testScope)
        let isParameterized = hasArgumentsParameter(in: testAttr)

        tests.append(
            ScannedTest(
                targetName: targetName,
                suitePath: typePathStack,
                functionSignature: signature,
                isParameterized: isParameterized,
                constraints: parsed.constraints,
                hasInvalidRuntimeTrait: parsed.hadInvalidTrait,
                location: position(of: Syntax(node))
            )
        )

        return .skipChildren
    }

    // MARK: - Helpers

    private func enterType(name: String, attributes: AttributeListSyntax, node: Syntax) {
        typePathStack.append(name)
        if let suiteAttr = findAttribute(named: "Suite", in: attributes) {
            let scope = currentSuiteScopeIdentifier()
            let parsed = parseRuntimeTraits(from: suiteAttr, scopeIdentifier: scope)
            suites.append(
                ScannedSuite(
                    targetName: targetName,
                    suitePath: typePathStack,
                    constraints: parsed.constraints,
                    location: position(of: node)
                )
            )
        }
    }

    private func extractTypeComponents(from typeSyntax: TypeSyntax) -> [String] {
        if let identifier = typeSyntax.as(IdentifierTypeSyntax.self) {
            return [identifier.name.text]
        }
        if let member = typeSyntax.as(MemberTypeSyntax.self) {
            return extractTypeComponents(from: member.baseType) + [member.name.text]
        }
        let cleaned = typeSyntax.trimmedDescription
            .split(separator: "<", maxSplits: 1)
            .first
            .map(String.init) ?? typeSyntax.trimmedDescription
        return cleaned.split(separator: ".").map(String.init)
    }

    private func findAttribute(named name: String, in attributes: AttributeListSyntax) -> AttributeSyntax? {
        for element in attributes {
            guard case let .attribute(attr) = element else {
                continue
            }
            let attrName = attr.attributeName.trimmedDescription
            if attrName == name || attrName == "Testing.\(name)" {
                return attr
            }
        }
        return nil
    }

    private func buildFunctionSignature(for node: FunctionDeclSyntax) -> String {
        let baseName = node.name.text
        let params = node.signature.parameterClause.parameters
        if params.isEmpty {
            return "\(baseName)()"
        }
        let labels = params.map { param in
            "\(param.firstName.text):"
        }.joined()
        return "\(baseName)(\(labels))"
    }

    private func hasArgumentsParameter(in attribute: AttributeSyntax) -> Bool {
        guard case let .argumentList(argList) = attribute.arguments else {
            return false
        }
        return argList.contains { $0.label?.text == "arguments" }
    }

    private struct ParsedTraits {
        var constraints: [RuntimeConstraint] = []
        var hadInvalidTrait = false
    }

    private func currentSuiteScopeIdentifier() -> String {
        if typePathStack.isEmpty {
            return targetName
        }
        return "\(targetName)/\(typePathStack.joined(separator: "/"))"
    }

    private func currentTestScopeIdentifier(signature: String) -> String {
        if typePathStack.isEmpty {
            return "\(targetName)/\(signature)"
        }
        return "\(targetName)/\(typePathStack.joined(separator: "/"))/\(signature)"
    }

    private func parseRuntimeTraits(from attribute: AttributeSyntax, scopeIdentifier: String) -> ParsedTraits {
        var result = ParsedTraits()
        guard case let .argumentList(argList) = attribute.arguments else {
            return result
        }

        for arg in argList {
            guard arg.label == nil,
                  let call = arg.expression.as(FunctionCallExprSyntax.self),
                  isRuntimeTraitCall(call)
            else {
                continue
            }

            if let constraint = parseRuntimeCall(call, scopeIdentifier: scopeIdentifier) {
                result.constraints.append(constraint)
            } else {
                result.hadInvalidTrait = true
            }
        }

        return result
    }

    private func isRuntimeTraitCall(_ call: FunctionCallExprSyntax) -> Bool {
        guard let member = call.calledExpression.as(MemberAccessExprSyntax.self),
              member.declName.baseName.text == "runtime"
        else {
            return false
        }
        guard let base = member.base else {
            return true
        }
        let baseName = base.trimmedDescription
        return baseName == "Trait"
            || baseName == "ConditionTrait"
            || baseName == "Testing.Trait"
            || baseName == "Testing.ConditionTrait"
    }

    private func parseRuntimeCall(_ call: FunctionCallExprSyntax, scopeIdentifier: String) -> RuntimeConstraint? {
        let relevantArgs = call.arguments.filter { $0.label?.text != "sourceLocation" }
        guard !relevantArgs.isEmpty else {
            diagnostics.append(
                DiscoveryDiagnostic(
                    severity: .error,
                    code: .invalidRuntimeArgument,
                    message: "Empty '.runtime()' trait is not valid; specify at least one runtime version.",
                    location: position(of: Syntax(call)),
                    scopeIdentifier: scopeIdentifier
                )
            )
            return nil
        }

        var versions: [RuntimeVersion] = []
        var hadError = false

        for arg in relevantArgs {
            if let label = arg.label {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .invalidRuntimeArgument,
                        message: "Unexpected argument label '\(label.text):' in '.runtime(...)'.",
                        location: position(of: Syntax(arg)),
                        scopeIdentifier: scopeIdentifier
                    )
                )
                hadError = true
                continue
            }

            if let arrayExpr = arg.expression.as(ArrayExprSyntax.self) {
                if arrayExpr.elements.isEmpty {
                    diagnostics.append(
                        DiscoveryDiagnostic(
                            severity: .error,
                            code: .invalidRuntimeArgument,
                            message: "Empty array in '.runtime([])' is not valid.",
                            location: position(of: Syntax(arrayExpr)),
                            scopeIdentifier: scopeIdentifier
                        )
                    )
                    hadError = true
                    continue
                }
                for element in arrayExpr.elements {
                    if let version = parseVersionExpression(element.expression, scopeIdentifier: scopeIdentifier) {
                        versions.append(version)
                    } else {
                        hadError = true
                    }
                }
            } else {
                if let version = parseVersionExpression(arg.expression, scopeIdentifier: scopeIdentifier) {
                    versions.append(version)
                } else {
                    hadError = true
                }
            }
        }

        return hadError ? nil : RuntimeConstraint(versions)
    }

    private func parseVersionExpression(_ expr: ExprSyntax, scopeIdentifier: String) -> RuntimeVersion? {
        guard let call = expr.as(FunctionCallExprSyntax.self),
              let member = call.calledExpression.as(MemberAccessExprSyntax.self)
        else {
            diagnostics.append(
                DiscoveryDiagnostic(
                    severity: .error,
                    code: .dynamicRuntimeExpression,
                    message: "Runtime expression '\(expr.trimmedDescription)' cannot be statically interpreted by Simphony CLI. Use literal '.iOS(major[, minor[, patch]])' expressions.",
                    location: position(of: Syntax(expr)),
                    scopeIdentifier: scopeIdentifier
                )
            )
            return nil
        }

        if let base = member.base {
            let baseText = base.trimmedDescription
            guard baseText == "RuntimeVersion"
                || baseText == "Simphony.RuntimeVersion"
                || baseText == "SimphonyModel.RuntimeVersion"
            else {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .dynamicRuntimeExpression,
                        message: "Runtime expression '\(expr.trimmedDescription)' cannot be statically interpreted by Simphony CLI.",
                        location: position(of: Syntax(expr)),
                        scopeIdentifier: scopeIdentifier
                    )
                )
                return nil
            }
        }

        let platformName = member.declName.baseName.text
        guard platformName == "iOS" else {
            diagnostics.append(
                DiscoveryDiagnostic(
                    severity: .error,
                    code: .invalidRuntimeArgument,
                    message: "Unsupported runtime platform '.\(platformName)' in MVP. Only '.iOS(...)' is supported.",
                    location: position(of: Syntax(expr)),
                    scopeIdentifier: scopeIdentifier
                )
            )
            return nil
        }

        let args = Array(call.arguments)
        guard (1 ... 3).contains(args.count) else {
            diagnostics.append(
                DiscoveryDiagnostic(
                    severity: .error,
                    code: .invalidRuntimeArgument,
                    message: "Expected 1 to 3 integer version components in '\(expr.trimmedDescription)'.",
                    location: position(of: Syntax(expr)),
                    scopeIdentifier: scopeIdentifier
                )
            )
            return nil
        }

        var components: [Int] = []
        for arg in args {
            if let label = arg.label {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .invalidRuntimeArgument,
                        message: "Unexpected label '\(label.text):' in '\(expr.trimmedDescription)'.",
                        location: position(of: Syntax(arg)),
                        scopeIdentifier: scopeIdentifier
                    )
                )
                return nil
            }
            guard let intLiteral = arg.expression.as(IntegerLiteralExprSyntax.self),
                  let value = parseNonNegativeInteger(intLiteral)
            else {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .dynamicRuntimeExpression,
                        message: "Version component '\(arg.expression.trimmedDescription)' must be a non-negative integer literal.",
                        location: position(of: Syntax(arg)),
                        scopeIdentifier: scopeIdentifier
                    )
                )
                return nil
            }
            components.append(value)
        }

        switch components.count {
        case 1:
            return .iOS(components[0])
        case 2:
            return .iOS(components[0], components[1])
        case 3:
            return .iOS(components[0], components[1], components[2])
        default:
            return nil
        }
    }

    private func parseNonNegativeInteger(_ literal: IntegerLiteralExprSyntax) -> Int? {
        let digits = literal.literal.text.replacingOccurrences(of: "_", with: "")
        guard let value = Int(digits), value >= 0 else {
            return nil
        }
        return value
    }

    private func position(of node: Syntax) -> SourcePosition {
        let loc = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        return SourcePosition(filePath: filePath, line: loc.line, column: loc.column)
    }
}
