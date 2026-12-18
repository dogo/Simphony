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

public struct ScannedInheritedClass: Sendable, Hashable {
    public let targetName: String
    public let typePath: [String]
    public let objcName: String?

    public init(targetName: String, typePath: [String], objcName: String? = nil) {
        self.targetName = targetName
        self.typePath = typePath
        self.objcName = objcName
    }
}

public struct ScanResult: Sendable, Hashable {
    public let suites: [ScannedSuite]
    public let tests: [ScannedTest]
    public let diagnostics: [DiscoveryDiagnostic]
    public let inheritedClasses: [ScannedInheritedClass]

    public init(
        suites: [ScannedSuite],
        tests: [ScannedTest],
        diagnostics: [DiscoveryDiagnostic],
        inheritedClasses: [ScannedInheritedClass] = []
    ) {
        self.suites = suites
        self.tests = tests
        self.diagnostics = diagnostics
        self.inheritedClasses = inheritedClasses
    }
}

public struct SwiftSyntaxScanner: Sendable {
    public init() {}

    public func scan(source: String, filePath: String, targetName: String) -> ScanResult {
        let partial = scanSingleFile(source: source, filePath: filePath, targetName: targetName)
        let indirectDiagnostics = resolveIndirectTraitDiagnostics(
            declarations: partial.declarations,
            referencedArguments: partial.referencedTraitArguments
        )
        return ScanResult(
            suites: partial.suites,
            tests: partial.tests,
            diagnostics: partial.diagnostics + indirectDiagnostics,
            inheritedClasses: partial.inheritedClasses
        )
    }

    public func scan(filePaths: [String], targetName: String) throws -> ScanResult {
        var allSuites: [ScannedSuite] = []
        var allTests: [ScannedTest] = []
        var allDiagnostics: [DiscoveryDiagnostic] = []
        var allInheritedClasses: [ScannedInheritedClass] = []
        var allDeclarations: [ScannedDeclaration] = []
        var allReferencedArguments: [ReferencedTraitArgument] = []

        for filePath in filePaths {
            let source = try String(contentsOfFile: filePath, encoding: .utf8)
            let partial = scanSingleFile(source: source, filePath: filePath, targetName: targetName)
            allSuites.append(contentsOf: partial.suites)
            allTests.append(contentsOf: partial.tests)
            allDiagnostics.append(contentsOf: partial.diagnostics)
            allInheritedClasses.append(contentsOf: partial.inheritedClasses)
            allDeclarations.append(contentsOf: partial.declarations)
            allReferencedArguments.append(contentsOf: partial.referencedTraitArguments)
        }

        let indirectDiagnostics = resolveIndirectTraitDiagnostics(
            declarations: allDeclarations,
            referencedArguments: allReferencedArguments
        )

        return ScanResult(
            suites: allSuites,
            tests: allTests,
            diagnostics: allDiagnostics + indirectDiagnostics,
            inheritedClasses: allInheritedClasses
        )
    }

    private struct SingleFileScan {
        let suites: [ScannedSuite]
        let tests: [ScannedTest]
        let diagnostics: [DiscoveryDiagnostic]
        let inheritedClasses: [ScannedInheritedClass]
        let declarations: [ScannedDeclaration]
        let referencedTraitArguments: [ReferencedTraitArgument]
    }

    private func scanSingleFile(source: String, filePath: String, targetName: String) -> SingleFileScan {
        let tree = Parser.parse(source: source)
        let converter = SourceLocationConverter(fileName: filePath, tree: tree)
        let visitor = TestSyntaxVisitor(
            targetName: targetName,
            filePath: filePath,
            converter: converter
        )
        visitor.walk(tree)
        return SingleFileScan(
            suites: visitor.suites,
            tests: visitor.tests,
            diagnostics: visitor.diagnostics,
            inheritedClasses: visitor.inheritedClasses,
            declarations: visitor.declarations,
            referencedTraitArguments: visitor.referencedTraitArguments
        )
    }

    /// Propagates indirect `.runtime(...)` taint across declarations in the target until fixpoint,
    /// respecting owner type paths, lexical scoping, and function-local shadowing to avoid
    /// name-collision false positives.
    ///
    /// Note: The CLI contract requires writing literal `.runtime(...)` directly on `@Test` or `@Suite`.
    /// Indirect-trait detection is best-effort for declarations within the scanned target's sources;
    /// runtime skip reconciliation catches mismatches when an unscheduled runtime skips, but cannot
    /// prove missing coverage for symbols imported from external modules whose default runtime passes.
    private func resolveIndirectTraitDiagnostics(
        declarations: [ScannedDeclaration],
        referencedArguments: [ReferencedTraitArgument]
    ) -> [DiscoveryDiagnostic] {
        guard !declarations.isEmpty, !referencedArguments.isEmpty else {
            return []
        }

        var tainted = Set(declarations.filter(\.hasDirectRuntimeCall).map(\.id))

        guard !tainted.isEmpty else {
            return []
        }

        var declarationsByOwnerAndName: [SymbolScopeKey: [TraitSymbolID]] = [:]
        for decl in declarations {
            let key = SymbolScopeKey(ownerPath: decl.id.ownerPath, name: decl.id.name)
            declarationsByOwnerAndName[key, default: []].append(decl.id)
        }

        // Fixpoint propagation across transitive aliases and delegating helpers.
        var changed = true
        while changed {
            changed = false
            for decl in declarations where !tainted.contains(decl.id) {
                let dependsOnTainted = decl.dependencies.contains { reference in
                    resolveReference(
                        reference,
                        declarationsByOwnerAndName: declarationsByOwnerAndName,
                        tainted: tainted
                    ) != nil
                }
                if dependsOnTainted {
                    tainted.insert(decl.id)
                    changed = true
                }
            }
        }

        var results: [DiscoveryDiagnostic] = []
        for argument in referencedArguments {
            if let matchedID = argument.references.compactMap({
                resolveReference(
                    $0,
                    declarationsByOwnerAndName: declarationsByOwnerAndName,
                    tainted: tainted
                )
            }).first {
                results.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .indirectRuntimeTrait,
                        message: "Indirect Simphony runtime trait '\(matchedID.displayName)' is not supported; write '.runtime(...)' directly on @Test or @Suite.",
                        location: argument.location,
                        scopeIdentifier: argument.scopeIdentifier
                    )
                )
            }
        }
        return results
    }

    private func resolveReference(
        _ reference: TraitSymbolReference,
        declarationsByOwnerAndName: [SymbolScopeKey: [TraitSymbolID]],
        tainted: Set<TraitSymbolID>
    ) -> TraitSymbolID? {
        switch reference {
        case let .qualified(ownerPath, name, enclosingTypePath, callArguments):
            for depth in stride(from: enclosingTypePath.count, through: 0, by: -1) {
                let prefix = Array(enclosingTypePath.prefix(depth))
                let key = SymbolScopeKey(ownerPath: prefix + ownerPath, name: name)
                if let candidates = declarationsByOwnerAndName[key] {
                    return matchCandidates(candidates, callArguments: callArguments, tainted: tainted)
                }
            }
            return nil

        case let .implicitMember(name, callArguments):
            let traitOwners: [[String]] = [
                ["Trait"],
                ["ConditionTrait"],
                ["Testing", "Trait"],
                ["Testing", "ConditionTrait"],
            ]
            for owner in traitOwners {
                let key = SymbolScopeKey(ownerPath: owner, name: name)
                if let candidates = declarationsByOwnerAndName[key],
                   let matched = matchCandidates(candidates, callArguments: callArguments, tainted: tainted) {
                    return matched
                }
            }
            return nil

        case let .unqualified(name, enclosingTypePath, callArguments):
            for depth in stride(from: enclosingTypePath.count, through: 0, by: -1) {
                let scope = Array(enclosingTypePath.prefix(depth))
                let key = SymbolScopeKey(ownerPath: scope, name: name)
                if let candidates = declarationsByOwnerAndName[key] {
                    return matchCandidates(candidates, callArguments: callArguments, tainted: tainted)
                }
            }
            return nil
        }
    }

    private func matchCandidates(
        _ candidates: [TraitSymbolID],
        callArguments: [CallArgumentKind]?,
        tainted: Set<TraitSymbolID>
    ) -> TraitSymbolID? {
        if let callArguments {
            let matchingFunctions = candidates.filter { candidate in
                if case let .function(params, isInstanceMethod) = candidate.kind {
                    // Instance methods can also be curried through their type with a single
                    // unlabeled receiver argument (e.g. `Gates.supported(Gates())()`).
                    return matchesFunctionCall(parameters: params, arguments: callArguments)
                        || (isInstanceMethod && callArguments == [.labeled("_")])
                }
                return false
            }
            if let taintedFunction = matchingFunctions.first(where: { tainted.contains($0) }) {
                return taintedFunction
            }
            // Retain callable stored values/closures (e.g. `let supported: (String) -> ...`)
            // because syntactic label/arity matching alone cannot rule out a callable value
            // coexisting with a same-named function of different parameter types.
            return candidates.first { $0.kind == .value && tainted.contains($0) }
        }

        // Uncalled reference: without type resolution, a bare identifier can refer either to
        // a value binding or to an unapplied function reference (e.g. `let fn: (Int) -> ... = supported`).
        return candidates.first { tainted.contains($0) }
    }

    private func matchesFunctionCall(
        parameters: [FunctionParameterDescriptor],
        arguments: [CallArgumentKind]
    ) -> Bool {
        func argumentMatches(_ argument: CallArgumentKind, parameterLabel: String) -> Bool {
            switch argument {
            case let .labeled(label):
                label == parameterLabel
            case .trailingClosure:
                // In Swift, the first trailing closure omits its external parameter label.
                true
            }
        }

        func match(paramIndex: Int, argIndex: Int) -> Bool {
            if paramIndex == parameters.count {
                return argIndex == arguments.count
            }
            let param = parameters[paramIndex]

            if param.isVariadic {
                // 0 arguments consumed by variadic parameter
                if match(paramIndex: paramIndex + 1, argIndex: argIndex) {
                    return true
                }
                // 1+ arguments: first matches param.label, subsequent are unlabeled "_"
                if argIndex < arguments.count, argumentMatches(arguments[argIndex], parameterLabel: param.label) {
                    var nextArg = argIndex + 1
                    while true {
                        if match(paramIndex: paramIndex + 1, argIndex: nextArg) {
                            return true
                        }
                        if nextArg < arguments.count,
                           arguments[nextArg] == .labeled("_") || arguments[nextArg] == .trailingClosure {
                            nextArg += 1
                        } else {
                            break
                        }
                    }
                }
                return false
            }

            if argIndex < arguments.count, argumentMatches(arguments[argIndex], parameterLabel: param.label) {
                if match(paramIndex: paramIndex + 1, argIndex: argIndex + 1) {
                    return true
                }
            }

            if param.hasDefault {
                return match(paramIndex: paramIndex + 1, argIndex: argIndex)
            }

            return false
        }

        return match(paramIndex: 0, argIndex: 0)
    }
}

private enum CallArgumentKind: Hashable, Sendable {
    case labeled(String)
    case trailingClosure
}

private struct SymbolScopeKey: Hashable, Sendable {
    let ownerPath: [String]
    let name: String
}

private struct FunctionParameterDescriptor: Hashable, Sendable {
    let label: String
    let hasDefault: Bool
    let isVariadic: Bool
}

private enum TraitSymbolKind: Hashable, Sendable {
    case value
    case function(parameters: [FunctionParameterDescriptor], isInstanceMethod: Bool)
}

private struct TraitSymbolID: Hashable, Sendable {
    let ownerPath: [String]
    let name: String
    let kind: TraitSymbolKind

    init(ownerPath: [String], name: String, kind: TraitSymbolKind) {
        self.ownerPath = ownerPath.map(normalizeIdentifier)
        self.name = normalizeIdentifier(name)
        self.kind = kind
    }

    var displayName: String {
        let base = ownerPath.isEmpty ? name : "\(ownerPath.joined(separator: ".")).\(name)"
        switch kind {
        case .value:
            return base
        case let .function(params, _):
            if params.isEmpty {
                return "\(base)()"
            }
            let labels = params.map { "\($0.label):" }.joined()
            return "\(base)(\(labels))"
        }
    }
}

private enum TraitSymbolReference: Hashable, Sendable {
    case unqualified(name: String, enclosingTypePath: [String], callArguments: [CallArgumentKind]?)
    case qualified(ownerPath: [String], name: String, enclosingTypePath: [String], callArguments: [CallArgumentKind]?)
    case implicitMember(name: String, callArguments: [CallArgumentKind]?)
}

private struct ScannedDeclaration {
    let id: TraitSymbolID
    let hasDirectRuntimeCall: Bool
    let dependencies: [TraitSymbolReference]
}

private struct ReferencedTraitArgument {
    let references: [TraitSymbolReference]
    let location: SourcePosition
    let scopeIdentifier: String
}

private final class RuntimeCallFinder: SyntaxVisitor {
    var foundRuntimeCall = false

    init() {
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if isSimphonyRuntimeTraitCall(node) {
            foundRuntimeCall = true
            return .skipChildren
        }
        return .visitChildren
    }
}

private final class SymbolReferenceCollector: SyntaxVisitor {
    private static let standardSwiftTestingTraits: Set<String> = [
        "tags",
        "disabled",
        "enabled",
        "bug",
        "timeLimit",
        "serialized",
    ]

    let enclosingTypePath: [String]
    var localScopes: [Set<String>]
    var references: [TraitSymbolReference] = []

    init(enclosingTypePath: [String], initialLocalBindings: Set<String> = []) {
        self.enclosingTypePath = enclosingTypePath
        localScopes = [initialLocalBindings]
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
        localScopes.append([])
        return .visitChildren
    }

    override func visitPost(_ node: CodeBlockSyntax) {
        if localScopes.count > 1 {
            _ = localScopes.popLast()
        }
    }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        var closureBindings: Set<String> = []
        if let signature = node.signature {
            switch signature.parameterClause {
            case let .simpleInput(params):
                for param in params {
                    let localName = normalizeIdentifier(param.name.text)
                    if localName != "_" {
                        closureBindings.insert(localName)
                    }
                }
            case let .parameterClause(clause):
                for param in clause.parameters {
                    let localName = normalizeIdentifier((param.secondName ?? param.firstName).text)
                    if localName != "_" {
                        closureBindings.insert(localName)
                    }
                }
            case nil:
                break
            }
        }
        localScopes.append(closureBindings)
        return .visitChildren
    }

    override func visitPost(_ node: ClosureExprSyntax) {
        if localScopes.count > 1 {
            _ = localScopes.popLast()
        }
    }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        for binding in node.bindings {
            // Walk initializer/accessor before recording the local binding so `let x = x` still sees outer `x`.
            if let initializer = binding.initializer {
                walk(initializer)
            }
            if let accessor = binding.accessorBlock {
                walk(accessor)
            }
            if let ident = binding.pattern.as(IdentifierPatternSyntax.self) {
                localScopes[localScopes.count - 1].insert(normalizeIdentifier(ident.identifier.text))
            }
        }
        return .skipChildren
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if let member = node.calledExpression.as(MemberAccessExprSyntax.self),
           isStandardSwiftTestingTraitAccess(member) {
            // Skip standard Swift Testing trait arguments (e.g. `.tags(.supported)`) so tag or
            // condition names matching a runtime helper never cause false positives.
            return .skipChildren
        }

        let callArguments = extractCallArguments(from: node)

        if let declRef = node.calledExpression.as(DeclReferenceExprSyntax.self) {
            let name = normalizeIdentifier(declRef.baseName.text)
            let effectiveArguments = extractCompoundArguments(from: declRef.argumentNames) ?? callArguments
            if !isLocallyShadowed(name) {
                references.append(
                    .unqualified(name: name, enclosingTypePath: enclosingTypePath, callArguments: effectiveArguments)
                )
            }
            walkCallArguments(of: node)
            return .skipChildren
        }

        if let member = node.calledExpression.as(MemberAccessExprSyntax.self) {
            let memberName = normalizeIdentifier(member.declName.baseName.text)
            let effectiveArguments = extractCompoundArguments(from: member.declName.argumentNames) ?? callArguments
            if member.base == nil {
                references.append(.implicitMember(name: memberName, callArguments: effectiveArguments))
                walkCallArguments(of: node)
                return .skipChildren
            }
            if let base = member.base, let baseChain = extractIdentifierChain(from: base) {
                appendQualifiedReference(baseChain: baseChain, memberName: memberName, callArguments: effectiveArguments)
                walkCallArguments(of: node)
                return .skipChildren
            }
        }

        return .visitChildren
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        let memberName = normalizeIdentifier(node.declName.baseName.text)
        let compoundArguments = extractCompoundArguments(from: node.declName.argumentNames)
        guard let base = node.base else {
            references.append(.implicitMember(name: memberName, callArguments: compoundArguments))
            return .skipChildren
        }

        if let baseChain = extractIdentifierChain(from: base) {
            appendQualifiedReference(baseChain: baseChain, memberName: memberName, callArguments: compoundArguments)
            return .skipChildren
        }

        return .visitChildren
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        let name = normalizeIdentifier(node.baseName.text)
        let compoundArguments = extractCompoundArguments(from: node.argumentNames)
        if !isLocallyShadowed(name) {
            references.append(.unqualified(name: name, enclosingTypePath: enclosingTypePath, callArguments: compoundArguments))
        }
        return .skipChildren
    }

    private func extractCompoundArguments(from argumentNames: DeclNameArgumentsSyntax?) -> [CallArgumentKind]? {
        guard let argumentNames else { return nil }
        return argumentNames.arguments.map { .labeled(normalizeIdentifier($0.name.text)) }
    }

    private func appendQualifiedReference(baseChain: [String], memberName: String, callArguments: [CallArgumentKind]?) {
        if baseChain.first == "Self" {
            let resolvedOwner = enclosingTypePath + Array(baseChain.dropFirst())
            references.append(
                .qualified(ownerPath: resolvedOwner, name: memberName, enclosingTypePath: [], callArguments: callArguments)
            )
        } else {
            references.append(
                .qualified(ownerPath: baseChain, name: memberName, enclosingTypePath: enclosingTypePath, callArguments: callArguments)
            )
        }
    }

    private func extractCallArguments(from call: FunctionCallExprSyntax) -> [CallArgumentKind] {
        var args = call.arguments.map { CallArgumentKind.labeled(normalizeIdentifier($0.label?.text ?? "_")) }
        if call.trailingClosure != nil {
            args.append(.trailingClosure)
        }
        for trailing in call.additionalTrailingClosures {
            args.append(.labeled(normalizeIdentifier(trailing.label.text)))
        }
        return args
    }

    private func walkCallArguments(of call: FunctionCallExprSyntax) {
        for arg in call.arguments {
            walk(arg.expression)
        }
        if let trailingClosure = call.trailingClosure {
            walk(trailingClosure)
        }
        for additional in call.additionalTrailingClosures {
            walk(additional.closure)
        }
    }

    private func isLocallyShadowed(_ name: String) -> Bool {
        localScopes.contains { $0.contains(name) }
    }

    private func isStandardSwiftTestingTraitAccess(_ member: MemberAccessExprSyntax) -> Bool {
        let name = member.declName.baseName.text
        guard Self.standardSwiftTestingTraits.contains(name) else {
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

    private func extractIdentifierChain(from expr: ExprSyntax) -> [String]? {
        if let declRef = expr.as(DeclReferenceExprSyntax.self) {
            return [normalizeIdentifier(declRef.baseName.text)]
        }
        if let member = expr.as(MemberAccessExprSyntax.self), let base = member.base {
            guard let prefix = extractIdentifierChain(from: base) else {
                return nil
            }
            return prefix + [normalizeIdentifier(member.declName.baseName.text)]
        }
        return nil
    }
}

private func normalizeIdentifier(_ raw: String) -> String {
    if raw.count >= 2, raw.hasPrefix("`"), raw.hasSuffix("`") {
        return String(raw.dropFirst().dropLast())
    }
    return raw
}

private func isPackExpansionType(_ type: TypeSyntax) -> Bool {
    if type.is(PackExpansionTypeSyntax.self) {
        return true
    }
    if let attributed = type.as(AttributedTypeSyntax.self) {
        return isPackExpansionType(attributed.baseType)
    }
    return false
}

private func collectSymbolReferences(
    from node: some SyntaxProtocol,
    enclosingTypePath: [String],
    initialLocalBindings: Set<String> = []
) -> [TraitSymbolReference] {
    let collector = SymbolReferenceCollector(
        enclosingTypePath: enclosingTypePath.map(normalizeIdentifier),
        initialLocalBindings: Set(initialLocalBindings.map(normalizeIdentifier))
    )
    collector.walk(node)
    return collector.references
}

private func isSimphonyRuntimeTraitCall(_ call: FunctionCallExprSyntax) -> Bool {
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

private func containsSimphonyRuntimeCall(_ node: some SyntaxProtocol) -> Bool {
    let finder = RuntimeCallFinder()
    finder.walk(node)
    return finder.foundRuntimeCall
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
    var inheritedClasses: [ScannedInheritedClass] = []
    var declarations: [ScannedDeclaration] = []
    var referencedTraitArguments: [ReferencedTraitArgument] = []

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
        if hasNonProtocolInheritance(node.inheritanceClause) {
            inheritedClasses.append(
                ScannedInheritedClass(
                    targetName: targetName,
                    typePath: typePathStack,
                    objcName: extractObjCClassName(from: node.attributes)
                )
            )
        }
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

    // MARK: - Variable & Function Declarations

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        for binding in node.bindings {
            guard let ident = binding.pattern.as(IdentifierPatternSyntax.self) else {
                continue
            }
            let hasRuntimeCall = (binding.initializer.map { containsSimphonyRuntimeCall($0) } ?? false)
                || (binding.accessorBlock.map { containsSimphonyRuntimeCall($0) } ?? false)
            var deps: [TraitSymbolReference] = []
            if let initializer = binding.initializer {
                deps.append(contentsOf: collectSymbolReferences(from: initializer, enclosingTypePath: typePathStack))
            }
            if let accessor = binding.accessorBlock {
                deps.append(contentsOf: collectSymbolReferences(from: accessor, enclosingTypePath: typePathStack))
            }
            declarations.append(
                ScannedDeclaration(
                    id: TraitSymbolID(ownerPath: typePathStack, name: normalizeIdentifier(ident.identifier.text), kind: .value),
                    hasDirectRuntimeCall: hasRuntimeCall,
                    dependencies: deps
                )
            )
        }
        return .skipChildren
    }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        guard let testAttr = findAttribute(named: "Test", in: node.attributes) else {
            if let body = node.body {
                let hasRuntimeCall = containsSimphonyRuntimeCall(body)
                var parameterNames: Set<String> = []
                var parameterDescriptors: [FunctionParameterDescriptor] = []
                for param in node.signature.parameterClause.parameters {
                    let localName = normalizeIdentifier((param.secondName ?? param.firstName).text)
                    if localName != "_" {
                        parameterNames.insert(localName)
                    }
                    parameterDescriptors.append(
                        FunctionParameterDescriptor(
                            label: normalizeIdentifier(param.firstName.text),
                            hasDefault: param.defaultValue != nil,
                            isVariadic: param.ellipsis != nil || isPackExpansionType(param.type)
                        )
                    )
                }
                let deps = collectSymbolReferences(
                    from: body,
                    enclosingTypePath: typePathStack,
                    initialLocalBindings: parameterNames
                )
                let isTypeMethod = node.modifiers.contains { modifier in
                    modifier.name.tokenKind == .keyword(.static) || modifier.name.tokenKind == .keyword(.class)
                }
                let isInstanceMethod = !typePathStack.isEmpty && !isTypeMethod
                declarations.append(
                    ScannedDeclaration(
                        id: TraitSymbolID(
                            ownerPath: typePathStack,
                            name: normalizeIdentifier(node.name.text),
                            kind: .function(parameters: parameterDescriptors, isInstanceMethod: isInstanceMethod)
                        ),
                        hasDirectRuntimeCall: hasRuntimeCall,
                        dependencies: deps
                    )
                )
            }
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
            guard arg.label == nil else {
                continue
            }

            if let call = arg.expression.as(FunctionCallExprSyntax.self),
               isSimphonyRuntimeTraitCall(call) {
                if let constraint = parseRuntimeCall(call, scopeIdentifier: scopeIdentifier) {
                    result.constraints.append(constraint)
                } else {
                    result.hadInvalidTrait = true
                }
                continue
            }

            // Detect inline compound expressions hiding `.runtime(...)` (e.g. ternaries or wrappers).
            if containsSimphonyRuntimeCall(arg.expression) {
                diagnostics.append(
                    DiscoveryDiagnostic(
                        severity: .error,
                        code: .indirectRuntimeTrait,
                        message: "Indirect or compound Simphony '.runtime(...)' expression is not supported; write '.runtime(...)' directly on @Test or @Suite.",
                        location: position(of: Syntax(arg.expression)),
                        scopeIdentifier: scopeIdentifier
                    )
                )
                result.hadInvalidTrait = true
                continue
            }

            // Skip plain string display names; collect identifier references for cross-declaration indirect trait detection.
            if arg.expression.is(StringLiteralExprSyntax.self) {
                continue
            }

            let references = collectSymbolReferences(from: arg.expression, enclosingTypePath: typePathStack)
            if !references.isEmpty {
                referencedTraitArguments.append(
                    ReferencedTraitArgument(
                        references: references,
                        location: position(of: Syntax(arg.expression)),
                        scopeIdentifier: scopeIdentifier
                    )
                )
            }
        }

        return result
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

    private static let standardLibraryProtocols: Set<String> = [
        "AnyObject",
        "CaseIterable",
        "Codable",
        "Comparable",
        "Copyable",
        "CustomDebugStringConvertible",
        "CustomStringConvertible",
        "Decodable",
        "Encodable",
        "Equatable",
        "Error",
        "Escapable",
        "Hashable",
        "Identifiable",
        "LocalizedError",
        "RawRepresentable",
        "Sendable",
    ]

    private func hasNonProtocolInheritance(_ clause: InheritanceClauseSyntax?) -> Bool {
        guard let clause else {
            return false
        }
        for inherited in clause.inheritedTypes {
            var baseType = inherited.type
            while let attributed = baseType.as(AttributedTypeSyntax.self) {
                baseType = attributed.baseType
            }
            let components = extractTypeComponents(from: baseType)
            guard let leaf = components.last, !leaf.isEmpty else {
                continue
            }
            let normalizedLeaf = normalizeIdentifier(leaf)
            let isStdlibProtocol = Self.standardLibraryProtocols.contains(normalizedLeaf)
                && (components.count == 1 || (components.count == 2 && components[0] == "Swift"))
            if !isStdlibProtocol {
                return true
            }
        }
        return false
    }

    private func extractObjCClassName(from attributes: AttributeListSyntax) -> String? {
        for element in attributes {
            guard case let .attribute(attr) = element,
                  attr.attributeName.trimmedDescription == "objc",
                  case let .objCName(pieces) = attr.arguments
            else {
                continue
            }
            let name = pieces.compactMap { $0.name?.text }.joined()
            if !name.isEmpty {
                return name
            }
        }
        return nil
    }

    private func position(of node: Syntax) -> SourcePosition {
        let loc = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        return SourcePosition(filePath: filePath, line: loc.line, column: loc.column)
    }
}
